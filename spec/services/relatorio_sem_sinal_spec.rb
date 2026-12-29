require "rails_helper"

# Rotina diária de aparelhos sem sinal (issues#115, docs/confiabilidade.md):
# reparo a partir das 07:30 e relatório às 08:00 no fuso da instalação, IP
# novo do anúncio UDP, varredura uma vez por integração por dia e o fim do
# aviso repetido. Nenhum aparelho é comandado: a reconexão é a leitura do
# "Reconectar" (aqui trocada por um dublê) e nada sai para a rede.
RSpec.describe SignalReport do
  let(:tenant) { create(:tenant) }
  let!(:site) { within(tenant) { create(:site, name: "Teste Casa") } }
  # 06/12/2026 08:05 em São Paulo (o fuso do primeiro local).
  let(:now) { Time.find_zone("America/Sao_Paulo").local(2026, 12, 6, 8, 5) }

  around { |ex| within(tenant) { travel_to(now) { ex.run } } }

  def device(name, status: "offline", seen: 3.hours.ago, host: "192.168.68.10", **attrs)
    d = create(:device, site: site, name: name, driver: "tuya_local", status: status, last_seen_at: seen, external_id: "id-#{name.parameterize}",
                        address: host ? { "host" => host, "version" => "3.3" } : {}, credential: "k" * 16, **attrs)
    create(:point, device: d, site: site, name: "#{name} relé", capability: "onoff", value: false, address: { "dps" => "1", "code" => "switch_1" })
    d
  end

  # Reconectar: `back` = os aparelhos que voltam (a leitura grava online e o contato).
  def stub_reconnect(back: [])
    allow(Polling).to receive(:poll_device) do |id, reconnect: false|
      d = Device.find(id)
      next false unless back.include?(d.id)

      d.update_columns(status: "online", last_seen_at: Time.current)
      true
    end
  end

  def repaired_on = tenant.reload.settings.dig("signal_report", "repaired_on")

  describe "quem entra" do
    it "sem sinal há mais de 1 h entra; queda de minutos, virtual, desativado e removido ficam de fora" do
      fora = device("Teste Fora")
      device("Teste Caiu Agora", seen: 20.minutes.ago)
      device("Teste Desativado", disabled: true)
      device("Teste Removido", removed_at: 1.day.ago)
      create(:device, site: site, name: "Teste Virtual", driver: "virtual", status: "offline", last_seen_at: 2.days.ago)
      device("Teste Online", status: "online")
      expect(described_class.pending(site, now).map(&:first)).to eq([ fora ])
    end

    it "comandos falhando em seguida também contam, sem o limite de 24 h do dead_devices" do
      d = device("Teste Falhando", status: "online", seen: 2.hours.ago)
      3.times { |i| Command.create!(point: d.points.sole, command: "on", status: "failed", created_at: now - (10 - i).minutes, site: site, source: "web") }
      expect(described_class.pending(site, now).map(&:first)).to eq([ d ])
      expect(Reliability.dead_devices(site, now: now)).to be_empty
    end
  end

  describe ".repair!" do
    it "o que volta no reconectar vai para \"Reparados hoje\" e não conta como pendente" do
      volta = device("Teste Volta")
      fica = device("Teste Fica")
      stub_reconnect(back: [ volta.id ])
      described_class.repair!(tenant, now)

      expect(DeviceRepair.find_by(device: volta).steps.map { |s| s.values_at("step", "result") }).to eq([ %w[reconnect ok] ])
      expect(DeviceRepair.find_by(device: volta)).to be_recovered
      report = described_class.build([ site ], tenant: tenant, now: now)
      expect(report.repaired.map(&:device)).to eq([ volta ])
      expect(report.pending.map(&:device)).to eq([ fica ])
      expect(report.ran).to be(true)
    end

    it "aplica o IP novo do anúncio UDP com AuditEvent (origem udp) e reconecta de novo" do
      d = device("Teste Portão", host: "192.168.68.10")
      d.update_columns(announced_host: "192.168.68.77", announced_at: 5.minutes.ago)
      allow(Polling).to receive(:poll_device) do |id, reconnect: false|
        dev = Device.find(id)
        next false unless dev.address["host"] == "192.168.68.77"

        dev.update_columns(status: "online", last_seen_at: Time.current)
        true
      end
      described_class.repair!(tenant, now)

      expect(d.reload.address["host"]).to eq("192.168.68.77")
      audit = AuditEvent.find_by(action: "device.ip_update", auditable_id: d.id)
      expect(audit.user_id).to be_nil
      expect(audit.details).to include("from" => "192.168.68.10", "to" => "192.168.68.77", "source" => "udp")
      expect(DeviceRepair.find_by(device: d).steps.map { |s| s.values_at("step", "result") }).to eq([ %w[reconnect failed], %w[apply_ip ok], %w[reconnect ok] ])
    end

    it "varre a conta uma vez por integração por dia, só a que tem aparelho sem sinal" do
      conta = Integration.create!(site: site, name: "Teste Tuya", driver: Integrations::TuyaPlugin.driver, status: "ok")
      outra = Integration.create!(site: site, name: "Teste Outra", driver: Integrations::TuyaPlugin.driver, status: "ok")
      a = device("Teste A", integration: conta)
      b = device("Teste B", integration: conta)
      device("Teste C", status: "online", integration: outra)
      stub_reconnect
      allow(Integrations).to receive(:start_sync!).and_return(true)

      described_class.repair!(tenant, now)
      expect(Integrations).to have_received(:start_sync!).with(conta).once
      expect(Integrations).not_to have_received(:start_sync!).with(outra)
      expect([ a, b ].map { |d| DeviceRepair.find_by(device: d).step("scan")["result"] }).to contain_exactly("requested", "already")

      # Mesmo dia, nova volta (reinício): nada é tentado de novo.
      described_class.repair!(tenant, now + 30.minutes)
      expect(Integrations).to have_received(:start_sync!).once
    end

    it "nunca cria comando nem chama o driver para executar" do
      device("Teste Sirene")
      stub_reconnect
      expect_any_instance_of(Drivers::TuyaLocal).not_to receive(:execute) # rubocop:disable RSpec/AnyInstance
      expect { described_class.repair!(tenant, now) }.not_to change(Command, :count)
    end

    it "na sombra a rotina não roda e o aviso não sai" do
      device("Teste Fora")
      tenant.update!(settings: tenant.settings.merge("shadow" => true))
      stub_reconnect
      expect { described_class.run(tenant, now) }.not_to change(Notification, :count)
      expect(Polling).not_to have_received(:poll_device)
      expect(DeviceRepair.count).to eq(0)
    end

    it "apaga o que passou da retenção" do
      d = device("Teste Velho", status: "online")
      DeviceRepair.create!(device: d, site: site, day: (now - 31.days).to_date)
      DeviceRepair.create!(device: d, site: site, day: (now - 2.days).to_date)
      described_class.tick(now)
      expect(DeviceRepair.pluck(:day)).to eq([ (now - 2.days).to_date ])
    end
  end

  describe ".run (hora no fuso da instalação)" do
    it "antes das 07:30 locais nada; 07:30 repara; 08:00 avisa uma vez" do
      device("Teste Fora")
      stub_reconnect
      zone = Notifications.zone(tenant)

      described_class.run(tenant, zone.local(2026, 12, 6, 7, 20))
      expect(repaired_on).to be_nil

      described_class.run(tenant, zone.local(2026, 12, 6, 7, 35))
      expect(repaired_on).to eq("2026-12-06")
      expect(Notification.where(dedup_key: described_class.dedup_key(tenant, Date.new(2026, 12, 6)))).to be_empty

      described_class.run(tenant, zone.local(2026, 12, 6, 8, 0))
      described_class.run(tenant, zone.local(2026, 12, 6, 8, 10))
      expect(Notification.where(dedup_key: described_class.dedup_key(tenant, Date.new(2026, 12, 6))).count).to eq(1)
    end

    it "outro fuso: 08:00 em Lisboa não é 08:00 em São Paulo" do
      site.update!(timezone: "Europe/Lisbon")
      device("Teste Fora", seen: 2.days.ago)
      stub_reconnect
      # 07:10 em Lisboa (04:10 em São Paulo): ainda não; 08:00 em Lisboa (05:00 em São Paulo): repara e avisa.
      described_class.run(tenant, Time.find_zone("Europe/Lisbon").local(2026, 12, 6, 7, 10))
      expect(repaired_on).to be_nil
      described_class.run(tenant, Time.find_zone("Europe/Lisbon").local(2026, 12, 6, 8, 0))
      expect(repaired_on).to eq("2026-12-06")
      expect(Notification.where(kind: "sistema").count).to eq(1)
    end

    it "servidor fora às 07:30: repara quando volta e só depois manda o relatório" do
      device("Teste Fora")
      stub_reconnect
      described_class.run(tenant, Notifications.zone(tenant).local(2026, 12, 6, 10, 0))
      expect(Polling).to have_received(:poll_device).once
      expect(Notification.count).to eq(1)
    end

    it "relatório mandado de manhã não volta à tarde quando outro aparelho cai" do
      device("Teste Fora")
      stub_reconnect
      described_class.run(tenant, now)
      device("Teste Caiu Depois", seen: 2.hours.ago)
      described_class.run(tenant, now + 6.hours)
      expect(Notification.count).to eq(1)
    end
  end

  describe ".report!" do
    before { stub_reconnect }

    it "sem pendência não manda nada" do
      device("Teste Online", status: "online")
      described_class.repair!(tenant, now)
      expect(described_class.report!(tenant, now)).to be_nil
      expect(Notification.count).to eq(0)
    end

    it "aviso único do dia para dono e administradores, crítico primeiro no título" do
      device("Teste Lâmpada", seen: 3.hours.ago)
      device("Teste Tomada", seen: 3.days.ago)
      device("Teste Portão da frente", seen: 5.hours.ago)
      described_class.repair!(tenant, now)
      n = described_class.report!(tenant, now)

      expect(n.user_id).to be_nil
      expect(n.title).to eq("Teste Portão da frente e mais 2 aparelhos sem sinal")
      expect(n.body).to eq("3 pendente(s) · 2 novo(s) · 0 reparado(s) hoje")
      expect(n.data).to include("url" => "/saude-aparelhos/relatorio", "tag" => "relatorio-sem-sinal", "priority" => "high")
      expect(n.dedup_key).to eq("relatorio-sem-sinal:#{tenant.id}:2026-12-06")
      expect(described_class.report!(tenant, now + 1.minute)).to be_nil
    end

    it "erro no envio não marca o dia: o próximo tick tenta de novo" do
      device("Teste Lâmpada", seen: 3.hours.ago)
      described_class.repair!(tenant, now)
      allow(Notifier).to receive(:notify!).and_raise(ActiveRecord::ConnectionTimeoutError)
      expect { described_class.report!(tenant, now) }.to raise_error(ActiveRecord::ConnectionTimeoutError)
      expect(described_class.state(tenant)["reported_on"]).to be_nil

      allow(Notifier).to receive(:notify!).and_call_original
      described_class.run(tenant, now + 10.minutes)
      expect(Notification.where(dedup_key: described_class.dedup_key(tenant, Date.new(2026, 12, 6))).count).to eq(1)
      expect(described_class.state(tenant)["reported_on"]).to eq("2026-12-06")
    end

    it "separa novo de antigo, crítico no topo por ponto crítico, capacidade ou nome" do
      lamp = device("Teste Lâmpada", seen: 3.hours.ago)
      velho = device("Teste Tomada", seen: 3.days.ago)
      sirene = device("Teste Sirene", seen: 4.days.ago)
      tranca = device("Teste Tranca", seen: 2.hours.ago)
      tranca.points.sole.update!(risk: "critical")
      motor = device("Teste Motor", seen: 2.hours.ago)
      motor.points.sole.update!(capability: "gate", value: nil)
      report = described_class.build([ site ], tenant: tenant, now: now).sites.sole

      expect(report.critical.map(&:device)).to contain_exactly(sirene, tranca, motor)
      expect(report.pending.first(3).map(&:device)).to contain_exactly(sirene, tranca, motor)
      expect(report.fresh.map(&:device)).to eq([ lamp ])
      expect(report.old.map(&:device)).to eq([ velho ])
      expect(report.critical.find { |e| e.device == sirene }.fresh).to be(false)
    end

    it "causa e o que precisa da pessoa por regra e driver; contato local e da nuvem separados" do
      d = device("Teste Câmera", seen: 2.days.ago, cloud_seen_at: 10.minutes.ago)
      zig = create(:device, site: site, name: "Teste Sensor", driver: "mqtt", status: "offline", last_seen_at: 2.days.ago)
      e = described_class.build([ site ], tenant: tenant, now: now).pending.index_by(&:device)
      expect(e[d]).to have_attributes(cause: "offline", need: "cloud", cloud_at: be_within(1.second).of(10.minutes.ago))
      expect(e[d].local_at).to be_within(1.second).of(2.days.ago)
      expect(e[zig]).to have_attributes(cause: "offline", need: "pair", cloud_at: nil)

      d.update_columns(announced_host: "192.168.68.99", announced_at: 1.minute.ago)
      expect(described_class.build([ site ], tenant: tenant, now: now).pending.find { |x| x.device == d }).to have_attributes(cause: "ip_changed", need: "ip_changed")
    end

    it "título sem crítico só conta; um crítico sozinho vai pelo nome" do
      device("Teste Lâmpada")
      described_class.repair!(tenant, now)
      expect(described_class.report!(tenant, now).title).to eq("1 aparelho sem sinal")

      Notification.delete_all
      Device.update_all(name: "Teste Sirene") # rubocop:disable Rails/SkipsModelValidations
      expect(described_class.title(described_class.build([ site ], tenant: tenant, now: now))).to eq("Teste Sirene sem sinal")
    end
  end

  describe "fim do aviso repetido de aparelho sem sinal" do
    let!(:admin) { create(:user, tenant: tenant, role: "owner") }

    it "o HealthCheckJob rodando várias vezes não avisa de aparelho sem sinal, e a Saúde segue mostrando" do
      device("Teste Portão", seen: 3.days.ago)
      4.times do
        HealthCheckJob.perform_now
        travel 10.minutes
      end
      expect(Notification.where("title ILIKE ?", "%sem sinal%")).to be_empty

      devices = Health.run(tenant, only: "devices").sole.items.find { |i| i.key.end_with?(":offline") }
      expect(devices).to have_attributes(status: "error", quiet: true)
      dead = Health.run(tenant, only: "reliability").sole.items.find { |i| i.key.end_with?(":dead") }
      expect(dead).to have_attributes(status: "warn", quiet: true)
    end

    it "os outros avisos da Saúde continuam (falhas seguidas)" do
      d = device("Teste Bomba", status: "online", seen: 1.minute.ago)
      3.times { |i| Command.create!(point: d.points.sole, command: "on", status: "failed", error: "x", created_at: now - (5 - i).minutes, site: site, source: "web") }
      HealthCheckJob.perform_now
      expect(Notification.where("title LIKE ?", "Confiabilidade:%comandos seguidos falharam")).to exist
    end

    it "a conferência da nuvem a cada 10 min não devolve o \"bom\" ao ponto do aparelho com IP sem sinal na rede" do
      d = device("Teste Portão", status: "online", seen: 2.days.ago)
      point = d.points.sole
      3.times do
        allow(Drivers::TuyaLocal).to receive(:connection_for).and_raise(Errno::EHOSTUNREACH)
        Polling.poll_device(d.id) # leitura local falha → indisponível
        Integrations::TuyaPlugin.apply(d.reload, { "online" => true, "state" => { "switch_1" => true } }) # conferência da nuvem
      end
      expect(point.reload).to have_attributes(quality: "unavailable", value: true)
      expect(point.events.where(kind: "quality").count).to eq(1)
    end
  end

  # issues#416: o passo "probe" reencontra o IP do tuya_local pela sonda da sub-rede (DHCP mudou).
  describe "passo probe" do
    before do
      stub_const("ENV", ENV.to_h.merge("MDNS_SUBNET" => "192.168.68.0/24"))
      allow(Tuya::Probe).to receive(:port_open?) { |ip, *| ip == "192.168.68.150" }
      allow(Tuya::Probe).to receive(:read_status) { |d, ip, v| { "1" => true } if ip == "192.168.68.150" && v == "3.5" && d.name == "Teste Mudou" }
    end

    it "uma sonda para todos da instalação: achou grava o IP (AuditEvent source probe) e reconecta; o outro fica none" do
      mudou = device("Teste Mudou")
      sumiu = device("Teste Sumiu")
      stub_reconnect(back: [])
      allow(Polling).to receive(:poll_device) { |id, **| Device.find(id).host == "192.168.68.150" }
      described_class.repair!(tenant, now)
      expect(mudou.reload.address).to eq("host" => "192.168.68.150", "version" => "3.5")
      ev = AuditEvent.find_by(action: "device.ip_update", auditable_id: mudou.id)
      expect(ev.details).to eq("from" => "192.168.68.10", "to" => "192.168.68.150", "source" => "probe")
      steps = DeviceRepair.find_by(device: mudou).steps.map { |x| x.values_at("step", "result", "detail") }
      expect(steps).to include([ "probe", "ok", "192.168.68.10 → 192.168.68.150" ], [ "reconnect", "ok", nil ])
      expect(DeviceRepair.find_by(device: sumiu).steps.map { |x| x.values_at("step", "result") }).to include(%w[probe none])
      expect(Tuya::Probe).to have_received(:port_open?).exactly(254).times
      expect(tenant.reload.settings.dig("signal_report", "probed_on")).to eq(now.to_date.iso8601)
    end

    it "no máximo uma sonda por instalação por dia" do
      device("Teste Sumiu")
      stub_reconnect(back: [])
      store = tenant.settings.merge("signal_report" => { "probed_on" => now.to_date.iso8601 })
      tenant.update!(settings: store)
      described_class.repair!(tenant, now)
      expect(Tuya::Probe).not_to have_received(:port_open?)
    end
  end
end
