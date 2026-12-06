require "rails_helper"

# Canal sem nome (issues#121): nome de fábrica, a regra da Saúde dos aparelhos,
# a sugestão (um serviço só), a gravação e o nome que chega à Alexa e à ponte.
RSpec.describe Points::ChannelName do
  let(:tenant) { create(:tenant) }
  let(:site) { create(:site) }
  let(:sala) { create(:area, site: site, name: "Sala") }
  let(:device) { create(:device, site: site, area: sala, name: "Interruptor da sala", driver: "tuya_local") }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  def channel(n, **attrs) = create(:point, device: device, site: site, name: "Interruptor #{n}", capability: "onoff", address: { "dps" => n.to_s }, **attrs)
  def finding_for(point) = Diagnostics.run(site).find { |f| f.ref == "channel_no_name:#{point.id}" }

  describe "nome de fábrica (Point#default_channel_name?)" do
    it "pega os nomes que as integrações geram e o rótulo da capacidade em pt/en/es; nome dado não" do
      %w[Interruptor\ 3 USB\ 1 Luz\ 2 Switch\ 4 Light\ 1 Ponto\ 7 Liga/desliga On/off Encendido/apagado Luz\ 1\ (brilho)].each do |n|
        expect(Point.default_channel_name?(n, "onoff")).to be(true), n
      end
      expect(Point.default_channel_name?("Intensidade", "dimmer")).to be(true)
      expect(Point.default_channel_name?("Brightness", "dimmer")).to be(true)
      %w[Sala\ 3 Abajur Lustre\ da\ sala Luz Interruptor].each do |n|
        expect(Point.default_channel_name?(n, "onoff")).to be(false), n
      end
      expect(Point.new(name: "Sala 3", capability: "onoff")).to be_generic_name # generic_name? segue como era
    end
  end

  describe "regra Canal sem nome" do
    it "aplica a canal de fábrica em aparelho de 3 canais, com o reparo Dar nome" do
      ch = (1..3).map { |n| channel(n) }
      f = finding_for(ch[2])
      expect(f).to be_present
      expect(f.severity).to eq("info")
      expect(f.fixes).to eq(%w[name_point])
      expect(f.detail).to eq("Canal 3 de Interruptor da sala")
      expect(Diagnostics.rule("channel_no_name").label).to eq("Canal sem nome")
    end

    it "não aplica a helper, aparelho de um canal só, medição, nome dado nem \"Sala 3\"" do
      solo = create(:device, site: site, name: "Tomada")
      one = create(:point, device: solo, site: site, name: "Liga/desliga", capability: "onoff")
      create(:point, device: solo, site: site, name: "Potência", capability: "measure")
      named = channel(1, name: "Abajur")
      sala3 = channel(2, name: "Sala 3")
      plain = channel(3)
      measure = create(:point, device: device, site: site, name: "Ponto 9", capability: "measure")
      helpers = create(:device, site: site, name: "Helpers", external_id: "helpers", driver: "virtual")
      h1 = create(:point, device: helpers, site: site, name: "Interruptor 1", capability: "onoff", helper: "toggle")
      create(:point, device: helpers, site: site, name: "Interruptor 2", capability: "onoff", helper: "toggle")

      expect(finding_for(plain)).to be_present
      [ one, named, sala3, measure, h1 ].each { |p| expect(finding_for(p)).to be_nil, p.name }
    end

    it "uma lâmpada com liga/desliga e intensidade não é multicanal" do
      lamp = create(:device, site: site, name: "Lâmpada")
      on = create(:point, device: lamp, site: site, name: "Liga/desliga", capability: "onoff")
      dim = create(:point, device: lamp, site: site, name: "Intensidade", capability: "dimmer")
      expect([ finding_for(on), finding_for(dim) ]).to all(be_nil)
    end

    it "silencia como as outras" do
      ch = (1..2).map { |n| channel(n) }
      Diagnostics.snooze!(site, "channel_no_name:#{ch[0].id}", 7)
      expect(finding_for(ch[0])).to be_snoozed
    end
  end

  describe ".suggest" do
    let!(:ch) { (1..3).map { |n| channel(n) } }

    it "1) o de-para do HA, 2) área + nº do canal, 3) vazio" do
      ExternalRef.link!(site, "home_assistant", "switch.x_3", kind: "entity", target: ch[2], name: "Interruptor 3") # de fábrica: não serve
      ExternalRef.link!(site, "home_assistant", "switch.lustre", kind: "entity", target: ch[2], name: "Lustre da sala")
      expect(described_class.suggest(ch[2])).to eq("Lustre da sala")
      expect(described_class.suggest(ch[1])).to eq("Sala 2")

      cozinha = create(:area, site: site, name: "Cozinha")
      ch[0].update!(area: cozinha)
      expect(described_class.suggest(ch[0])).to eq("Cozinha 1") # área do ponto vence a do aparelho

      device.update!(area: nil)
      expect(described_class.suggest(ch[1])).to eq("")
    end

    it "na adoção: cômodo da conta + nº, sem cômodo = vazio" do
      entry = { "id" => "x", "room" => "Varanda", "points" => [ { "name" => "Interruptor 1", "capability" => "onoff", "address" => { "dps" => "1" } },
                                                                 { "name" => "Interruptor 2", "capability" => "onoff", "address" => { "dps" => "2" } } ] }
      expect(described_class.suggest_for_entry(site, entry, entry["points"][1])).to eq("Varanda 2")
      expect(described_class.suggest_for_entry(site, entry.merge("room" => "sala"), entry["points"][0])).to eq("Sala 1")
      expect(described_class.suggest_for_entry(site, entry.except("room"), entry["points"][0])).to eq("")
    end
  end

  describe ".rename!" do
    let(:user) { create(:user, tenant: tenant) }

    it "grava o nome com AuditEvent da pessoa e não muda a key" do
      p = channel(3)
      key = p.key
      described_class.rename!(p, "  Lustre   da sala ", user: user)
      expect(p.reload.name).to eq("Lustre da sala")
      expect(p.key).to eq(key)
      audit = AuditEvent.where(auditable_type: "Point", auditable_id: p.id, action: "update").last
      expect(audit.user_id).to eq(user.id)
      expect(audit.details["name"]).to eq([ "Interruptor 3", "Lustre da sala" ])
    end

    it "não aceita vazio, mais de 60 caracteres nem nome de fábrica" do
      p = channel(3)
      expect { described_class.rename!(p, " ") }.to raise_error(described_class::Invalid, "Escreva o que este botão acende.")
      expect { described_class.rename!(p, "a" * 61) }.to raise_error(described_class::Invalid, "Use até 60 caracteres.")
      expect { described_class.rename!(p, "Interruptor 4") }.to raise_error(described_class::Invalid, /nome de fábrica/)
      expect(p.reload.name).to eq("Interruptor 3")
    end

    it "nome falado igual ao antigo passa a seguir o novo; o diferente fica" do
      a = channel(1, alexa_exposed: true, alexa_name: "Interruptor 1")
      b = channel(2, alexa_exposed: true, alexa_name: "luz do quadro")
      ea = BridgeExposure.create!(site: site, point: a, bridge: "matter", name: "interruptor 1")
      eb = BridgeExposure.create!(site: site, point: b, bridge: "matter", name: "Quadro")
      described_class.rename!(a, "Lustre")
      described_class.rename!(b, "Arandela")
      expect(a.reload.alexa_name).to be_nil
      expect(b.reload.alexa_name).to eq("luz do quadro")
      expect(ea.reload.name).to be_nil
      expect(eb.reload.name).to eq("Quadro")
    end

    it "o nome novo chega à discovery da Alexa e à ponte Matter, com o mesmo endpointId" do
      a = channel(1, alexa_exposed: true, alexa_name: "Interruptor 1")
      b = channel(2, alexa_exposed: true, alexa_name: "luz do quadro")
      BridgeExposure.create!(site: site, point: a, bridge: "matter")
      described_class.rename!(a, "Lustre")
      described_class.rename!(b, "Arandela")

      eps = Alexa::SmartHome.discover({ "messageId" => "1" }, site).dig("event", "payload", "endpoints").index_by { |e| e["endpointId"] }
      expect(eps[a.id]["friendlyName"]).to eq("Lustre")
      expect(eps[b.id]["friendlyName"]).to eq("luz do quadro")
      expect(Bridges.devices(Bridges::MatterBridge, Site.where(id: site.id)).map { |d| d["name"] }).to eq([ "Lustre" ])
    end
  end

  describe ".technical" do
    it "o nome do inventário pela mesma identidade, senão o dp; nada para canal ainda de fábrica" do
      integration = Integration.create!(site: site, driver: "tuya", name: "Tuya", inventory: [
        { "id" => "dev1", "points" => [ { "name" => "Interruptor 3", "capability" => "onoff", "address" => { "dps" => "3" } } ] }
      ].to_json)
      device.update!(integration: integration, external_id: "dev1")
      p = channel(3)
      expect(described_class.technical(p)).to be_nil
      p.update!(name: "Lustre")
      expect(described_class.technical(p)).to eq("Interruptor 3 · dp 3")
      device.update!(external_id: "outro")
      expect(described_class.technical(p.reload)).to eq("dp 3")
      expect(described_class.technical(create(:point, device: device, site: site, name: "Potência", capability: "measure", address: { "dps" => "19" }))).to be_nil
    end
  end
end
