require "rails_helper"

# issues#149: motivo do reinício lido do log de cada fabricante (Plugin.reboot_log): FRITZ!Box (TR-064), UniFi
# (eventos da controladora) e o próprio servidor (Sistema). A Saúde só lê o cache; a leitura é do RebootLogReadJob.
RSpec.describe "Motivo do reinício pelo log do fabricante (RebootLogs)" do
  let(:tenant) { create(:tenant) }
  let!(:site) { within(tenant) { create(:site, name: "Teste Casa", timezone: "America/Sao_Paulo") } }
  let(:now) { Time.zone.parse("2026-12-07T15:00:00Z") }
  let(:since) { now - 7.days }

  around do |ex|
    cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    travel_to(now) { ActsAsTenant.with_tenant(tenant) { ex.run } }
  ensure
    Rails.cache = cache
  end

  def json(body) = { status: 200, body: body.to_json, headers: { "Content-Type" => "application/json" } }

  def integration(plugin, settings = {}, secrets = {})
    Integration.create!(site: site, driver: plugin.driver, name: "Teste #{plugin.title}", status: "ok", settings: settings, credentials: secrets.to_json)
  end

  def device(integ, name, address, driver: integ.driver)
    create(:device, site: site, integration: integ, name: name, driver: driver, status: "online", last_seen_at: now, address: address)
  end

  it "o gancho é opcional: padrão devolve lista vazia e só quem implementa entra na fila" do
    expect(Integrations::Plugin.reboot_log(nil, since: since)).to eq([])
    expect(Integrations::TuyaPlugin.reboot_log?).to be(false)
    expect([ Integrations::FritzPlugin, Integrations::UnifiPlugin, Integrations::SystemPlugin ].map(&:reboot_log?)).to all(be(true))
    expect(Integrations::REBOOT_CAUSES).to eq(%w[power firmware manual watchdog crash unclean unknown])
    expect(Integrations::Plugin.reboot_entry(now, "inventada", "x" * 300)).to eq({ at: now, cause: "unknown", text: "x" * 200 })
  end

  describe "FRITZ!Box (DeviceInfo:1 → GetDeviceLog)" do
    let(:fritz) { integration(Integrations::FritzPlugin, { "host" => "fritz.box", "username" => "teste" }, { "password" => "teste" }) }
    let(:router) { device(fritz, "Teste FRITZ!Box", { "router" => true }) }
    let(:log) do
      <<~LOG
        06.12.26 03:12:10 Die FRITZ!Box wurde nach einem Stromausfall neu gestartet.
        05.12.26 22:00:01 FRITZ!OS wurde auf Version 7.57 aktualisiert.
        05.12.26 10:00:00 Neustart über die Benutzeroberfläche.
        04.12.26 09:00:00 Reboot after watchdog timeout.
        03.12.26 08:00:00 System crashed, restarting.
        03.12.26 07:30:00 The FRITZ!Box restarted after a power failure.
        02.12.26 07:00:00 Neustart wegen Systemereignis 0x1F von 192.168.178.20 (AA:BB:CC:DD:EE:FF).
        02.12.26 06:00:00 Internetverbindung wurde erfolgreich hergestellt.
        20.11.26 06:00:00 Stromausfall, neu gestartet.
      LOG
    end

    def stub_fritz(status: 200, &body)
      stub_request(:post, %r{http://fritz\.box:49000/upnp/control/deviceinfo}).to_return do |req|
        next({ status: 401, headers: { "WWW-Authenticate" => 'Digest realm="F!Box SOAP-Auth", nonce="N1", qop="auth"' }, body: "" }) if status == 401 || req.headers["Authorization"].blank?

        { status: 200, body: "<s:Envelope><s:Body><u:GetDeviceLogResponse><NewDeviceLog>#{CGI.escapeHTML(body.call(req))}</NewDeviceLog></u:GetDeviceLogResponse></s:Body></s:Envelope>" }
      end
    end

    it "lê as linhas de reinício, cada causa em alemão e inglês, no fuso do local, e deixa o resto de fora" do
      actions = []
      stub_fritz { |req| actions << req.headers["Soapaction"]; log }
      list = Integrations::FritzPlugin.reboot_log(router, since: since)
      expect(actions).to eq([ "urn:dslforum-org:service:DeviceInfo:1#GetDeviceLog" ])
      expect(list.map { |e| e[:cause] }).to eq(%w[power firmware manual watchdog crash power unknown])
      expect(list.first[:at]).to eq(Time.find_zone("America/Sao_Paulo").local(2026, 12, 6, 3, 12, 10))
      expect(list.last[:text]).to include("Systemereignis 0x1F", "192.168.178.20")
      expect(list.map { |e| e[:text] }).not_to include(a_string_including("Internetverbindung"))
    end

    it "só no aparelho do roteador; login recusado (401) devolve [] sem erro" do
      client = device(fritz, "Teste Cliente", { "mac" => "AA:BB:CC:00:00:09" })
      expect(Integrations::FritzPlugin.reboot_log(client, since: since)).to eq([])
      stub_fritz(status: 401) { "" }
      expect(Integrations::FritzPlugin.reboot_log(router, since: since)).to eq([])
    end
  end

  describe "UniFi (stat/event)" do
    let(:root) { "https://192.0.2.20:443" }
    let(:net) { "#{root}/proxy/network/api/s/default" }
    let(:unifi) { integration(Integrations::UnifiPlugin, { "host" => "192.0.2.20", "username" => "teste" }, { "password" => "teste" }) }
    let(:ap) { device(unifi, "Teste AP", { "mac" => "f0:9f:00:00:00:01", "device" => true }) }

    def login(status: 200)
      stub_request(:post, "#{root}/api/auth/login").to_return(status: status, body: "{}", headers: { "Set-Cookie" => "TOKEN=t1; path=/" })
    end

    def ev(key, hours_ago, mac: "f0:9f:00:00:00:01") = { "key" => key, "ap" => mac, "time" => ((now - hours_ago.hours).to_f * 1000).to_i, "msg" => "AP[#{mac}] #{key}" }

    it "atualização, reinício pelo painel, reinício sem aviso e outro Restart; perda de contato e reconexão ficam de fora" do
      login
      events = [ ev("EVT_AP_Upgraded", 1), ev("EVT_AP_Restarted", 2), ev("EVT_AP_RestartedUnknown", 3), ev("EVT_AP_AutoRestartScheduled", 4),
                 ev("EVT_AP_Lost_Contact", 5), ev("EVT_AP_Connected", 6), ev("EVT_AP_Restarted", 7, mac: "f0:9f:00:00:00:02"), ev("EVT_AP_Restarted", 24 * 9) ]
      req = stub_request(:post, "#{net}/stat/event").with(body: hash_including("within" => 168)).to_return(json("data" => events))
      list = Integrations::UnifiPlugin.reboot_log(ap, since: since)
      expect(req).to have_been_requested
      expect(list.map { |e| e[:cause] }).to eq(%w[firmware manual unclean unknown])
      expect(list.first[:text]).to eq("AP[f0:9f:00:00:00:01] EVT_AP_Upgraded")
    end

    it "controladora sem stat/event (404) ou login recusado devolve [] sem erro; cliente não lê" do
      expect(Integrations::UnifiPlugin.reboot_log(device(unifi, "Teste Celular", { "mac" => "aa:bb:cc:00:00:01" }), since: since)).to eq([])
      expect(Integrations::UnifiPlugin.reboot_log(device(unifi, "Teste AP sem MAC", { "device" => true }), since: since)).to eq([])
      login
      stub_request(:post, "#{net}/stat/event").to_return(status: 404, body: "")
      expect(Integrations::UnifiPlugin.reboot_log(ap, since: since)).to eq([])
      login(status: 401)
      expect(Integrations::UnifiPlugin.reboot_log(ap, since: since)).to eq([])
    end
  end

  describe "Servidor (Sistema): marca de desligamento limpo e boot comparado" do
    let(:file) { Rails.root.join("tmp", "spec-server-boots-#{SecureRandom.hex(4)}.json").to_s }
    let(:system) { integration(Integrations::SystemPlugin) }
    let(:server) { Integrations::SystemPlugin.device_for(system) }
    let(:boot) { now - 3.days }

    around do |ex|
      ENV["SERVER_BOOTS_FILE"] = file
      ex.run
    ensure
      ENV.delete("SERVER_BOOTS_FILE")
      FileUtils.rm_f(file)
    end

    def start(at) = Integrations::SystemPlugin.boot_started!(boot: at, now: now)

    it "só o MA reiniciando não conta; boot novo com a marca é manual e sem a marca é unclean" do
      expect(start(boot)).to be_nil # primeira vez: só guarda o boot
      Integrations::SystemPlugin.boot_stopping!
      expect(start(boot + 60)).to be_nil # mesmo boot (arredondamento): só o MA
      expect(Integrations::SystemPlugin.boots).not_to have_key("clean_stop_at")
      Integrations::SystemPlugin.boot_stopping!
      expect(start(boot + 1.day)).to include("cause" => "manual")
      expect(start(boot + 2.days)).to include("cause" => "unclean", "text" => "desligou sem aviso: falta de energia ou travamento")
      list = Integrations::SystemPlugin.reboot_log(server, since: since)
      expect(list.map { |e| e[:cause] }).to eq(%w[unclean manual])
      expect(list.first[:at]).to eq(boot + 2.days)
      expect(RebootLogs.supported?(server)).to be(true)
    end

    it "guarda até 50 entradas ou 90 dias" do
      old = Array.new(60) { |i| { "at" => (now - (i + 1).days).utc.iso8601, "cause" => "unclean", "text" => "x" } }
      Integrations::SystemPlugin.save_boots!("boot_at" => (now - 1.day).utc.iso8601, "history" => old + [ { "at" => (now - 100.days).utc.iso8601 } ])
      start(now - 1.hour)
      expect(Integrations::SystemPlugin.boots["history"].size).to eq(50)
    end

    it "arquivo ausente ou corrompido vira []" do
      expect(Integrations::SystemPlugin.reboot_log(server, since: since)).to eq([])
      File.write(file, "{nada")
      expect(Integrations::SystemPlugin.reboot_log(server, since: since)).to eq([])
      File.write(file, "[1,2]")
      expect(Integrations::SystemPlugin.reboot_log(server, since: since)).to eq([])
    end
  end

  describe "cache e job" do
    let(:fritz) { integration(Integrations::FritzPlugin, { "host" => "fritz.box" }, { "password" => "teste" }) }
    let(:router) { device(fritz, "Teste FRITZ!Box", { "router" => true }) }

    it "põe na fila sem repetir, o job guarda no cache e o erro vira [] guardado com uma linha de depuração" do
      expect { RebootLogs.request!(router, since: since) }.to have_enqueued_job(RebootLogReadJob).with(router.id, since.iso8601).on_queue("slow")
      expect { RebootLogs.request!(router, since: since) }.not_to have_enqueued_job(RebootLogReadJob)

      allow(Integrations::FritzPlugin).to receive(:reboot_log).and_return([ { at: now - 1.hour, cause: "power", text: "Stromausfall" } ])
      RebootLogReadJob.perform_now(router.id, since.iso8601)
      expect(RebootLogs.cached(router)).to eq([ { at: now - 1.hour, cause: "power", text: "Stromausfall" } ])
      expect { RebootLogs.request!(router, since: since) }.not_to have_enqueued_job(RebootLogReadJob)

      Rails.cache.clear
      allow(Integrations::FritzPlugin).to receive(:reboot_log).and_raise(Integrations::Error, "FRITZ!Box: Timeout")
      allow(Integrations::FritzPlugin).to receive(:debug)
      expect(RebootLogs.read!(router, since: since)).to eq([])
      expect(RebootLogs.cached(router)).to eq([])
      expect(Integrations::FritzPlugin).to have_received(:debug).with(fritz, include("Timeout"))
    end
  end

  describe "no achado Reiniciou" do
    let(:fritz) { integration(Integrations::FritzPlugin, { "host" => "fritz.box" }, { "password" => "teste" }) }
    let!(:router) do
      d = device(fritz, "Teste FRITZ!Box", { "router" => true })
      p = create(:point, device: d, site: site, name: "Teste ligado há", capability: "measure", unit: "h", address: { "field" => "uptime" })
      rows = [ 10, 11, 0.1, 1, 0.2, 5, 0.5 ].each_with_index.map { |v, i| { point_id: p.id, at: now - 2.days + i.hours, value: v } }
      Reading.insert_all!(rows, returning: false)
      d
    end

    def finding = Diagnostics.run(site, now: now).find { |f| f.rule.key == "rebooted" }

    it "sem log no cache: texto de sempre, leitura na fila e nenhuma chamada de rede" do
      f = nil
      expect { f = finding }.to have_enqueued_job(RebootLogReadJob)
      expect(f.reason).to include("watchdog", "superaquecimento")
      expect(f.detail).to start_with("Reiniciou 3 vezes em 7 dias · última há")
      expect(a_request(:any, /.*/)).not_to have_been_made
    end

    it "com o log: motivo real por causa mais frequente, até 5 entradas no detalhe, dica de nobreak e aviso mascarado" do
      entries = [ [ 1, "power" ], [ 2, "firmware" ], [ 3, "power" ], [ 4, "unknown" ], [ 5, "manual" ], [ 6, "crash" ], [ 24 * 8, "power" ] ].map do |h, c|
        { at: now - h.hours, cause: c, text: c == "unknown" ? "Neustart von 192.168.178.20 (AA:BB:CC:DD:EE:FF)" : "linha" }
      end
      Rails.cache.write(RebootLogs.key(router), entries)
      f = nil
      expect { f = finding }.not_to have_enqueued_job(RebootLogReadJob)
      expect(f.reason).to eq("Reiniciou 3 vezes em 7 dias: 2 por falta de energia, 1 por atualização, 1 por reinício manual, 1 por falha do sistema, " \
                             "1 por motivo desconhecido. Um nobreak mantém o aparelho ligado quando a energia cai.")
      expect(f.detail).to match(/\AÚltima há \d+ h · no log: 07\/12 11:00 falta de energia; 07\/12 10:00 atualização/)
      expect(f.detail).to include("motivo desconhecido (Neustart von 192.168.178.20 (AA:BB:CC:DD:EE:FF))")
      expect(f.detail.scan(/\d\d\/\d\d \d\d:\d\d/).size).to eq(5)

      Diagnostics.update_settings!(site, { "unstable_notify" => "1" })
      Diagnostics.notify!(tenant, now: now)
      body = Notification.last.body
      expect(body).to include("2 por falta de energia", "Neustart von oculto")
      expect(body).not_to include("192.168.178.20", "AA:BB:CC:DD:EE:FF")
    end

    it "gancho falhando fica com o texto de sempre" do
      allow(RebootLogs).to receive(:cached).and_raise(StandardError, "quebrou")
      expect(finding.reason).to include("watchdog")
    end
  end
end
