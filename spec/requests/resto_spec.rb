require "rails_helper"

# resto (paridade, 2026-11-03): telas e API do que faltava. Nada de rede real.
RSpec.describe "Paridade: resto (telas e API)" do
  let(:user) { create(:user) }
  let!(:site) { within(user.tenant) { create(:site, name: "Casa") } }
  let(:memory) { ActiveSupport::Cache::MemoryStore.new }

  before do
    allow(Rails).to receive(:cache).and_return(memory)
    post("/entrar", params: { email: user.email, password: "12345678" })
  end

  describe "log de depuração por integração (7.7)" do
    it "liga no menu, junta varredura e comando (saneado) e desligar baixa o log" do
      fake = Class.new(Integrations::SchemaPlugin) do
        describe key: "teste_debug", title: "Teste Debug", icon: "chip", description: "Teste"
        texts en: { title: "Debug test", description: "Test" }, es: { title: "Prueba debug", description: "Prueba" }
        def self.entries(_i) = [ entry(id: "d:1", name: "Teste Aparelho", points: [ point("on", "onoff", name: "Teste Liga") ]) ]
        def self.read(_device) = { "on" => true }
        def self.write(point, _value) = debug(point.device.integration, "mandei para 192.168.0.77 com token=abc123")
      end
      stub_const("Integrations::TesteDebugPlugin", fake)
      stub_const("Integrations::PLUGINS", Integrations::PLUGINS + %w[TesteDebugPlugin])
      i = within(user.tenant) { site.integrations.create!(driver: "teste_debug", name: "Teste Debug") }

      get "/locais/#{site.id}/integracoes"
      expect(response.body).to include("Ligar log de depuração")
      post "/integracoes/#{i.id}/depuracao"
      expect(flash[:notice]).to include("log de depuração ligado")
      get "/locais/#{site.id}/integracoes"
      expect(response.body).to include("Log de depuração ligado", "Desligar e baixar o log")

      within(user.tenant) do
        Integrations.sync!(i.reload)
        Integrations.adopt!(i, "d:1" => "")
        p = i.devices.first.points.first
        ExecuteCommandJob.perform_now(Points::Command.call(p, "off", source: "web").id)
      end
      post "/integracoes/#{i.id}/depuracao"
      expect(response.media_type).to eq("text/plain")
      expect(response.body).to include("debug ligado", "varredura: 1 aparelho(s): d:1", "comando Teste Liga: off", "mandei para")
      expect(response.body).not_to include("192.168.0.77", "abc123")
      expect(Integrations::DebugLog.on?(i.reload)).to be false
    end
  end

  describe "DHCP passivo (7.23)" do
    def dhcp(mac:, host:, ip:)
      pkt = [ 1, 1, 6, 0 ].pack("C4") + "\0".b * 24 + [ mac.delete(":") ].pack("H*") + "\0".b * 202 + DhcpPacket::COOKIE
      opt = ->(c, v) { [ c, v.bytesize ].pack("CC") + v.b }
      pkt + opt.call(53, [ 3 ].pack("C")) + opt.call(12, host) + opt.call(50, ip.split(".").map(&:to_i).pack("C4")) + opt.call(60, "udhcp 1.0") + [ 255 ].pack("C")
    end

    it "o pacote do aparelho vira MAC, nome e IP; a chave grava e a descoberta do plugin acha" do
      lease = DhcpPacket.parse(dhcp(mac: "a4:cf:12:00:00:01", host: "shellyplug-s-0001", ip: "192.168.0.31"))
      expect(lease).to eq("mac" => "A4:CF:12:00:00:01", "hostname" => "shellyplug-s-0001", "ip" => "192.168.0.31", "vendor" => "udhcp 1.0", "type" => "request")
      expect(DhcpPacket.parse("lixo")).to be_nil

      _, key = within(user.tenant) { ServiceApiKey.issue(user, name: "Teste DHCP", scopes: %w[write], site_ids: [ site.id ]) }
      post "/api/v1/dhcp/leases", params: { leases: [ lease, { mac: "nada" } ] }.to_json, headers: { "X-Api-Key" => key, "Content-Type" => "application/json" }
      expect(response.parsed_body.dig("data", "stored")).to eq(1), response.body
      within(user.tenant) do
        found = Host.dhcp([ { hostname: "shelly*" } ])
        expect(found).to contain_exactly(include("host" => "192.168.0.31", "name" => "shellyplug-s-0001"))
      end

      _, read_only = within(user.tenant) { ServiceApiKey.issue(user, name: "Teste leitura", scopes: %w[read], site_ids: [ site.id ]) }
      post "/api/v1/dhcp/leases", params: { leases: [] }.to_json, headers: { "X-Api-Key" => read_only, "Content-Type" => "application/json" }
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "descoberta por Bluetooth (7.23)" do
    it "plugin falso com `bluetooth` acha o anúncio que casa pelo nome, fabricante ou serviço" do
      fake = Class.new(Integrations::Plugin) do
        describe key: "teste_ble", title: "Teste BLE", icon: "chip", description: "Teste"
        texts en: { title: "BLE test", description: "Test" }, es: { title: "Prueba BLE", description: "Prueba" }
        bluetooth({ local_name: "Teste*" }, { manufacturer_id: 0x0969 })
      end
      stub_const("Integrations::TesteBlePlugin", fake)
      stub_const("Integrations::PLUGINS", Integrations::PLUGINS + %w[TesteBlePlugin])
      ble = within(user.tenant) { site.integrations.create!(driver: "bluetooth", name: "Bluetooth") }
      ad = ->(*parts) { parts.map { |t, v| [ v.bytesize + 1, t ].pack("CC") + v.b }.join }
      named = ad.call([ 0x09, "Teste Sensor" ])
      maker = ad.call([ 0xFF, [ 0x0969 ].pack("v") + "xx" ], [ 0x03, [ 0xFD3D ].pack("v") ])
      other = ad.call([ 0x09, "Outro" ])
      within(user.tenant) do
        Ble::Hub.ingest!(ble, [ named, maker, other ].each_with_index.map { |d, n| { "mac" => "AA:BB:CC:DD:EE:0#{n}", "rssi" => -60, "data" => Base64.strict_encode64(d) } })
        expect(fake.discovers?).to be true
        expect(fake.discover.map { |e| e.dig("txt", "mac") }).to contain_exactly("AA:BB:CC:DD:EE:00", "AA:BB:CC:DD:EE:01")
        expect(Integrations::SwitchbotPlugin.discover.map { |e| e["name"] }).to eq([ "AA:BB:CC:DD:EE:01" ])
      end
    end
  end

  describe "backup parcial (7.12) e rede do host (7.3)" do
    it "backup agora sem o histórico: pg_dump de verdade, sem os dados das tabelas desmarcadas" do
      server = ActiveRecord::Base.connection.select_value("SHOW server_version_num").to_i / 10_000
      client = `pg_dump --version`[/\d+/].to_i
      skip "pg_dump #{client} mais velho que o banco #{server} (no produto vai o cliente 18)" if client < server
      Dir.mktmpdir do |dir|
        stub_const("ENV", ENV.to_h.merge("BACKUP_DIR" => dir))
        get "/configuracoes/backups"
        expect(response.body).to include("Fazer backup agora", "Histórico das leituras")
        post "/configuracoes/backups/agora", params: { parts: %w[runs recordings logs] }
        expect(flash[:notice]).to match(/ma-parcial-.*\.sql\.gz criado/)
        sql = Zlib::GzipReader.open(Dir["#{dir}/*.sql.gz"].sole, &:read)
        expect(sql).to include("PostgreSQL database dump", "CREATE TABLE public.readings") # dados do teste ficam na transação, fora do pg_dump
        expect(sql).not_to match(/^COPY public\.readings /)
        expect(sql).to match(/^COPY public\.sites /)
        expect(Backups::Restore.local.map { |f| f[:name] }).to include(File.basename(Dir["#{dir}/*.sql.gz"].sole))
      end
    end

    it "Fazer backup agora usa o botão-barra; erro do backup volta na tela com 422 (issues#391)" do
      get "/configuracoes/backups"
      doc = Nokogiri::HTML(response.body)
      form = doc.at_css("form[action='/configuracoes/backups/agora']")
      expect(form["data-turbo-submits-with"]).to be_nil
      btn = form.at_css("#backup-now-submit[data-turbo-permanent] button.ss-morph.is-bar[type=submit]")
      expect(btn["data-ss-morph-label-value"]).to eq(I18n.t("resto.backup.now"))

      allow(Backups::Partial).to receive(:create!).and_raise(Backups::Error, "Sem espaço no disco para o backup.")
      post "/configuracoes/backups/agora", params: { parts: %w[runs] }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Sem espaço no disco para o backup.", I18n.t("resto.backup.now"))
    end

    it "Hardware mostra o formulário de rede e manda ao supervisor" do
      stub_const("ENV", ENV.to_h.merge("SUPERVISOR_URL" => "http://sup:8099", "SUPERVISOR_TOKEN" => "x" * 40))
      stub_request(:get, "http://sup:8099/system/host").to_return(body: { data: { hostname: "casa", interfaces: [ { name: "eth0", state: "up" } ] } }.to_json)
      net = stub_request(:post, "http://sup:8099/system/host/network").with(body: hash_including("interface" => "eth0", "mode" => "static", "dns" => %w[1.1.1.1 8.8.8.8]))
                                                                       .to_return(status: 202, body: { data: {} }.to_json)
      get "/configuracoes/hardware"
      expect(response.body).to include("Configurar a rede do servidor", "Procurar redes Wi-Fi")
      post "/configuracoes/hardware/rede", params: { interface: "eth0", mode: "static", address: "192.168.0.10/24", gateway: "192.168.0.1", dns: "1.1.1.1, 8.8.8.8" }
      expect(net).to have_been_requested
      expect(flash[:notice]).to include("Rede do servidor atualizada")
    end
  end

  describe "repositórios de apps de terceiros (7.13)" do
    let(:digest) { "sha256:#{'b' * 64}" }
    let(:index) do
      { name: "Teste Repo", apps: [ { key: "teste_terceiro", name: "Teste Terceiro", category: "Teste", icon: "cube", description: "App de teste",
                                      image: "ghcr.io/teste/terceiro", version: "2.0", digest: digest, network: "bridge" } ] }
    end

    it "adiciona o índice, mostra na loja com o selo e instala mandando o manifesto ao supervisor" do
      Dir.mktmpdir do |dir|
        stub_const("ENV", ENV.to_h.merge("APP_REPOS_FILE" => "#{dir}/repos.json", "SUPERVISOR_URL" => "http://sup:8099", "SUPERVISOR_TOKEN" => "x" * 40))
        allow(SafeHttp).to receive(:lookup).and_return([ "93.184.216.34" ])
        stub_request(:get, "https://apps.teste.dev/sem-digest.json").to_return(body: { apps: [ index[:apps].first.except(:digest) ] }.to_json)
        stub_request(:get, "https://apps.teste.dev/apps.json").to_return(body: index.to_json)
        stub_request(:get, "http://sup:8099/apps").to_return(body: { data: [] }.to_json)

        post "/configuracoes/aplicativos/repositorios", params: { url: "https://apps.teste.dev/sem-digest.json" }
        expect(flash[:alert]).to include("digest")
        post "/configuracoes/aplicativos/repositorios", params: { url: "https://apps.teste.dev/apps.json" }
        expect(flash[:notice]).to include("Teste Repo")
        get "/configuracoes/aplicativos/loja"
        expect(response.body).to include("Teste Terceiro", "Terceiro · Teste Repo", "Repositórios de terceiros")

        install = stub_request(:post, "http://sup:8099/apps/teste_terceiro/install").with(body: hash_including("manifest" => hash_including("digest" => digest)))
                                                                                   .to_return(status: 202, body: { data: {} }.to_json)
        post "/configuracoes/aplicativos/teste_terceiro/instalar"
        expect(install).to have_been_requested
        delete "/configuracoes/aplicativos/repositorios", params: { url: "https://apps.teste.dev/apps.json" }
        expect(AppCatalog.find("teste_terceiro")).to be_nil
      end
    end
  end

  describe "painel lateral de terceiro (panel_custom)" do
    it "pacote com item panel ganha item no menu e a tela num iframe sandbox com o estado do local" do
      js = "customElements.define('teste-painel', class extends HTMLElement {})"
      sha = Digest::SHA256.hexdigest(js)
      FileUtils.mkdir_p(Cards.dir)
      File.write(Cards.path(sha), js)
      pkg = within(user.tenant) do
        create(:point, site: site, device: create(:device, site: site, name: "Teste Sala"), name: "Teste Luz", capability: "onoff")
        manifest = { "format" => 1, "key" => "teste_pkg", "name" => "Teste Pacote", "version" => "1.0",
                     "items" => [ { "type" => "panel", "key" => "teste_painel", "name" => "Teste Painel", "icon" => "chip", "url" => "https://x.dev/p.js", "sha256" => sha, "element" => "teste-painel" } ] }
        expect(Packages.errors(manifest, site)).to be_empty
        site.packages.create!(key: "teste_pkg", name: "Teste Pacote", version: "1.0", source_url: "https://x.dev/p.json", manifest: manifest,
                              installed: [ { "type" => "panel", "key" => "teste_painel", "id" => sha } ])
      end
      get "/"
      expect(response.body).to include("/paineis-extras/#{pkg.id}/teste_painel", "Teste Painel")
      get "/paineis-extras/#{pkg.id}/teste_painel"
      expect(response.body).to include('sandbox="allow-scripts"', "/cartoes/#{sha}.js", "teste-painel", "Teste Luz")
      expect(response.body).not_to include("allow-same-origin")
      get "/paineis-extras/#{pkg.id}/outro"
      expect(response).to have_http_status(:not_found)
    ensure
      FileUtils.rm_f(Cards.path(sha)) if sha
    end
  end
end
