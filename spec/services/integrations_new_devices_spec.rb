require "rails_helper"

# issues#122: aviso de aparelho novo com "Adicionar em <cômodo>" e "Ignorar".
RSpec.describe Integrations::NewDevices do
  let(:tenant) { create(:tenant) }
  let(:site) { create(:site) }
  let(:admin) { create(:user, tenant: tenant) }
  let(:integration) { site.integrations.create!(driver: "tuya", name: "Smart Life", status: "ok", credentials: { "x" => 1 }.to_json) }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  before { admin }

  def entry(id, **extra)
    { "id" => id, "kind" => "tuya_local", "name" => "Aparelho #{id}", "manufacturer" => "Tuya", "secret" => "key-#{id}",
      "address" => { "version" => "3.3" }, "points" => [ { "name" => "Liga/desliga", "capability" => "onoff", "address" => { "dps" => "1" } } ] }.merge(extra)
  end

  def sync_with(*entries)
    allow(Integrations::TuyaPlugin).to receive(:inventory).and_return(entries)
    Integrations.sync!(integration)
  end

  describe ".suggest" do
    it "cômodo da nuvem, palavra do nome, último adotado e sem área, nessa ordem" do
      sala = create(:area, site: site, name: "Sala")
      escritorio = create(:area, site: site, name: "Escritório")
      externa = create(:area, site: site, name: "Área externa")
      areas = site.areas.to_a

      expect(described_class.suggest(site, entry("a", "room" => "sala"), areas, escritorio.id)).to eq(sala.id)
      expect(described_class.suggest(site, entry("a", "room" => "Cozinha"), areas)).to eq("new:Cozinha")
      expect(described_class.suggest(site, entry("a", "name" => "Luz do escritorio"), areas, sala.id)).to eq(escritorio.id)
      expect(described_class.suggest(site, entry("a", "name" => "Refletor area externa"), areas)).to eq(externa.id)
      expect(described_class.suggest(site, entry("a", "name" => "Salamandra"), areas, escritorio.id)).to eq(escritorio.id)
      expect(described_class.suggest(site, entry("a", "name" => "Pisca"), areas)).to eq("")
    end

    it "o último adotado vem do aparelho mais recente da integração com área" do
      quarto = create(:area, site: site, name: "Quarto")
      create(:device, site: site, integration: integration, area: create(:area, site: site, name: "Velha"), discovered_at: 2.days.ago)
      create(:device, site: site, integration: integration, area: quarto, discovered_at: 1.hour.ago)
      create(:device, site: site, integration: integration, area: nil, discovered_at: 1.minute.ago)
      expect(described_class.last_area_id(integration)).to eq(quarto.id)
    end
  end

  describe "Integrations.critical?" do
    it "portão, sirene, fechadura, irrigação, bomba e piscina pelo nome, categoria, risco ou capacidade; ar-condicionado não" do
      expect(Integrations.critical?(entry("a", "name" => "Portão da garagem"))).to be true
      expect(Integrations.critical?(entry("a", "category" => "Sirene"))).to be true
      expect(Integrations.critical?(entry("a", "category" => "Fechadura"))).to be true
      expect(Integrations.critical?(entry("a", "name" => "Válvula da rega"))).to be true
      expect(Integrations.critical?(entry("a", "name" => "Bomba da piscina"))).to be true
      expect(Integrations.critical?(entry("a", "model" => "Smart Lock X1"))).to be true
      expect(Integrations.critical?(entry("a", "points" => [ { "name" => "Abrir", "capability" => "gate" } ]))).to be true
      expect(Integrations.critical?(entry("a", "points" => [ { "name" => "Relé", "capability" => "onoff", "risk" => "critical" } ]))).to be true
      expect(Integrations.critical?(entry("a", "name" => "Ar-condicionado do quarto"))).to be false
      expect(Integrations.critical?(entry("a", "name" => "Sensor de porta", "category" => "Sensor de porta"))).to be false
      expect(Integrations.critical?(entry("a", "name" => "Bloco de tomadas"))).to be false
      expect(Integrations.critical?(entry("a", "name" => "Luz da garagem"))).to be false
    end
  end

  describe "aviso na varredura" do
    before { sync_with(entry("a1")) } # primeira varredura não avisa

    it "até 3 novos: um aviso por aparelho com Adicionar em <cômodo> e Ignorar" do
      sala = create(:area, site: site, name: "Sala")
      sync_with(entry("a1"), entry("b2", "name" => "Pisca", "room" => "Sala"), entry("c3", "name" => "Luz", "room" => "Cozinha"), entry("d4", "name" => "Nada"))

      list = Notification.order(:created_at).to_a
      expect(list.size).to eq(3)
      expect(list.map(&:title).uniq).to eq([ "Novo dispositivo encontrado" ])
      pisca = list.find { |n| n.body.include?("Pisca") }
      expect(pisca.body).to eq("Smart Life: Pisca. Toque para revisar.")
      expect(pisca.data).to include("integration_id" => integration.id, "site_id" => site.id, "url" => "/integracoes/#{integration.id}/encontrados")
      expect(pisca.dedup_key).to eq("integracao:#{integration.id}:b2")
      expect(pisca.actions.map { |a| a["title"] }).to eq([ "Adicionar em Sala", "Ignorar" ])
      expect(pisca.actions.first["adopt"]).to eq("integration_id" => integration.id, "entry_ids" => [ "b2" ], "picks" => { "b2" => sala.id })
      expect(list.find { |n| n.body.include?("Luz") }.actions.first).to include("title" => "Adicionar em Cozinha")
      expect(list.find { |n| n.body.include?("Nada") }.actions.first["title"]).to eq("Adicionar sem cômodo")
    end

    it "crítico só tem Ignorar" do
      sync_with(entry("a1"), entry("p1", "name" => "Portão"))
      expect(Notification.sole.actions.map { |a| a["id"] }).to eq([ "ignorar" ])
    end

    it "mais de 3: um aviso só com Adicionar todos (sem os críticos) e Ignorar todos" do
      sync_with(entry("a1"), entry("b2"), entry("c3"), entry("d4"), entry("p1", "name" => "Sirene"))
      n = Notification.sole
      expect(n.title).to eq("4 novos dispositivos encontrados")
      expect(n.body).to include("e mais 1")
      expect(n.actions.map { |a| a["title"] }).to eq([ "Adicionar todos", "Ignorar todos" ])
      expect(n.actions.first.dig("adopt", "picks").keys).to contain_exactly("b2", "c3", "d4")
      expect(n.actions.last.dig("ignore", "entry_ids")).to contain_exactly("b2", "c3", "d4", "p1")
      expect(n.dedup_key).to start_with("integracao:#{integration.id}:")
    end

    it "só críticos no agrupado: sem Adicionar todos" do
      sync_with(entry("a1"), *%w[p1 p2 p3 p4].map { |id| entry(id, "name" => "Portão #{id}") })
      expect(Notification.sole.actions.map { |a| a["id"] }).to eq([ "ignorar" ])
    end
  end

  describe "ignorados" do
    it "gravação atômica: a varredura com cópia velha não apaga; saem dos pendentes e não avisam de novo" do
      integration.update!(inventory: [ entry("a1"), entry("b2") ].to_json)
      stale = Integration.find(integration.id)
      integration.ignore!(%w[b2 b2])
      stale.ok!
      stale.error!(Integrations.auth(Integrations::Error.new("senha")))
      expect(integration.reload.ignored_ids).to eq([ "b2" ])
      expect(integration.auth_error?).to be true
      integration.ok!
      expect(integration.reload.settings).to eq("ignored" => [ "b2" ])
      expect(Integrations.pending(integration).map { |e| e["id"] }).to eq([ "a1" ])

      allow(Integrations::TuyaPlugin).to receive(:inventory).and_return([ entry("a1") ])
      Integrations.sync!(integration) # b2 sumiu da conta
      sync_with(entry("a1"), entry("b2")) # e voltou: ignorado não avisa
      expect(Notification.count).to eq(0)

      expect(Integrations.adopt!(integration, "b2" => "")).to eq(1)
      expect(integration.reload.ignored_ids).to eq([])
      integration.ignore!([])
      integration.unignore!(%w[zz])
      expect(integration.reload.settings["ignored"]).to eq([])

      stale = Integration.find(integration.id) # cópia velha, sem o ignorado
      integration.ignore!(%w[c3])
      stale.unignore!(%w[c3])
      expect(integration.reload.ignored_ids).to eq([])
    end
  end
end
