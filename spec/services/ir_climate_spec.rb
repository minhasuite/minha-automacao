require "rails_helper"

# Ar IR pela rede local (issues#414): os 4 pontos do ar IR com um conjunto da
# biblioteca (IrCodes) e o transporte local. Tudo com dublê de send_code ou com
# o FakeTuyaDevice; nenhum ar de verdade é acionado.
RSpec.describe IrClimate do
  let(:tenant) { create(:tenant) }
  let(:site) { create(:site) }
  let(:integration) do
    site.integrations.create!(driver: "tuya", name: "Smart Life", status: "ok", credentials: {
      "user_code" => "abc", "endpoint" => "https://apigw.tuyaus.com",
      "token" => { "t" => (Time.now.to_f * 1000).to_i, "expire_time" => 7200, "access_token" => "AT", "refresh_token" => "RT" },
      "access_id" => "AID-1234567", "access_secret" => "SEGREDO-0987", "region" => "us"
    }.to_json)
  end
  let(:hub) do
    create(:device, site: site, name: "SKH | Controle Remoto", driver: "tuya_local", external_id: "hub1", credential: FakeTuyaDevice::KEY,
                    address: { "host" => "127.0.0.1", "port" => 1, "version" => "3.3" })
  end
  let(:remote) do
    create(:point, device: hub, site: site, name: "Controle", capability: "remote", writable: true,
                   address: Tuya::Cloud.remote_points("category" => "wnykq").first["address"])
  end
  let(:ac) do
    create(:device, site: site, name: "Ar Condicionado", driver: "tuya_cloud", integration: integration, external_id: "ac1", address: { "via" => "hub1" })
  end
  let(:points) do
    Integrations.add_points(ac, "points" => Tuya::IrAc.points("infrared_ac", "ac1", "hub1"))
    ac.points.reload.index_by { |p| p.address["ir_ac"] }
  end
  let(:set) { IrCodes.climate("1382") }
  let(:fake_transport) do
    klass = Class.new do
      attr_reader :sent
      attr_accessor :down

      def initialize = @sent = []
      def send_code(_point, code) = down ? raise(Errno::EHOSTUNREACH) : (@sent << code)
    end
    klass.const_set(:IR_FORMAT, "tuya")
    klass.new
  end

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  def tuya(code) = IrCodes::Convert.call(code, from: "broadlink", to: "tuya")

  def command(point, cmd, value = nil)
    record = Points::Command.call(point.reload, cmd, value, source: "web", user: nil)
    ExecuteCommandJob.perform_now(record.id)
    record.reload
  end

  def values = points.transform_values { |p| p.reload.value }

  def choose!
    points
    described_class.assign!(ac, set_id: "1382", transport_id: remote.id)
  end

  def with_fake_transport
    allow(Drivers).to receive(:for).and_call_original
    allow(Drivers).to receive(:for).with(hub).and_return(fake_transport)
  end

  describe "escolher o conjunto" do
    it "grava conjunto e transporte no endereço do aparelho, sem recriar os 4 pontos" do
      before_ids = points.transform_values(&:id)
      choose!
      expect(ac.reload.address).to include("ir_codes" => "1382", "ir_transport" => remote.id.to_s, "via" => "hub1")
      expect(ac.points.reload.index_by { |p| p.address["ir_ac"] }.transform_values(&:id)).to eq(before_ids)
      expect(points["temp"].reload).to have_attributes(key: points["temp"].key, capability: "setpoint", min: 16, max: 30)
      expect(described_class.summary(ac.reload)).to include("local" => true, "set_label" => "Midea · MSY-12HRDN1 (1382)", "transport_point_id" => remote.id)
    end

    it "recusa conjunto fora da biblioteca, transporte de outro local e aparelho que não é ar IR" do
      points
      expect { described_class.assign!(ac, set_id: "9999", transport_id: remote.id) }.to raise_error(IrClimate::Error, /Conjunto/)
      other = create(:point, device: create(:device, site: create(:site), driver: "tuya_local"), capability: "remote")
      expect { described_class.assign!(ac, set_id: "1382", transport_id: other.id) }.to raise_error(IrClimate::Error, /hub IR/)
      expect { described_class.assign!(hub, set_id: "1382", transport_id: remote.id) }.to raise_error(IrClimate::Error)
      expect(ac.reload.address).not_to include("ir_codes")
    end

    it "tirar o conjunto volta ao caminho sem conjunto" do
      choose!
      described_class.clear!(ac)
      expect(ac.reload.address).to eq("via" => "hub1")
      expect(Drivers.for(ac)).to be_a(Drivers::TuyaCloud)
    end

    it "varredura e Sincronizar da Tuya não apagam as chaves nem duplicam o aparelho" do
      choose!
      entry = { "id" => "ac1", "kind" => "tuya_cloud", "match_drivers" => Tuya::Cloud::DRIVERS, "name" => "Ar", "address" => { "via" => "hub2" },
                "points" => Tuya::IrAc.points("infrared_ac", "ac1", "hub2") }
      expect { Integrations.reconcile(integration, [ entry ]) }.not_to change(Device, :count)
      Integrations::TuyaPlugin.fill_codes(ac.reload, entry)
      expect(ac.reload.address).to include("ir_codes" => "1382", "ir_transport" => remote.id.to_s)
      expect(ac.points.count).to eq(4)
    end
  end

  describe "comando com transporte falso" do
    before do
      choose!
      with_fake_transport
    end

    it "ligar manda o código de modo → ventilação → temperatura com o estado inteiro e grava o que foi" do
      points["mode"].update_columns(value: "frio")
      points["temp"].update_columns(value: 23)
      expect(command(points["power"], "on")).to have_attributes(status: "confirmed", error: nil)
      expect(fake_transport.sent).to eq([ tuya(set.commands.dig("cool", "auto", "23")) ])
      expect(values).to eq("power" => true, "mode" => "frio", "temp" => 23, "wind" => "auto")
    end

    it "desligar manda o off" do
      points["power"].update_columns(value: true)
      expect(command(points["power"], "off")).to have_attributes(status: "confirmed", error: nil)
      expect(fake_transport.sent).to eq([ tuya(set.off) ])
      expect(points["power"].reload.value).to be(false)
    end

    it "temperatura com o ar ligado manda o código novo; desligado só grava" do
      points["power"].update_columns(value: true)
      command(points["temp"], "set", 25)
      expect(fake_transport.sent).to eq([ tuya(set.commands.dig("cool", "auto", "25")) ])
      expect(points["temp"].reload.value).to eq(25)

      points["power"].update_columns(value: false)
      expect(command(points["temp"], "set", 19)).to have_attributes(status: "confirmed", error: nil)
      expect(command(points["mode"], "select", "quente")).to have_attributes(status: "confirmed", error: nil)
      expect(fake_transport.sent.size).to eq(1)
      expect(values).to include("power" => false, "temp" => 19, "mode" => "quente")

      command(points["power"], "on")
      expect(fake_transport.sent.last).to eq(tuya(set.commands.dig("heat", "auto", "19")))
    end

    it "combinação que o conjunto não tem: temperatura mais próxima, modo e ventilação disponíveis, gravando o que foi" do
      described_class.assign!(ac, set_id: "1388", transport_id: remote.id) # 42MAQA09S5: sem ventilar, só ventilação auto, 17–30 °C
      other = IrCodes.climate("1388")
      points["power"].update_columns(value: true)
      points["mode"].update_columns(value: "ventilar")
      points["wind"].update_columns(value: "alta")
      expect(command(points["temp"], "set", 16)).to have_attributes(status: "confirmed", error: nil)
      expect(fake_transport.sent).to eq([ tuya(other.commands.dig("cool", "auto", "17")) ])
      expect(values).to eq("power" => true, "mode" => "frio", "wind" => "auto", "temp" => 17)
    end

    it "nada no conjunto serve = comando failed com a mensagem, nada mandado nem gravado" do
      empty = IrCodes::Climate.new(IrCodes.entry("1382"), "commands" => { "off" => set.off, "cool" => {} })
      allow(IrCodes).to receive(:climate).and_call_original
      allow(IrCodes).to receive(:climate).with("1382").and_return(empty)
      points["power"].update_columns(value: true)
      expect(command(points["temp"], "set", 24)).to have_attributes(status: "failed", error: /não tem código para o modo frio/)
      expect(fake_transport.sent).to eq([])
      expect(points["temp"].reload.value).to be_nil
    end

    it "hub caído: o envio falha, não grava e o ar fica indisponível; o hub voltando, volta com o último valor" do
      points["power"].update_columns(value: true)
      points["temp"].update_columns(value: 23, quality: "good")
      fake_transport.down = true
      record = command(points["temp"], "set", 26)
      expect(record.status).to be_in(%w[failed pending])
      expect(points["temp"].reload).to have_attributes(value: 23, quality: "unavailable")
      expect(remote.reload.quality).to eq("unavailable")
      expect(ac.reload.status).to eq("offline")

      remote.report!(remote.value) # o hub respondeu (leitura local)
      expect(points.values.map { |p| p.reload.quality }.uniq).to eq([ "good" ])
      expect(points["temp"].value).to eq(23)
    end

    it "hub fora da rede pela leitura: os pontos do ar acompanham" do
      Drivers::TuyaLocal.unavailable!(hub)
      expect(points.values.map { |p| p.reload.quality }.uniq).to eq([ "unavailable" ])
      Drivers::TuyaLocal.report(hub.reload, { "1" => true })
      expect(points.values.map { |p| p.reload.quality }.uniq).to eq([ "good" ])
    end
  end

  describe "sem nuvem" do
    it "comando num ar com conjunto e hub com IP não faz requisição HTTP, mesmo com a credencial da OpenAPI" do
      choose!
      with_fake_transport
      points["power"].update_columns(value: false)
      expect(command(points["power"], "on")).to have_attributes(status: "confirmed", error: nil)
      expect(WebMock).not_to have_requested(:any, /.*/)
    end

    it "IrAc.refresh pula o ar com conjunto: não lê pela nuvem nem marca indisponível; a nuvem dizendo offline não derruba" do
      choose!
      points.each_value { |p| p.update_columns(value: 1, quality: "good") }
      Tuya::IrAc.refresh(integration, [ ac.reload ])
      Drivers::TuyaLocal.unavailable!(ac.reload)
      expect(points.values.map { |p| p.reload.quality }.uniq).to eq([ "good" ])
      expect(WebMock).not_to have_requested(:any, /.*/)
    end

    it "a Saúde não acusa ir_ac_credential no ar com conjunto" do
      creds = JSON.parse(integration.credentials).except("access_id", "access_secret")
      integration.update!(credentials: creds.to_json)
      points
      expect(Diagnostics.run(site).map { |f| [ f.rule.key, f.device ] }).to include([ "ir_ac_credential", ac ])
      described_class.assign!(ac, set_id: "1382", transport_id: remote.id)
      expect(Diagnostics.run(site).map { |f| [ f.rule.key, f.device ] }).not_to include([ "ir_ac_credential", ac ])
    end
  end

  describe "transporte Tuya local de verdade (FakeTuyaDevice)" do
    let(:fake) { FakeTuyaDevice.new(version: "3.3", state: { "201" => "", "1" => false }) }

    after { fake.stop }

    it "manda send_ir pelo dp 201 com head vazio e key1 = prefixo + código no formato do Tuya" do
      hub.update!(address: hub.address.merge("port" => fake.port))
      choose!
      points["power"].update_columns(value: true)
      points["temp"].update_columns(value: 24)
      points["mode"].update_columns(value: "frio")
      expect(command(points["wind"], "select", "alta")).to have_attributes(status: "confirmed", error: nil)
      sleep 0.05 until fake.state["201"].to_s.include?("send_ir")
      expect(JSON.parse(fake.state["201"])).to eq("control" => "send_ir", "head" => "", "key1" => "1#{tuya(set.commands.dig('cool', 'high', '24'))}",
                                                  "type" => 0, "delay" => 300)
      expect(values).to include("wind" => "alta", "temp" => 24)
    end
  end
end
