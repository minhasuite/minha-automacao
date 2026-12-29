require "rails_helper"

# Tuya da nuvem para a rede local (issues#416): promoção depois de uma leitura de
# estado com a local_key, pelo anúncio UDP ou pela sonda da sub-rede. Nada sai
# para a rede: a Connection é falsa e a porta 6668 é um dublê. Nunca há comando.
RSpec.describe Tuya::GoLocal do
  let(:tenant) { create(:tenant) }
  let!(:site) { within(tenant) { create(:site, name: "Teste Casa") } }
  let(:integration) { within(tenant) { site.integrations.create!(driver: "tuya", name: "Smart Life", credentials: { "user_code" => "x" }.to_json) } }
  let(:cache) { ActiveSupport::Cache::MemoryStore.new }

  around { |ex| within(tenant) { ex.run } }

  before do
    allow(Rails).to receive(:cache).and_return(cache)
    stub_const("ENV", ENV.to_h.merge("MDNS_SUBNET" => "192.168.68.0/24"))
  end

  def cloud_device(name = "Teste Interruptor", key: "k" * 16, **attrs)
    d = create(:device, site: site, name: name, driver: "tuya_cloud", integration: integration, external_id: "id-#{name.parameterize}",
                        credential: key, address: {}, poll_s: 0, **attrs)
    create(:point, device: d, site: site, name: "#{name} relé", capability: "onoff", address: { "dps" => "1", "code" => "switch_1" })
    d
  end

  # Aparelho falso: responde ao estado só em `at` (IP), na `version` e com a chave `key`. `sent` guarda o que saiu.
  def fake_tuya(at:, version: "3.5", key: "k" * 16, dps: { "1" => true })
    sent = []
    ok_version = version
    allow(Tuya::Connection).to receive(:new) do |host:, local_key:, **opts|
      conn = instance_double(Tuya::Connection, close: nil)
      allow(conn).to receive(:connect) do
        raise Tuya::Connection::ConnectError, "sem conexão" unless host == at

        conn
      end
      allow(conn).to receive(:status) do
        raise Tuya::Connection::Error, "o aparelho não respondeu" unless local_key == key && opts[:version] == ok_version

        dps
      end
      allow(conn).to receive(:set) { |x| sent << x }
      allow(conn).to receive(:write_dps) { |x| sent << x }
      conn
    end
    allow(Tuya::Probe).to receive(:port_open?) { |ip, *| ip == at }
    sent
  end

  describe ".promote! / pelo anúncio UDP" do
    it "vira tuya_local com host e versão, mantém id, integração, chave, pontos e o código da nuvem; AuditEvent e ouvinte" do
      d = cloud_device
      point = d.points.sole
      d.update_columns(announced_host: "192.168.68.142", announced_at: 1.minute.ago)
      sent = fake_tuya(at: "192.168.68.142", version: "3.5")

      expect(described_class.run([ d.id ])).to eq([ d.id ])
      d.reload
      expect(d).to have_attributes(driver: "tuya_local", integration_id: integration.id, external_id: "id-teste-interruptor", credential: "k" * 16, listen: true, poll_s: 0)
      expect(d.address).to eq("host" => "192.168.68.142", "version" => "3.5")
      expect(d.points.sole).to have_attributes(id: point.id, address: { "dps" => "1", "code" => "switch_1" }, value: true)
      ev = AuditEvent.find_by(action: "device.go_local", auditable_id: d.id)
      expect(ev.details).to eq("from_driver" => "tuya_cloud", "to_driver" => "tuya_local", "host" => "192.168.68.142", "version" => "3.5", "source" => "udp")
      expect(sent).to be_empty
      expect(described_class.connection_mode(d)).to eq("local")
    end

    it "a versão anunciada é a primeira a testar" do
      d = cloud_device
      d.update_columns(announced_host: "192.168.68.142", announced_at: 1.minute.ago)
      fake_tuya(at: "192.168.68.142", version: "3.3")
      described_class.run([ d.id ], versions: { d.id => "3.3" })
      expect(Tuya::Connection).to have_received(:new).once
      expect(d.reload.address["version"]).to eq("3.3")
    end

    it "a varredura seguinte não desfaz: casa o tuya_local pelo match_drivers e não mexe no driver" do
      d = cloud_device
      d.update_columns(announced_host: "192.168.68.142", announced_at: 1.minute.ago)
      fake_tuya(at: "192.168.68.142")
      described_class.run([ d.id ])
      entry = { "id" => d.external_id, "kind" => "tuya_cloud", "match_drivers" => Tuya::Cloud::DRIVERS, "secret" => "k" * 16, "address" => {},
                "points" => [ { "name" => "relé", "capability" => "onoff", "address" => { "dps" => "1", "code" => "switch_1" } } ] }
      Integrations.reconcile(integration, [ entry ])
      expect(d.reload).to have_attributes(driver: "tuya_local", removed_at: nil)
      expect(d.address["host"]).to eq("192.168.68.142")
      expect(d.points.count).to eq(1)
      expect(Integrations.matched_ids(integration.reload.tap { |i| i.update!(inventory: [ entry ].to_json) })).to include(d.external_id)
    end

    it "sem o ouvinte pelo ajuste da instalação" do
      described_class.configure!(tenant, "auto_local" => "1", "listen_on_local" => "0")
      d = cloud_device
      d.update_columns(announced_host: "192.168.68.142", announced_at: 1.minute.ago)
      fake_tuya(at: "192.168.68.142")
      described_class.run([ d.id ])
      expect(d.reload).to have_attributes(driver: "tuya_local", listen: false, poll_s: 0)
    end

    it "sub-dispositivo do hub e aparelho sem local_key ficam na nuvem" do
      hub_child = cloud_device("Teste Sensor", address: { "via" => "hub-1" })
      sem_chave = cloud_device("Teste Sem Chave", key: nil)
      [ hub_child, sem_chave ].each { |d| d.update_columns(announced_host: "192.168.68.142", announced_at: 1.minute.ago) }
      fake_tuya(at: "192.168.68.142")
      described_class.run([ hub_child.id, sem_chave.id ])
      expect([ hub_child.reload.driver, sem_chave.reload.driver ]).to eq(%w[tuya_cloud tuya_cloud])
      expect(Tuya::Connection).not_to have_received(:new)
    end
  end

  describe "pela sonda da sub-rede" do
    it "sem anúncio, acha pela porta 6668 + leitura com a chave (3.5, 3.4, 3.3)" do
      d = cloud_device
      fake_tuya(at: "192.168.68.142", version: "3.4")
      expect(described_class.run([ d.id ])).to eq([ d.id ])
      expect(d.reload).to have_attributes(driver: "tuya_local", address: { "host" => "192.168.68.142", "version" => "3.4" })
      expect(AuditEvent.find_by(action: "device.go_local").details["source"]).to eq("probe")
      expect(Tuya::Probe).to have_received(:port_open?).exactly(254).times
    end

    it "chave errada: fica tuya_cloud, sem AuditEvent" do
      d = cloud_device(key: "x" * 16)
      fake_tuya(at: "192.168.68.142")
      expect(described_class.run([ d.id ])).to eq([])
      expect(d.reload.driver).to eq("tuya_cloud")
      expect(AuditEvent.where(action: "device.go_local")).to be_empty
    end

    it "nenhum IP respondeu" do
      d = cloud_device
      fake_tuya(at: "10.9.9.9")
      expect(described_class.run([ d.id ])).to eq([])
      expect(Tuya::Connection).not_to have_received(:new)
      expect(d.reload.driver).to eq("tuya_cloud")
    end

    it "sem sub-rede (sem MDNS_SUBNET e APP_HOST público ou vazio) não sonda" do
      stub_const("ENV", ENV.to_h.except("MDNS_SUBNET").merge("APP_HOST" => "casa.exemplo.com"))
      d = cloud_device
      fake_tuya(at: "192.168.68.142")
      expect(described_class.run([ d.id ])).to eq([])
      expect(Tuya::Probe).not_to have_received(:port_open?)
    end

    it "sem MDNS_SUBNET, usa o /24 do APP_HOST privado" do
      stub_const("ENV", ENV.to_h.except("MDNS_SUBNET").merge("APP_HOST" => "192.168.68.10:3000"))
      expect(Tuya::Probe.subnet).to eq("192.168.68.0/24")
    end

    it "sub-rede pública ou grande demais é recusada" do
      d = cloud_device
      fake_tuya(at: "8.8.8.8")
      stub_const("ENV", ENV.to_h.merge("MDNS_SUBNET" => "8.8.8.0/24"))
      expect(described_class.run([ d.id ])).to eq([])
      expect(Tuya::Probe).not_to have_received(:port_open?)
      expect(Tuya::Probe.hosts("10.0.0.0/16")).to eq([])
      t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect(Tuya::Probe.hosts("10.0.0.0/8")).to eq([])
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0).to be < 1 # recusa sem percorrer os 16 milhões de endereços
      expect(Tuya::Probe.hosts("192.168.68.0/22").size).to eq(1022)
    end

    it "pula o IP de aparelho com o ouvinte conectado" do
      busy = create(:device, site: site, name: "Teste Ouvinte", driver: "tuya_local", address: { "host" => "192.168.68.142" })
      allow(Tuya::Listener).to receive(:connected_ids).and_return([ busy.id ])
      d = cloud_device
      fake_tuya(at: "192.168.68.142")
      expect(described_class.run([ d.id ])).to eq([])
      expect(Tuya::Probe).not_to have_received(:port_open?).with("192.168.68.142")
    end

    it "automática no máximo uma vez por dia por instalação; o botão sonda sempre" do
      d = cloud_device
      fake_tuya(at: "10.9.9.9")
      described_class.run([ d.id ])
      described_class.run([ d.id ])
      expect(Tuya::Probe).to have_received(:port_open?).exactly(254).times
      described_class.run([ d.id ], mode: "manual")
      expect(Tuya::Probe).to have_received(:port_open?).exactly(508).times
      expect(described_class.search(d)).to include("status" => "not_found")
    end

    it "com o levar sozinho desligado, o automático não promove; o botão sim" do
      described_class.configure!(tenant, "auto_local" => "0", "listen_on_local" => "1")
      d = cloud_device
      fake_tuya(at: "192.168.68.142")
      expect(described_class.run([ d.id ])).to eq([])
      expect(described_class.queue_announce(d)).to be(false)
      expect(described_class.run([ d.id ], mode: "manual")).to eq([ d.id ])
      expect(described_class.search(d)).to include("status" => "ok", "host" => "192.168.68.142")
      expect(AuditEvent.find_by(action: "device.go_local").details).to include("source" => "manual", "found_by" => "probe")
    end
  end

  describe "fila" do
    include ActiveJob::TestHelper

    it "uma busca por instalação por vez; o anúncio no máximo uma vez por hora por aparelho" do
      d = cloud_device
      expect(described_class.start_search!(d)).to be(true)
      expect(described_class.start_search!(d)).to be(false)
      expect(described_class.search(d)).to include("status" => "searching")
      expect(described_class.queue_announce(d, version: "3.5")).to be(true)
      expect(described_class.queue_announce(d, version: "3.5")).to be(false)
      expect(enqueued_jobs.count { |j| j["job_class"] == "GoLocalJob" }).to eq(2)
    end

    it "depois da varredura e da adoção, os da nuvem com chave entram na fila" do
      d = cloud_device
      cloud_device("Teste Hub Filho", address: { "via" => "hub" })
      integration.update!(inventory: [].to_json)
      allow(Tuya::IrAc).to receive(:refresh)
      Integrations::TuyaPlugin.refresh(integration)
      job = enqueued_jobs.find { |j| j["job_class"] == "GoLocalJob" }
      expect(job["arguments"].first).to eq([ d.id ])
    end
  end
end
