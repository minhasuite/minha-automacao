require "rails_helper"

# Contato local × nuvem (issues#114, docs/saude-aparelhos.md): a nuvem Tuya
# grava só `cloud_seen_at` no aparelho com IP; `status` e `last_seen_at` ficam
# para a rede local. Só leitura: nenhum aparelho é acionado, nenhum ouvinte nem
# conexão sobe (sem rede; WebMock barra o resto).
RSpec.describe "Contato local × nuvem" do # rubocop:disable RSpec/DescribeClass
  let(:tenant) { create(:tenant) }
  let!(:site) { within(tenant) { create(:site, name: "Teste Casa") } }
  let(:now) { Time.current }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  def tuya(name, host: "192.168.68.102", **attrs)
    d = create(:device, site: site, name: name, driver: host ? "tuya_local" : "tuya_cloud", external_id: "id-#{name.parameterize}",
                        address: host ? { "host" => host, "version" => "3.3" } : {}, **attrs)
    create(:point, device: d, site: site, name: "#{name} relé", capability: "onoff", value: false, address: { "dps" => "1", "code" => "switch_1" })
    d
  end

  describe Drivers::TuyaCloud do
    it "no aparelho com IP grava só o contato da nuvem; o ponto recebe o valor" do
      portao = tuya("Teste Portão", status: "offline", last_seen_at: 7.days.ago)
      local = portao.last_seen_at
      described_class.report(portao, { "switch_1" => true }, at: now)
      portao.reload
      expect(portao.status).to eq("offline")
      expect(portao.last_seen_at).to be_within(1.second).of(local)
      expect(portao.cloud_seen_at).to be_within(1.second).of(now)
      expect(portao.points.sole.value).to be(true)
    end

    it "sem IP segue a nuvem como hoje (status, último contato e contato da nuvem)" do
      fechadura = tuya("Teste Fechadura", host: nil, status: "offline", last_seen_at: 3.days.ago)
      described_class.report(fechadura, { "switch_1" => true }, at: now)
      fechadura.reload
      expect(fechadura.status).to eq("online")
      expect(fechadura.last_seen_at).to be_within(1.second).of(now)
      expect(fechadura.cloud_seen_at).to be_within(1.second).of(now)
    end

    it "tuya_local sem IP também segue a nuvem" do
      d = tuya("Teste Sem IP", status: "offline", last_seen_at: 3.days.ago)
      d.update!(address: {})
      described_class.report(d, { "switch_1" => true }, at: now)
      expect(d.reload.status).to eq("online")
    end

    it "depois da leitura local que falhou, a releitura e o MQTT da nuvem não devolvem o online" do
      portao = tuya("Teste Portão", status: "online", last_seen_at: 7.days.ago)
      Drivers::TuyaLocal.unavailable!(portao)
      Integrations::TuyaPlugin.apply(portao.reload, { "online" => true, "state" => { "switch_1" => true } })
      expect(portao.reload.status).to eq("offline")
      described_class.seen!(portao) # bizCode "online" do MQTT
      expect(portao.reload.status).to eq("offline")
      expect(portao.cloud_seen_at).to be > 1.minute.ago
      expect(portao.last_seen_at).to be < 6.days.ago
    end

    it "nuvem dizendo fora do ar continua derrubando o aparelho" do
      portao = tuya("Teste Portão", status: "online", last_seen_at: 1.hour.ago)
      Integrations::TuyaPlugin.apply(portao, { "online" => false })
      expect(portao.reload.status).to eq("offline")
      expect(portao.points.sole.quality).to eq("unavailable")
    end

    it "a resposta local continua renovando status e último contato" do
      portao = tuya("Teste Portão", status: "offline", last_seen_at: 7.days.ago)
      Drivers::TuyaLocal.report(portao, { "1" => true }, at: now)
      expect(portao.reload.status).to eq("online")
      expect(portao.last_seen_at).to be_within(1.second).of(now)
      expect(portao.cloud_seen_at).to be_nil
    end
  end

  describe "selo novo" do
    it "sai com qualquer contato, local ou nuvem" do
      d = tuya("Teste Adotado", discovered_at: 1.day.ago, last_seen_at: nil)
      expect(d.situation).to eq("new")
      expect(site.devices.in_situation("new")).to include(d)
      Drivers::TuyaCloud.report(d, {}, at: now)
      d.reload
      expect(d.last_seen_at).to be_nil
      expect(d.situation).to eq("online")
      expect(site.devices.in_situation("new")).not_to include(d)
      expect(site.devices.in_situation("online")).to include(d)
    end
  end

  describe "Saúde: sem sinal" do
    def finding(device) = Diagnostics.run(site, now: now).find { |f| f.rule.key == "offline" && f.device == device }

    it "conta pelo contato local e diz que a nuvem ainda vê (vence o 'queimado'; gravidade pelo local)" do
      portao = tuya("Teste Portão", status: "offline", last_seen_at: 7.days.ago, cloud_seen_at: 20.minutes.ago)
      f = finding(portao)
      expect(f.since).to be_within(1.second).of(portao.last_seen_at)
      expect(f.severity).to eq("error")
      expect(f.reason).to eq("A nuvem ainda vê o aparelho, mas a rede local não: o IP mudou ou ele saiu do Wi-Fi da casa.")
      expect(f.detail).to eq("Último contato local há 7 dias · pela nuvem há 1 h")
    end

    it "sem nuvem recente: queimado depois de dias, DHCP antes, só o contato local no detalhe" do
      velho = tuya("Teste Velho", status: "offline", last_seen_at: 7.days.ago, cloud_seen_at: 6.days.ago)
      expect(finding(velho).reason).to include("provavelmente queimado")
      expect(finding(velho).detail).to eq("Último contato local há 7 dias · pela nuvem há 6 dias")
      lan = tuya("Teste LAN", host: "192.168.68.103", status: "offline", last_seen_at: now - 3.hours)
      expect(finding(lan).reason).to include("DHCP")
      expect(finding(lan).severity).to eq("warn")
      expect(finding(lan).detail).to eq("Último contato há 3 h")
      nunca = tuya("Teste Nunca", host: "192.168.68.104", status: "offline", last_seen_at: nil, cloud_seen_at: 30.minutes.ago,
                                  created_at: 2.days.ago)
      expect(finding(nunca).detail).to eq("Nunca respondeu · pela nuvem há 1 h")
    end

    it "texto da causa nova em en e es" do
      portao = tuya("Teste Portão", status: "offline", last_seen_at: 7.days.ago, cloud_seen_at: 20.minutes.ago)
      I18n.with_locale(:en) { expect(finding(portao).reason).to start_with("The cloud still sees the device") }
      I18n.with_locale(:es) { expect(finding(portao).detail).to eq("Último contacto local hace 7 días · por la nube hace 1 h") }
    end

    it "o item 'Aparelhos e pontos' mostra o contato local de cada aparelho sem sinal" do
      tuya("Teste Portão", status: "offline", last_seen_at: 7.days.ago, cloud_seen_at: 20.minutes.ago)
      item = Health::Checks::Devices.items(tenant).find { |i| i.key == "#{site.id}:offline" }
      expect(item.status).to eq("error")
      expect(item.detail).to eq("1: Teste Portão (há 7 dias)")
    end
  end

  describe Reliability do
    it "aparelho offline, local velho e nuvem recente não é pulado; sem contato recente, é" do
      portao = tuya("Teste Portão", status: "offline", last_seen_at: 7.days.ago, cloud_seen_at: 20.minutes.ago, created_at: 30.days.ago)
      expect(described_class.signal_lost(portao)).to be_nil
      expect(described_class.dead_devices(site)).to be_empty
      expect(Points::Command.call(portao.points.sole, "on", nil, source: "automation", user: nil).status).to eq("pending")

      portao.update!(cloud_seen_at: 3.days.ago)
      expect(described_class.signal_lost(portao)).to be_within(60).of(3.days)
      expect(described_class.dead_devices(site).map(&:first)).to eq([ portao ])
      expect(Points::Command.call(portao.points.sole, "on", nil, source: "automation", user: nil).status).to eq("skipped")
    end
  end
end
