require "rails_helper"

# Kits de instalação (issues#129): papéis (`fields`) com de-para, itens
# automação/cena/regra de alerta e o kit oficial "Casa com portão, piscina e
# câmeras" (cópia em spec/fixtures). Instalar não aciona nada.
RSpec.describe "Pacotes: kits com de-para" do
  let(:tenant) { create(:tenant) }
  let(:site) { create(:site) }
  let(:garage) { create(:area, site: site, name: "Garagem") }
  let(:pool) { create(:area, site: site, name: "Área da piscina") }
  let!(:gate) { create(:point, site: site, device: create(:device, site: site, area: garage, name: "Sensor de abertura"), name: "Portão", capability: "contact", value: false) }
  let!(:pump) { create(:point, site: site, device: create(:device, site: site, area: pool, name: "Bomba da piscina"), name: "Bomba", capability: "onoff", value: false) }
  let!(:lamp) { create(:point, site: site, device: create(:device, site: site, name: "Sala"), name: "Luz da sala", capability: "onoff", value: false) }
  let!(:cam1) { create(:point, site: site, device: create(:device, site: site, name: "Câmera da frente"), name: "Ao vivo", key: "cam_frente", capability: "stream") }
  let!(:cam2) { create(:point, site: site, device: create(:device, site: site, name: "Câmera do quintal"), name: "Ao vivo", key: "cam_quintal", capability: "stream") }
  let(:kit) { JSON.parse(file_fixture("kit_casa_portao_piscina_cameras.json").read) }
  let(:url) { "https://github.com/minhasuite/minha-automacao-marketplace/tree/main/packages/casa-portao-piscina-cameras" }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  def plan(manifest, package = nil, given = nil)
    k = Packages.kit(site, manifest, package, given)
    Packages.preview(site, manifest, package, k).to_h { |i| [ "#{i['type']}:#{i['key']}", i["action"] ] }
  end

  it "o kit oficial é válido, sugere os aparelhos pelo nome e instala sem acionar nada" do
    k = Packages.kit(site, kit)
    expect(Packages.errors(kit, site, k)).to eq([])
    expect(k.values).to eq("portao" => gate.id, "bomba" => pump.id, "cameras" => [ cam1.id, cam2.id ])
    expect(k.payload.find { |f| f["key"] == "bomba" }).to include("kind" => "point", "required" => true, "suggestion" => pump.id)
    expect(k.payload.find { |f| f["key"] == "bomba" }["options"].pluck("id")).to eq([ pump.id, lamp.id ]) # só onoff, o provável primeiro

    package = nil
    expect { package = Packages.install!(site, kit, url) }.not_to change(Command, :count)
    expect(package.field_values).to eq("portao" => gate.id, "bomba" => pump.id, "cameras" => [ cam1.id, cam2.id ])
    expect(package.installed.pluck("type")).to eq(%w[blueprint dashboard automation automation alert_rule scene])

    autos = site.automations.where(id: package.installed.select { |r| r["type"] == "automation" }.pluck("id"))
    expect(autos.map(&:enabled)).to eq([ false, false ])
    expect(autos.map(&:published?)).to eq([ true, true ])
    filter = autos.find_by!(name: "Horário do filtro")
    expect(filter.definition.to_json).to include(pump.id)
    gate_auto = autos.find_by!(name: "Portão aberto por muito tempo")
    expect(gate_auto.blueprint.source).to eq("package:casa-portao-piscina-cameras")
    expect(gate_auto.definition["triggers"].first).to include("point" => gate.id, "to" => true, "for" => "10m") # "open" vira o valor do contato

    scene = site.scenes.find_by!(name: "Saindo de casa")
    expect(scene.items).to eq([ { "point_id" => pump.id, "command" => "off", "value" => nil } ])
    expect(Event.where(kind: "scene").count).to eq(0)
    rule = site.alert_rules.find_by!(name: "Portão aberto há 30 minutos")
    expect(rule).to have_attributes(point_id: gate.id, value: true, for_s: 1800, enabled: true)
    expect(rule.escalation).to eq([ { "wait_s" => 0, "channels" => Notifier.default_channels } ])

    board = site.dashboards.find(package.ref("dashboard", "painel")["id"])
    widgets = board.definition["views"].first["sections"].flat_map { |s| s["widgets"] }
    expect(widgets.filter_map { |w| w["bind"] }).to eq([ gate.id, pump.id, cam1.id, cam2.id ]) # a 3ª câmera saiu
    expect(pump.reload.value).to be false
  end

  it "ponto crítico deixa a automação só no rascunho; na sombra continua sem nada sair" do
    pump.update!(risk: "critical")
    site.update!(shadow: true)
    package = Packages.install!(site, kit, url)
    filter = site.automations.find(package.ref("automation", "horario-filtro")["id"])
    expect(filter).to have_attributes(published?: false, enabled: false)
    expect(filter.draft.to_json).to include(pump.id)
    expect(Command.count).to eq(0)
    expect(ShadowAction.count).to eq(0)
  end

  it "papel obrigatório vazio bloqueia; opcional vazio tira o que depende dele do plano" do
    k = Packages.kit(site, kit, nil, { "portao" => "", "bomba" => pump.id, "cameras" => [] })
    expect(Packages.errors(kit, site, k)).to eq([ "Escolha quem faz: Portão." ])
    expect { Packages.install!(site, kit, url, fields: { "portao" => "" }) }.to raise_error(Packages::Error, /Portão/)
    expect(site.packages.reload).to be_empty

    lone = kit.deep_dup.tap do |m|
      m["items"] << { "type" => "scene", "key" => "cinema", "name" => "Cinema", "items" => [ { "point" => "{{ fields.cameras.1 }}", "value" => "x" } ] }
      m["items"] << { "type" => "scene", "key" => "chegando", "name" => "Chegando", "items" => [ { "point" => "{{ fields.bomba }}", "value" => true }, { "point" => "{{ fields.luz }}", "value" => true } ] }
      m["fields"] << { "key" => "luz", "label" => "Luz da entrada", "kind" => "point", "filter" => { "capability" => "onoff" }, "suggest" => [ "entrada" ] }
    end
    p = plan(lone, nil, { "portao" => gate.id, "bomba" => pump.id, "cameras" => [], "luz" => "" })
    expect(p).to include("scene:cinema" => "skip", "scene:chegando" => "add", "dashboard:painel" => "add")
    package = Packages.install!(site, lone, url, fields: { "portao" => gate.id, "bomba" => pump.id, "cameras" => [], "luz" => "" })
    expect(site.scenes.find_by!(name: "Chegando").items.size).to eq(1) # o passo da luz (papel vazio) saiu
    expect(package.ref("scene", "cinema")).to be_nil
    board = site.dashboards.find(package.ref("dashboard", "painel")["id"])
    expect(board.definition["views"].first["sections"].pluck("id")).to eq(%w[agora]) # sem câmeras, a seção sai
  end

  it "atualizar reaproveita o de-para, pede só o papel novo e não sobrescreve a automação editada" do
    package = Packages.install!(site, kit, url)
    filter = site.automations.find(package.ref("automation", "horario-filtro")["id"])
    expect(Packages.edited(package)).to eq([])
    mine = filter.definition.deep_dup.tap { |d| d["triggers"].first["at"] = "07:00" }
    filter.publish!(mine)
    filter.update!(enabled: true)
    expect(Packages.edited(package.reload)).to eq([ "Horário do filtro" ])

    v2 = kit.deep_dup.tap do |m|
      m["version"] = "1.1.0"
      m["fields"] << { "key" => "abajur", "label" => "Abajur da entrada", "kind" => "point", "required" => true, "filter" => { "capability" => "onoff" } }
      m["items"].find { |i| i["key"] == "horario-filtro" }["definition"]["triggers"].first["at"] = "09:00"
      m["items"].find { |i| i["key"] == "saindo-de-casa" }["items"] << { "point" => "{{ fields.abajur }}", "value" => false }
    end
    k = Packages.kit(site, v2, package)
    expect(k.roles.select { |r| k.attention?(r) }.map(&:key)).to eq(%w[abajur])
    expect(Packages.errors(v2, site, k)).to eq([ "Escolha quem faz: Abajur da entrada." ]) # nenhum ponto com esse nome: não chuta
    expect(Packages.preview(site, v2, package, k).find { |i| i["key"] == "horario-filtro" }["note"]).to include("rascunho")

    updated = Packages.install!(site, v2, url, fields: { "abajur" => lamp.id })
    expect(updated.field_values).to include("portao" => gate.id, "bomba" => pump.id, "abajur" => lamp.id)
    expect(updated.warnings.join).to include("Horário do filtro")
    filter.reload
    expect(filter.definition["triggers"].first["at"]).to eq("07:00") # a da pessoa continua publicada e ligada
    expect(filter.draft["triggers"].first["at"]).to eq("09:00")
    expect(filter.enabled).to be true
    gate_auto = site.automations.find(updated.ref("automation", "portao-aberto")["id"])
    expect(gate_auto.enabled).to be false
    expect(site.scenes.find_by!(name: "Saindo de casa").items.size).to eq(2)

    # Remover apaga tudo o que o kit pôs (a editada também) e nada além.
    other = site.automations.create!(name: "Minha", draft: { "triggers" => [], "actions" => [] })
    Packages.uninstall!(updated.reload)
    expect(site.automations.pluck(:id)).to eq([ other.id ])
    expect([ site.scenes.count, site.alert_rules.count, site.dashboards.where(kind: "custom").count ]).to eq([ 0, 0, 0 ])
    expect(site.blueprints.where("source LIKE 'package:%'").count).to eq(0)
  end

  it "mudar o blueprint do kit atualiza a automação que ninguém editou, sem aviso falso" do
    package = Packages.install!(site, kit, url)
    v2 = kit.deep_dup.tap do |m|
      m["version"] = "1.1.0"
      m["items"].find { |i| i["key"] == "aviso-aberto" }["definition"]["actions"].first["message"] = "{{ trigger.point }} segue aberto."
    end
    expect(Packages.preview(site, v2, package, Packages.kit(site, v2, package)).find { |i| i["key"] == "portao-aberto" }["note"]).to be_nil

    updated = Packages.install!(site, v2, url)
    expect(updated.warnings).to eq([])
    gate_auto = site.automations.find(updated.ref("automation", "portao-aberto")["id"])
    expect(gate_auto.definition["actions"].first["message"]).to eq("{{ trigger.point }} segue aberto.") # publicada, não presa no rascunho
    expect(gate_auto.enabled).to be false
    expect(Packages.edited(updated.reload)).to eq([])
  end

  it "valida papéis, marcadores, blueprint, cena e canais do alerta" do
    bad = kit.deep_dup.tap do |m|
      m["fields"] << { "key" => "Ruim", "kind" => "number" }
      m["items"] << { "type" => "automation", "key" => "x1", "name" => "X", "blueprint" => "nao-existe", "inputs" => {} }
      m["items"] << { "type" => "automation", "key" => "x2", "name" => "X", "blueprint" => "aviso-aberto", "definition" => {} }
      m["items"] << { "type" => "alert_rule", "key" => "x3", "name" => "Pela Echo", "point" => "{{ fields.portao }}", "operator" => "eq", "value" => true, "channels" => [ "alexa:#{lamp.id}" ] }
      m["items"] << { "type" => "scene", "key" => "x4", "name" => "Fantasma", "items" => [ { "point" => "{{ fields.sumiu }}", "value" => true } ] }
    end
    errors = Packages.errors(bad, site).join(" | ")
    expect(errors).to include("papel 4", "marcador de papel não declarado em fields: sumiu", "blueprint \"nao-existe\" não existe", "use blueprint ou definition", "channels só aceita in_app, push")
    expect { Packages.install!(site, bad, url) }.to raise_error(Packages::Error)
    expect(site.automations.count).to eq(0)

    builtin = { "format" => 1, "key" => "aviso", "name" => "Aviso", "version" => "1.0.0",
                "fields" => [ { "key" => "porta", "label" => "Porta", "kind" => "point", "required" => true, "filter" => { "capability" => "contact" } } ],
                "items" => [ { "type" => "automation", "key" => "aberta", "name" => "Porta aberta", "blueprint" => "builtin:aviso_aberto", "inputs" => { "sensor" => "{{ fields.porta }}" } } ] }
    package = Packages.install!(site, builtin, "https://x.test/m.json", fields: { "porta" => gate.id })
    auto = site.automations.find(package.ref("automation", "aberta")["id"])
    expect(auto.blueprint.source).to eq("builtin:aviso_aberto")
    expect(auto).to have_attributes(enabled: false, published?: true)
    Packages.uninstall!(package)
    expect(site.blueprints.where(source: "builtin:aviso_aberto").count).to eq(1) # o embutido não é do pacote
  end
end
