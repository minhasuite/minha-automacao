require "rails_helper"

# Saúde dos aparelhos (docs/saude-aparelhos.md): regras como plugins, limiares
# por dado, silenciar, ajustes do local, reparos seguros e aviso de bateria.
RSpec.describe "Saúde dos aparelhos: diagnóstico (Diagnostics)" do
  let(:tenant) { create(:tenant) }
  let!(:site) { within(tenant) { create(:site, name: "Teste Casa") } }
  let!(:sala) { within(tenant) { create(:area, site: site, name: "Sala") } }
  let(:now) { Time.current }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  def run = Diagnostics.run(site, now: now)
  def keys(list = run) = list.map { |f| [ f.rule.key, f.name ] }

  def dev(name, **attrs)
    d = create(:device, site: site, area: sala, name: name, driver: "virtual", status: "online", last_seen_at: now, **attrs)
    create(:point, device: d, site: site, name: "#{name} estado", capability: "onoff")
    d
  end

  def tuya_integration(found)
    Integration.create!(site: site, driver: "tuya", name: "Teste Tuya", status: "ok", inventory: found.to_json)
  end

  it "não acha nada num local saudável" do
    dev("Teste Luz")
    expect(run).to be_empty
  end

  it "todas as regras e reparos estão registrados, com textos nos três idiomas" do
    expect(Diagnostics.rules.map(&:key).uniq.size).to eq(Diagnostics::RULES.size)
    expect(Diagnostics.fixes.map(&:key).uniq.size).to eq(Diagnostics::FIXES.size)
    (Diagnostics.rules + Diagnostics.fixes).each do |k|
      %w[en es].each { |loc| expect(k.texts[loc].keys).to include("label", *k.source_texts.keys), "#{k} #{loc}" }
    end
  end

  describe "sem sinal" do
    it "acha o aparelho sem sinal com o motivo pelo tipo de endereço e vira erro depois de dias" do
      dev("Teste Tomada", status: "offline", last_seen_at: 3.hours.ago, address: { "host" => "192.168.0.50" })
      dev("Teste Queimado", status: "offline", last_seen_at: 5.days.ago)
      dev("Teste Recente", status: "offline", last_seen_at: 10.minutes.ago)
      f = run.select { |x| x.rule.key == "offline" }.index_by(&:name)
      expect(f.keys).to contain_exactly("Teste Tomada", "Teste Queimado")
      expect(f["Teste Tomada"]).to have_attributes(severity: "warn")
      expect(f["Teste Tomada"].reason).to include("DHCP")
      expect(f["Teste Queimado"]).to have_attributes(severity: "error")
      expect(f["Teste Queimado"].reason).to include("queimado")
      expect(f["Teste Queimado"].fixes).to include("edit", "replace", "delete_device")
    end

    it "respeita as horas do local" do
      dev("Teste Tomada", status: "offline", last_seen_at: 3.hours.ago)
      Diagnostics.update_settings!(site, { "offline_hours" => "6" })
      expect(run).to be_empty
    end

    it "hub fora: um achado no hub e os filhos não repetem" do
      hub = dev("Teste Hub", status: "offline", last_seen_at: 2.hours.ago, external_id: "hub1")
      dev("Teste Sensor porta", status: "offline", last_seen_at: 2.hours.ago, address: { "via" => "hub1" })
      expect(keys).to contain_exactly([ "hub_down", hub.name ])
      expect(run.first.detail).to include("Teste Sensor porta")
    end

    it "integração fora com vários aparelhos caídos: um achado na integração" do
      i = Integration.create!(site: site, driver: "mqtt", name: "Teste Z2M", status: "error", last_error: "coordenador fora")
      2.times { |n| dev("Teste Zigbee #{n}", status: "offline", last_seen_at: 2.hours.ago, integration: i) }
      expect(keys).to contain_exactly([ "integration_down", "Teste Z2M" ])
      expect(run.first.detail).to include("2", "coordenador fora")
    end
  end

  describe "IP mudou" do
    it "acha pelo inventário da conta e o reparo grava o IP com AuditEvent" do
      i = tuya_integration([ { "id" => "abc", "address" => { "host" => "192.168.0.77" } } ])
      d = dev("Teste Lâmpada", driver: "tuya_local", external_id: "abc", integration: i, address: { "host" => "192.168.0.10", "version" => "3.3" })
      f = run.find { |x| x.rule.key == "ip_changed" }
      expect(f.detail).to include("192.168.0.10", "192.168.0.77")
      expect(f.fixes).to include("apply_ip", "scan")
      msg = Diagnostics.fix("apply_ip").call(f, user: nil)
      expect(msg).to include("192.168.0.77")
      expect(d.reload.address).to include("host" => "192.168.0.77", "version" => "3.3")
      expect(AuditEvent.where(action: "device.ip_update", auditable_id: d.id).last.details).to eq("from" => "192.168.0.10", "to" => "192.168.0.77", "source" => "account")
      expect(run.map { |x| x.rule.key }).not_to include("ip_changed")
    end
  end

  describe "cadastro" do
    it "removido da conta, sem pontos (depois da carência), duplicado e sem área" do
      gone = dev("Teste Sumiu", removed_at: 1.day.ago)
      create(:device, site: site, area: sala, name: "Teste Vazio", created_at: 5.hours.ago, status: "online")
      create(:device, site: site, area: sala, name: "Teste Novo", status: "online")
      dev("Teste Original", driver: "tuya_local", external_id: "x1", created_at: 2.days.ago)
      dev("Teste Cópia", driver: "tuya_local", external_id: "x1")
      solto = create(:device, site: site, name: "Teste Solto", status: "online", last_seen_at: now)
      create(:point, device: solto, site: site, name: "Teste Solto estado", capability: "onoff")
      expect(keys).to contain_exactly([ "removed", gone.name ], [ "no_points", "Teste Vazio" ], [ "duplicate", "Teste Cópia" ], [ "no_area", "Teste Solto" ])
      dup = run.find { |x| x.rule.key == "duplicate" }
      expect(dup.detail).to include("Teste Original")
      expect(dup.fixes).to include("replace", "delete_device")
      expect(run.find { |x| x.rule.key == "no_area" }).to have_attributes(severity: "info", fixes: [ "set_area" ])
    end

    it "câmeras do mesmo DVR (mesmo IP, caminhos diferentes) não são duplicadas" do
      2.times { |n| dev("Teste Canal #{n}", driver: "go2rtc", address: { "host" => "192.168.0.115", "path" => "/c#{n}" }) }
      expect(run.map { |x| x.rule.key }).not_to include("duplicate")
    end

    it "câmera sem fonte de vídeo" do
      cam = create(:device, site: site, area: sala, name: "Teste Câmera", driver: "go2rtc", status: "online", address: {})
      create(:point, device: cam, site: site, name: "Ao vivo", capability: "stream", address: { "path" => "/live" })
      ok = create(:device, site: site, area: sala, name: "Teste Câmera boa", driver: "go2rtc", status: "online", address: { "host" => "192.168.0.9" })
      create(:point, device: ok, site: site, name: "Ao vivo", capability: "stream", address: { "path" => "/live" })
      expect(keys).to contain_exactly([ "camera_no_stream", "Teste Câmera" ])
    end

    it "apagar cadastro órfão guarda o que era no AuditEvent" do
      gone = dev("Teste Sumiu", removed_at: 1.day.ago, external_id: "zz")
      f = run.find { |x| x.rule.key == "removed" }
      expect(Diagnostics.fix("delete_device").confirm_text(f)).to include("Teste Sumiu", "1")
      Diagnostics.fix("delete_device").call(f, user: nil)
      expect(Device.exists?(gone.id)).to be(false)
      ev = AuditEvent.find_by(action: "device.orphan_delete", auditable_id: gone.id)
      expect(ev.details).to include("rule" => "removed", "name" => "Teste Sumiu", "external_id" => "zz", "points" => [ a_string_including("teste_sumiu") ])
    end

    it "definir área" do
      solto = create(:device, site: site, name: "Teste Solto", status: "online", last_seen_at: now)
      create(:point, device: solto, site: site, name: "x", capability: "onoff")
      f = run.find { |x| x.rule.key == "no_area" }
      expect(Diagnostics.fix("set_area").options(f, nil)).to eq([ [ "Sala", sala.id ] ])
      expect { Diagnostics.fix("set_area").call(f, user: nil, params: {}) }.to raise_error(Diagnostics::Error)
      Diagnostics.fix("set_area").call(f, user: nil, params: { area_id: sala.id })
      expect(solto.reload.area).to eq(sala)
    end
  end

  describe "leituras suspeitas" do
    let(:sensor) { dev("Teste Vaso") }

    def measure(name, device_class, value, changed: now, unit: "%")
      create(:point, device: sensor, site: site, name: name, capability: "measure", device_class: device_class, unit: unit,
                     value: value, changed_at: changed, reported_at: now)
    end

    it "bateria baixa pelo limiar do local, crítica vira erro" do
      measure("Teste Bateria", "battery", 12)
      expect(run.find { |x| x.rule.key == "battery_low" }).to have_attributes(severity: "warn", detail: "Bateria em 12% (limite 20%)")
      Diagnostics.update_settings!(site, { "battery_low_pct" => "10" })
      expect(run).to be_empty
      Diagnostics.update_settings!(site, { "battery_low_pct" => "30", "battery_critical_pct" => "15" })
      expect(run.first.severity).to eq("error")
    end

    it "umidade do solo 0% por horas = fora da terra; valor parado; ignora quem não tem limiar" do
      measure("Teste Umidade solo", "moisture", 0, changed: 5.hours.ago)
      measure("Teste Temperatura", "temperature", 24.5, changed: 2.days.ago, unit: "°C")
      measure("Teste Potência", "power", 0, changed: 3.days.ago, unit: "W")
      f = run.index_by(&:name)
      expect(f.keys).to contain_exactly("Teste Umidade solo", "Teste Temperatura")
      expect(f["Teste Umidade solo"].rule.key).to eq("zero_reading")
      expect(f["Teste Umidade solo"].reason).to include("fora da terra")
      expect(f["Teste Temperatura"].rule.key).to eq("value_stuck")
      expect(f["Teste Temperatura"].fixes).to eq([]) # virtual não tem leitura
    end

    it "pulo absurdo entre duas leituras seguidas" do
      p = measure("Teste Temperatura", "temperature", 70, unit: "°C")
      Reading.insert_all!([ { point_id: p.id, at: 50.minutes.ago, value: 24 }, { point_id: p.id, at: 40.minutes.ago, value: 70 },
                            { point_id: p.id, at: 3.minutes.ago, value: 71 } ])
      f = run.find { |x| x.rule.key == "value_jump" }
      expect(f.detail).to eq("De 24 para 70°C em 10 min")
    end

    it "sensor de solo que se diz 'humidity' usa os limites de umidade do solo (ruidosa: sem pulo absurdo)" do
      solo = create(:device, site: site, area: sala, name: "Teste EXT Umidade Solo Ulmos", driver: "virtual", status: "online", last_seen_at: now, model: "AY-303Z")
      ar = create(:device, site: site, area: sala, name: "Teste Sensor da sala", driver: "virtual", status: "online", last_seen_at: now)
      pts = [ solo, ar ].map do |d|
        create(:point, device: d, site: site, name: "Umidade", capability: "measure", device_class: "humidity", unit: "%", value: 63, changed_at: now, reported_at: now)
      end
      pts.each { |p| Reading.insert_all!([ { point_id: p.id, at: 10.minutes.ago, value: 0 }, { point_id: p.id, at: 9.minutes.ago, value: 63 } ]) }
      ctx = Diagnostics::Context.new(site, now: now)
      expect(pts.map { |p| ctx.sensor_class(p) }).to eq(%w[moisture humidity])
      expect(run.select { |x| x.rule.key == "value_jump" }.map { |x| x.point.device }).to eq([ ar ])
      solo.update!(name: "Teste Higrômetro", model: "outro") # sem dica de solo: volta a ser umidade do ar
      expect(Diagnostics::Context.new(site, now: now).sensor_class(pts.first)).to eq("humidity")
    end
  end

  it "'sem área' não vale para aparelho de serviço ou de conta (o plugin diz roomless?)" do
    clima = Integration.create!(site: site, driver: "weather", name: "Teste Clima", status: "ok")
    tuya = Integration.create!(site: site, driver: "tuya", name: "Teste Tuya", status: "ok")
    [ [ "Teste Clima", clima ], [ "Teste Fechadura", tuya ] ].each do |name, integ|
      d = create(:device, site: site, area: nil, name: name, driver: "virtual", status: "online", last_seen_at: now, integration: integ)
      create(:point, device: d, site: site, name: "#{name} valor", capability: "measure")
    end
    expect(keys.select { |k, _| k == "no_area" }).to eq([ [ "no_area", "Teste Fechadura" ] ])
    expect(Integrations::WeatherPlugin.roomless?).to be(true)
    expect(Integrations::TuyaPlugin.roomless?).to be(false)
  end

  describe "silenciar" do
    it "some da contagem até vencer e grava AuditEvent" do
      dev("Teste Tomada", status: "offline", last_seen_at: 3.hours.ago)
      ref = run.first.ref
      expect { Diagnostics.snooze!(site, ref, 3) }.to raise_error(Diagnostics::Error)
      Diagnostics.snooze!(site, ref, 7)
      expect(run.first).to be_snoozed
      expect(Diagnostics.problems(run)).to be_empty
      expect(AuditEvent.where(action: "device_health.snooze").last.details["ref"]).to eq(ref)
      expect(Diagnostics.run(site, now: 8.days.from_now).first).not_to be_snoozed
      Diagnostics.unsnooze!(site, ref)
      expect(run.first).not_to be_snoozed
    end
  end

  it "regra que quebra não derruba as outras" do
    dev("Teste Tomada", status: "offline", last_seen_at: 3.hours.ago)
    allow(Diagnostics::Rules::NoArea).to receive(:applies?).and_raise("boom")
    expect(keys).to eq([ [ "offline", "Teste Tomada" ] ])
  end

  it "ajustes do local: só as chaves editáveis, no tipo e na faixa" do
    Diagnostics.update_settings!(site, { "battery_low_pct" => "500", "battery_notify" => "0", "other" => "1", "offline_hours" => "x" })
    s = Diagnostics.settings(site)
    expect(s).to include("battery_low_pct" => 90, "battery_notify" => false, "offline_hours" => 1)
    expect(site.reload.settings["device_health"]["values"].keys).to contain_exactly("battery_low_pct", "battery_notify")
  end

  describe "Saúde e aviso" do
    it "entra na Saúde como verificação, com a contagem e o link" do
      dev("Teste Tomada", status: "offline", last_seen_at: 3.hours.ago)
      r = Health.run(tenant, only: "device_health").first
      expect(r.items.first).to have_attributes(status: "warn", detail: a_string_including("1 problema(s)"))
      expect(r.items.first.fix[:url]).to eq("/saude-aparelhos?site_id=#{site.id}")
      expect(Health.check("device_health").alerts?).to be(false)
    end

    it "avisa bateria baixa uma vez por semana e respeita o desligado" do
      p = create(:point, device: dev("Teste Sensor"), site: site, name: "Teste Bateria", capability: "measure", device_class: "battery", value: 8)
      expect { HealthCheckJob.perform_now }.to change(Notification, :count).by(1)
      expect(Notification.last.title).to eq("Bateria baixa: Teste Bateria")
      expect { HealthCheckJob.perform_now }.not_to change(Notification, :count)
      Notification.delete_all
      Diagnostics.update_settings!(site, { "battery_notify" => "0" })
      expect { Diagnostics.notify!(tenant) }.not_to change(Notification, :count)
      expect(p).to be_persisted
    end
  end

  describe "cai e volta e reiniciou" do
    # Queda de `minutes` min do ponto, começando em `at` (eventos de qualidade como o Point#report! grava).
    def drop(point, at, minutes: 5, to: "unavailable")
      Event.create!(site: site, point: point, kind: "quality", payload: { "from" => "good", "to" => to }, at: at)
      Event.create!(site: site, point: point, kind: "quality", payload: { "from" => to, "to" => "good" }, at: at + minutes.minutes)
    end

    def drops(device, n, start: 3.days.ago.change(sec: 0))
      n.times { |i| drop(device.points.first, start + (i * 2).hours) }
    end

    def uptime(device, field: "uptime", unit: "h")
      create(:point, device: device, site: site, name: "#{device.name} ligado há", capability: "measure", unit: unit, address: { "field" => field })
    end

    def readings(point, values, start: 2.days.ago)
      rows = values.each_with_index.map do |v, i|
        { point_id: point.id, at: start + i.hours, value: (v if v.is_a?(Numeric)), value_text: (v unless v.is_a?(Numeric)) }
      end
      Reading.insert_all!(rows, returning: false)
    end

    def found(key) = run.select { |f| f.rule.key == key }.index_by(&:name)

    it "abaixo do limite não acusa, no limite é aviso e no dobro é erro" do
      drops(dev("Teste Pouco"), 2)
      drops(dev("Teste Limite"), 3)
      drops(dev("Teste Dobro"), 6)
      f = found("unstable")
      expect(f.keys).to contain_exactly("Teste Limite", "Teste Dobro")
      expect(f["Teste Limite"]).to have_attributes(severity: "warn", fixes: include("edit")) # reconectar só onde o driver deixa
      expect(Diagnostics::Rules::Unstable.fixes(nil, nil)).to eq(%w[reconnect edit])
      expect(f["Teste Limite"].detail).to match(/\A3 quedas em 7 dias · última há \d+ (h|dias)\z/)
      expect(f["Teste Limite"].reason).to include("energia", "rede", "superaquecimento")
      expect(f["Teste Dobro"].severity).to eq("error")
    end

    it "quedas no mesmo minuto contam uma só" do
      d = dev("Teste Câmera")
      extra = create(:point, device: d, site: site, name: "Teste Câmera movimento", capability: "motion")
      at = 2.days.ago.change(sec: 0)
      [ d.points.first, extra ].each { |p| drop(p, at) }
      drop(d.points.first, at + 1.hour)
      expect(Diagnostics::Context.new(site, now: now).drops[d.id].size).to eq(2)
      expect(found("unstable")).to be_empty
    end

    it "stale não conta, erro conta" do
      d = dev("Teste Sensor")
      3.times { |i| drop(d.points.first, 2.days.ago + i.hours, to: "stale") }
      expect(found("unstable")).to be_empty
      3.times { |i| drop(d.points.first, 1.day.ago + i.hours, to: "error") }
      expect(found("unstable").keys).to eq([ "Teste Sensor" ])
    end

    it "queda curta não conta" do
      d = dev("Teste Pisca")
      3.times { |i| Event.create!(site: site, point: d.points.first, kind: "quality", payload: { "to" => "unavailable" }, at: 2.days.ago + i.hours) }
      3.times { |i| Event.create!(site: site, point: d.points.first, kind: "quality", payload: { "to" => "good" }, at: 2.days.ago + i.hours + 20.seconds) }
      expect(found("unstable")).to be_empty
    end

    it "queda em massa (servidor, rede, integração) não conta para ninguém" do
      list = Array.new(5) { |i| dev("Teste Massa #{i}") }
      3.times { |h| list.each { |d| drop(d.points.first, 2.days.ago.change(sec: 0) + h.hours) } }
      expect(found("unstable")).to be_empty
      site.update!(settings: site.settings.deep_merge("device_health" => { "values" => { "unstable_mass_devices" => 6 } }))
      expect(found("unstable").size).to eq(5)
    end

    it "aparelho sem sinal agora fica só com Sem sinal; removido não entra" do
      drops(dev("Teste Fora", status: "offline", last_seen_at: 3.hours.ago), 3)
      drops(dev("Teste Removido", removed_at: 1.hour.ago), 3)
      expect(keys).to contain_exactly([ "offline", "Teste Fora" ], [ "removed", "Teste Removido" ])
    end

    it "aparelho coberto por hub fora não entra" do
      hub = dev("Teste Hub", status: "offline", last_seen_at: 2.hours.ago, external_id: "hub1")
      child = dev("Teste Filho", address: { "via" => "hub1" })
      drops(child, 3)
      readings(uptime(child), [ 10, 0.1, 1, 0.2, 5, 0.5 ])
      expect(Diagnostics::Context.new(site, now: now).covered?(child)).to be(true)
      expect(keys).to contain_exactly([ "offline", hub.name ])
    end

    it "o limiar e a janela mudados no local valem" do
      d = dev("Teste Roteador")
      drops(d, 2, start: 3.days.ago)
      expect(found("unstable")).to be_empty
      Diagnostics.update_settings!(site, { "unstable_drops" => "2" })
      expect(found("unstable").keys).to eq([ "Teste Roteador" ])
      Diagnostics.update_settings!(site, { "unstable_days" => "1" })
      expect(found("unstable")).to be_empty
    end

    it "tempo ligado que volta a zero conta reinício, e quem reiniciou não tem também Cai e volta" do
      router = dev("Teste Roteador")
      readings(uptime(router), [ 10, 11, 0.1, 1, 0.2, 5, 0.5 ])
      drops(router, 3)
      smlight = dev("Teste Coordenador")
      readings(uptime(smlight, unit: "s"), [ 100, 200, 300 ])
      other = dev("Teste Outro")
      readings(uptime(other, unit: "%"), [ 10, 1, 10, 1, 10, 1 ])
      f = found("rebooted")
      expect(f.keys).to eq([ "Teste Roteador" ])
      expect(f["Teste Roteador"]).to have_attributes(severity: "warn", fixes: include("edit"))
      expect(Diagnostics::Rules::Rebooted.fixes(nil, nil)).to eq(%w[reconnect edit])
      expect(f["Teste Roteador"].detail).to start_with("Reiniciou 3 vezes em 7 dias · última há")
      expect(f["Teste Roteador"].reason).to include("watchdog", "superaquecimento", "energia")
      expect(found("unstable")).to be_empty
    end

    it "ligado desde (Sistema) que oscila 1 min não conta, o que pula conta" do
      server = dev("Teste Servidor")
      p = create(:point, device: server, site: site, name: "Servidor ligado desde", capability: "datetime", address: { "field" => "host_up_since" })
      base = Time.zone.parse("2026-11-01 08:00")
      readings(p, [ base, base + 1.minute, base, base + 1.minute ].map(&:iso8601))
      expect(found("rebooted")).to be_empty
      readings(p, [ base + 1.day, base + 2.days, base + 3.days ].map(&:iso8601), start: 1.day.ago)
      expect(found("rebooted").keys).to eq([ "Teste Servidor" ])
    end

    it "avisa pelo unstable_notify, sem depender do battery_notify" do
      drops(dev("Teste DVR"), 3)
      bat = create(:point, device: dev("Teste Sensor"), site: site, name: "Teste Bateria", capability: "measure", device_class: "battery", value: 8)
      Diagnostics.update_settings!(site, { "battery_notify" => "0" })
      expect { Diagnostics.notify!(tenant) }.to change(Notification, :count).by(1)
      expect(Notification.last.title).to eq("Cai e volta: Teste DVR")
      expect { Diagnostics.notify!(tenant) }.not_to change(Notification, :count)
      Notification.delete_all
      Diagnostics.update_settings!(site, { "battery_notify" => "1", "unstable_notify" => "0" })
      expect { Diagnostics.notify!(tenant) }.to change(Notification, :count).by(1)
      expect(Notification.last.title).to eq("Bateria baixa: #{bat.name}")
      Notification.delete_all
      Diagnostics.update_settings!(site, { "battery_notify" => "0" })
      expect { Diagnostics.notify!(tenant) }.not_to change(Notification, :count)
    end
  end

  # issues#148: DVR com a conta do log (DvrLogs): motivo do reinício no aviso e na Saúde, sem atrasar o aviso.
  describe "motivo pelo log do DVR" do
    around { |ex| travel_to(Time.zone.parse("2026-12-06T15:00:00Z")) { ex.run } }

    def dvr_dev(log_state: nil)
      d = dev("Teste DVR", driver: "go2rtc", address: { "host" => "dvr.exemplo.test", "events" => "dahua", "log_username" => "admin" },
                           log_credential: "senha-teste", log_state: log_state)
      3.times { |i| Event.create!(site: site, point: d.points.first, kind: "quality", payload: { "to" => "unavailable" }, at: 20.hours.ago + (i * 2).hours) }
      3.times { |i| Event.create!(site: site, point: d.points.first, kind: "quality", payload: { "to" => "good" }, at: 20.hours.ago + (i * 2).hours + 5.minutes) }
      d
    end

    let(:stored) { { "reboots" => [ { "at" => "2026-12-05T06:12:00Z", "reason" => "scheduled", "raw" => "AutoMaintain" } ], "last" => { "result" => "ok" } } }

    it "o aviso espera a leitura e traz o motivo e a hora; depois do aviso da semana não lê de novo" do
      dvr_dev(log_state: stored)
      at = Time.zone.parse("2026-12-06T06:12:00Z").in_time_zone("America/Sao_Paulo")
      allow(DvrLogs).to receive(:await).and_return({ "at" => at, "reason" => "power", "raw" => "PowerFault" })
      expect { Diagnostics.notify!(tenant) }.to change(Notification, :count).by(1)
      body = Notification.last.body
      expect(body).to end_with("· última: queda de energia às 03:12")
      expect(body).to include("3 quedas em 7 dias")
      expect(body).not_to include("último reinício no log")
      expect(DvrLogs).to have_received(:await).with(have_attributes(name: "Teste DVR"), since: kind_of(Time), now: kind_of(Time))
      expect { Diagnostics.notify!(tenant) }.not_to change(Notification, :count)
      expect(DvrLogs).to have_received(:await).once
    end

    it "leitura que falha ou demora: o aviso sai igual ao da parte 1, sem o motivo guardado" do
      d = dvr_dev(log_state: stored)
      allow(DvrLogs).to receive(:await).and_return(nil)
      Diagnostics.notify!(tenant)
      f = run.find { |x| x.name == d.name && x.rule.key == "unstable" }
      expect(Notification.last.body).to eq("#{f.reason} · #{f.detail.split(' · ').first(2).join(' · ')}")
      expect(Notification.last.body).not_to include("última:")
    end

    it "a Saúde mostra o último motivo guardado" do
      d = dvr_dev(log_state: stored)
      f = run.find { |x| x.name == d.name && x.rule.key == "unstable" }
      expect(f.rule.key).to eq("unstable")
      expect(f.detail).to end_with("último reinício no log do DVR: reinício agendado em #{I18n.l(Time.zone.parse('2026-12-05T06:12:00Z').in_time_zone('America/Sao_Paulo'), format: :short)}")
      d.update_column(:log_state, nil)
      expect(run.find { |x| x.name == d.name && x.rule.key == "unstable" }.detail).not_to include("log do DVR")
    end

    it "sem conta do log o aviso não espera nada" do
      d = dvr_dev
      d.update!(log_username: "")
      expect { Diagnostics.notify!(tenant) }.to change(Notification, :count).by(1)
      expect(a_request(:get, /dvr\.exemplo\.test/)).not_to have_been_made
    end
  end

  describe "reparos" do
    it "reconectar só lê (PollDeviceJob com reconnect) e varrer pede a varredura" do
      i = tuya_integration([])
      d = dev("Teste Tomada", driver: "tuya_local", status: "offline", last_seen_at: 3.hours.ago, integration: i, external_id: "q", address: { "host" => "192.168.0.3" })
      f = run.find { |x| x.rule.key == "offline" }
      expect(f.fixes).to include("reconnect", "scan")
      expect { Diagnostics.fix("reconnect").call(f, user: nil) }.to have_enqueued_job(PollDeviceJob).with(d.id, reconnect: true)
      expect { Diagnostics.fix("scan").call(f, user: nil) }.to have_enqueued_job(SyncIntegrationJob)
      expect(Command.count).to eq(0)
    end

    it "parear de novo só aparece com a rota configurada" do
      d = dev("Teste Zigbee", driver: "mqtt", status: "offline", last_seen_at: 3.hours.ago)
      cfg = Diagnostics.config
      allow(Diagnostics).to receive(:config).and_return(cfg.merge("pair_route" => nil))
      expect(run.first.fixes).not_to include("pair")
      allow(Diagnostics).to receive(:config).and_return(cfg)
      f = run.first
      expect(f.fixes).to include("pair")
      expect(Diagnostics.fix("pair").url(f)).to eq("/locais/#{site.id}/parear/zigbee2mqtt?device_id=#{d.id}")
    end
  end
end
