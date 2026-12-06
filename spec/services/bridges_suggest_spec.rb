require "rails_helper"

# issues#118: o que a tela da ponte sugere expor, o nome falado sugerido e o plano da cópia da skill.
RSpec.describe Bridges::Suggest do
  let(:tenant) { create(:tenant) }
  let(:site) { within(tenant) { create(:site) } }
  let(:sala) { within(tenant) { create(:device, site: site, name: "Sala", driver: "virtual") } }

  def point(name, device: sala, **attrs) = within(tenant) { create(:point, device: device, site: site, name: name, capability: "onoff", **attrs) }
  def virtual(id, name) = within(tenant) { create(:device, site: site, name: name, driver: "virtual", external_id: id) }
  def candidates(bridge = Bridges::MatterBridge) = within(tenant) { Bridges.candidates(bridge, site) }
  def exposed(bridge = "matter") = within(tenant) { BridgeExposure.where(site: site, bridge: bridge).index_by(&:point_id) }

  describe ".points" do
    it "sugere o ponto de aparelho real e deixa de fora interno, crítico, já na skill e desativado, em toda ponte" do
      luz = point("Luz da sala")
      helper = point("Modo noite", device: virtual(HelperTypes::DEVICE_ID, "Helpers"))
      script = point("Rotina", device: virtual(Scripts::DEVICE_ID, "Scripts"))
      auto = point("Luz ao anoitecer", device: virtual(AutomationPoints::DEVICE_ID, "Automações"))
      gate = within(tenant) { create(:point, device: sala, site: site, name: "Portão", capability: "gate", risk: "critical") }
      skill = point("Abajur", alexa_exposed: true)
      point("Desligado", disabled: true)

      Bridges.plugins.each do |bridge|
        ids = described_class.points(candidates(bridge))
        expect(ids).to include(luz.id)
        expect(ids).not_to include(helper.id, script.id, auto.id, gate.id, skill.id)
      end
    end
  end

  describe ".names" do
    it "usa o nome salvo, depois o nome falado da Alexa, depois o título, sem repetir" do
      salvo = point("Luz da sala")
      falado = point("Abajur", alexa_name: "Luz de leitura")
      titulo = point("Ventilador")
      within(tenant) { BridgeExposure.create!(site: site, point: salvo, bridge: "matter", name: "Luz principal") }

      names = described_class.names(candidates, exposed)
      expect(names).not_to have_key(salvo.id)
      expect(names[falado.id]).to eq("Luz de leitura")
      expect(names[titulo.id]).to eq("Ventilador")
    end

    it "dois interruptores genéricos do mesmo aparelho viram título + contexto" do
      um = point("Interruptor 1")
      tres = point("Interruptor 3")
      names = described_class.names(candidates, exposed)
      expect([ names[um.id], names[tres.id] ]).to eq([ "Sala Interruptor 1", "Sala Interruptor 3" ])
    end

    it "não repete nome salvo na ponte, sem diferença de acento e caixa" do
      salvo = point("Luz")
      outro = point("Luminária", alexa_name: "SALAO")
      within(tenant) { BridgeExposure.create!(site: site, point: salvo, bridge: "matter", name: "Salão") }
      expect(described_class.names(candidates, exposed)[outro.id]).not_to match(/\Asal[aã]o\z/i)
    end

    it "corta em 60 antes de comparar, para dois nomes longos de mesmo começo não ficarem iguais" do
      prefixo = "L" * 60
      a = point("#{prefixo} da sala")
      b = point("#{prefixo} do quarto")
      names = described_class.names(candidates, exposed).values_at(a.id, b.id)
      expect(names.map(&:size)).to all(be <= 60)
      expect(names.map { |n| BridgeExposure.name_key(n) }.uniq.size).to eq(2)
    end
  end

  describe ".alexa" do
    it "copia o da skill com o nome falado; crítico e nome repetido ficam de fora" do
      falado = point("Abajur", alexa_exposed: true, alexa_name: "Luz de leitura")
      sem_nome = point("Ventilador", alexa_exposed: true)
      gate = within(tenant) { create(:point, device: sala, site: site, name: "Portão", capability: "gate", risk: "critical", alexa_exposed: true, alexa_risk_confirmed: "1") }
      repetido = point("Luz", alexa_exposed: true, alexa_name: "Luz da sala")
      fora = point("Luz da sala 2")
      point("Fora da skill")
      within(tenant) { BridgeExposure.create!(site: site, point: fora, bridge: "matter", name: "Luz da Sala") }

      plan = described_class.alexa(candidates, exposed)
      expect(plan[:copy]).to contain_exactly([ falado, "Luz de leitura" ], [ sem_nome, "Ventilador" ])
      expect(plan[:critical]).to eq([ gate ])
      expect(plan[:duplicate]).to eq([ [ repetido, "Luz da sala" ] ])
    end
  end
end
