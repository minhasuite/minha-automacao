require "rails_helper"

# Kits oficiais da parte 3 (issues#151): Loja pequena, Apartamento e Galpão ou
# oficina. Os manifestos em spec/fixtures/files são cópias idênticas dos do
# minha-automacao-marketplace (packages/<key>/minha-automacao.json). Cada kit
# instala num local de exemplo sem criar nenhum Command; papel opcional vazio
# tira do plano o que depende dele.
RSpec.describe "Pacotes: kits oficiais da parte 3" do
  let(:tenant) { create(:tenant) }
  let(:site) { create(:site) }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  def fixture(name) = JSON.parse(file_fixture("kit_#{name}.json").read)
  def url(key) = "https://github.com/minhasuite/minha-automacao-marketplace/tree/main/packages/#{key}"

  def point(name, capability, device: name, area: nil, **attrs)
    create(:point, site: site, device: create(:device, site: site, name: device, area: area), name: name, capability: capability, **attrs)
  end

  def plan(manifest, given)
    k = Packages.kit(site, manifest, nil, given)
    Packages.preview(site, manifest, nil, k).to_h { |i| [ "#{i['type']}:#{i['key']}", i["action"] ] }
  end

  def automations(package) = site.automations.where(id: package.installed.select { |r| r["type"] == "automation" }.pluck("id"))

  it "os três manifestos seguem o padrão do catálogo oficial" do
    %w[loja_pequena apartamento galpao_oficina].each do |name|
      m = fixture(name)
      expect(m).to include("format" => 1, "author" => "MinhaSuite")
      expect(Packages::Kit.errors(m)).to eq([])
      roles = m["fields"]
      expect(roles.count { |f| f["required"] == true }).to be >= 1
      expect(roles.count { |f| f["required"] != true }).to be >= 1
      roles.each { |f| expect(f.keys).to include("key", "label", "hint", "kind", "filter", "suggest") }
      types = m["items"].pluck("type").uniq
      expect(types - %w[automation scene alert_rule dashboard blueprint helper]).to eq([])
      expect(types).to include("dashboard")
    end
  end

  describe "Loja pequena" do
    let(:kit) { fixture("loja_pequena") }
    let(:shop) { create(:area, site: site, name: "Loja") }
    let!(:door) { point("Porta de enrolar", "contact", device: "Sensor da porta", area: shop, value: false) }
    let!(:showcase) { point("Luzes da vitrine", "onoff", device: "Interruptor da vitrine", area: shop, value: false) }
    let!(:motion) { point("Presença", "motion", device: "Sensor de movimento", area: shop, value: false) }
    let!(:cam1) { point("Ao vivo", "stream", device: "Câmera do caixa", key: "cam_caixa") }
    let!(:cam2) { point("Ao vivo", "stream", device: "Câmera da porta", key: "cam_porta") }

    it "prévia sem erro, instala tudo sem acionar nada; automação de ponto crítico só no rascunho" do
      k = Packages.kit(site, kit)
      expect(Packages.errors(kit, site, k)).to eq([])
      expect(k.values.except("cameras")).to eq("porta" => door.id, "vitrine" => showcase.id, "movimento" => motion.id)
      expect(k.values["cameras"]).to contain_exactly(cam1.id, cam2.id)
      expect(plan(kit, nil).values.uniq).to eq(%w[add])

      package = nil
      expect { package = Packages.install!(site, kit, url("loja-pequena")) }.not_to change(Command, :count)
      expect(package.installed.pluck("type").tally).to eq("automation" => 3, "alert_rule" => 1, "dashboard" => 1)
      autos = automations(package)
      expect(autos.map(&:enabled).uniq).to eq([ false ])
      expect(autos.map(&:published?).uniq).to eq([ true ])
      after_hours = autos.find_by!(name: "Porta aberta fora do horário")
      expect(after_hours.definition["triggers"].first).to include("point" => door.id, "to" => true)
      expect(after_hours.definition["conditions"].first).to include("type" => "time", "after" => "20:00", "before" => "07:00")
      expect(site.alert_rules.find_by!(name: "Porta da loja aberta há 30 minutos")).to have_attributes(point_id: door.id, value: true, for_s: 1800)
      board = site.dashboards.find(package.ref("dashboard", "painel")["id"])
      expect(board.definition["views"].first["sections"].flat_map { |s| s["widgets"] }.filter_map { |w| w["bind"] }.size).to eq(5)
      expect(showcase.reload.value).to be false

      Packages.uninstall!(package)
      showcase.update!(risk: "critical")
      package = nil
      expect { package = Packages.install!(site, kit, url("loja-pequena")) }.not_to change(Command, :count)
      vitrine = site.automations.find(package.ref("automation", "horario-vitrine")["id"])
      expect(vitrine).to have_attributes(published?: false, enabled: false)
      expect(vitrine.draft.to_json).to include(showcase.id)
    end

    it "sem sensor de movimento e sem câmeras: o aviso de movimento fica de fora e a instalação passa" do
      given = { "porta" => door.id, "vitrine" => showcase.id, "movimento" => "", "cameras" => [] }
      expect(plan(kit, given)).to include("automation:movimento-fora-do-horario" => "skip", "automation:horario-vitrine" => "add", "dashboard:painel" => "add")
      package = nil
      expect { package = Packages.install!(site, kit, url("loja-pequena"), fields: given) }.not_to change(Command, :count)
      expect(package.ref("automation", "movimento-fora-do-horario")).to be_nil
      board = site.dashboards.find(package.ref("dashboard", "painel")["id"])
      expect(board.definition["views"].first["sections"].pluck("id")).to eq(%w[agora]) # sem câmeras, a seção sai
    end
  end

  describe "Apartamento" do
    let(:kit) { fixture("apartamento") }
    let!(:door) { point("Porta de entrada", "contact", device: "Sensor da porta", value: false) }
    let!(:living) { point("Luz da sala", "onoff", device: "Interruptor da sala", value: true) }
    let!(:bedroom) { point("Luz do quarto", "onoff", device: "Interruptor do quarto", value: true) }
    let!(:lamp) { point("Abajur", "onoff", device: "Tomada do abajur", value: true) }
    let!(:ac) { point("Ar-condicionado", "onoff", device: "Split do quarto", key: "ar_quarto", value: true) }

    it "prévia sem erro, instala tudo sem acionar nada; a cena só é gravada" do
      k = Packages.kit(site, kit)
      expect(Packages.errors(kit, site, k)).to eq([])
      expect(k.values["porta"]).to eq(door.id)
      expect(k.values["luzes"]).to contain_exactly(living.id, bedroom.id, lamp.id)
      expect(k.values["ar"]).to eq(ac.id)

      package = nil
      expect { package = Packages.install!(site, kit, url("apartamento")) }.not_to change(Command, :count)
      expect(package.installed.pluck("type").tally).to eq("alert_rule" => 1, "scene" => 1, "dashboard" => 1)
      scene = site.scenes.find_by!(name: "Saindo de casa")
      expect(scene.items.pluck("point_id")).to contain_exactly(living.id, bedroom.id, lamp.id, ac.id)
      expect(scene.items.pluck("command").uniq).to eq(%w[off])
      expect(Event.where(kind: "scene").count).to eq(0)
      expect([ living, bedroom, lamp, ac ].map { |p| p.reload.value }.uniq).to eq([ true ]) # nada desligou
      expect(site.alert_rules.find_by!(name: "Porta de entrada aberta há 10 minutos")).to have_attributes(point_id: door.id, for_s: 600)
    end

    it "sem luzes e sem ar: a cena fica de fora e a instalação passa" do
      given = { "porta" => door.id, "luzes" => [], "ar" => "" }
      expect(plan(kit, given)).to include("scene:saindo-de-casa" => "skip", "alert_rule:alerta-porta" => "add", "dashboard:painel" => "add")
      package = nil
      expect { package = Packages.install!(site, kit, url("apartamento"), fields: given) }.not_to change(Command, :count)
      expect(site.scenes.count).to eq(0)
      expect(package.ref("scene", "saindo-de-casa")).to be_nil

      # Só o ar: a cena entra com um passo só.
      Packages.install!(site, kit, url("apartamento"), fields: given.merge("ar" => ac.id))
      expect(site.scenes.find_by!(name: "Saindo de casa").items.pluck("point_id")).to eq([ ac.id ])
    end
  end

  describe "Galpão ou oficina" do
    let(:kit) { fixture("galpao_oficina") }
    let!(:door) { point("Portão do galpão", "contact", device: "Sensor do portão", value: false) }
    let!(:motor) { point("Compressor", "onoff", device: "Motor do compressor", value: false) }
    let!(:temp) { point("Temperatura", "measure", device: "Termômetro do galpão", writable: false, unit: "°C", value: 28) }

    it "prévia sem erro, instala tudo sem acionar nada; o motor ganha alerta, não max_on_s" do
      k = Packages.kit(site, kit)
      expect(Packages.errors(kit, site, k)).to eq([])
      expect(k.values).to eq("porta" => door.id, "motor" => motor.id, "temperatura" => temp.id)

      package = nil
      expect { package = Packages.install!(site, kit, url("galpao-oficina")) }.not_to change(Command, :count)
      expect(package.installed.pluck("type").tally).to eq("alert_rule" => 3, "dashboard" => 1)
      expect(site.alert_rules.find_by!(name: "Motor ou bomba ligado há mais de 2 horas")).to have_attributes(point_id: motor.id, operator: "eq", value: true, for_s: 7200, enabled: true)
      expect(site.alert_rules.find_by!(name: "Temperatura acima de 40 graus")).to have_attributes(point_id: temp.id, operator: "gt", for_s: 600)
      expect(motor.reload.max_on_s).to be_nil # pacote nunca grava no ponto
      expect(motor.value).to be false
    end

    it "sem sensor de temperatura: o alerta de temperatura fica de fora e a instalação passa" do
      given = { "porta" => door.id, "motor" => motor.id, "temperatura" => "" }
      expect(plan(kit, given)).to include("alert_rule:temperatura-alta" => "skip", "alert_rule:motor-ligado-demais" => "add", "dashboard:painel" => "add")
      package = nil
      expect { package = Packages.install!(site, kit, url("galpao-oficina"), fields: given) }.not_to change(Command, :count)
      expect(site.alert_rules.pluck(:name)).to contain_exactly("Motor ou bomba ligado há mais de 2 horas", "Porta do galpão aberta há 1 hora")
      board = site.dashboards.find(package.ref("dashboard", "painel")["id"])
      expect(board.definition["views"].first["sections"].first["widgets"].pluck("id")).to eq(%w[porta motor alertas])
    end
  end
end
