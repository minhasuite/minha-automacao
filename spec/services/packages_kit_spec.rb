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
    # As duas câmeras empatam no nome ("Ao vivo"): a ordem entre elas segue o id (UUID), aleatória no teste.
    expect(k.values).to match("portao" => gate.id, "bomba" => pump.id, "cameras" => contain_exactly(cam1.id, cam2.id))
    expect(k.payload.find { |f| f["key"] == "bomba" }).to include("kind" => "point", "required" => true, "suggestion" => pump.id)
    expect(k.payload.find { |f| f["key"] == "bomba" }["options"].pluck("id")).to eq([ pump.id, lamp.id ]) # só onoff, o provável primeiro

    package = nil
    expect { package = Packages.install!(site, kit, url) }.not_to change(Command, :count)
    # As duas câmeras empatam no nome ("Ao vivo"): a ordem entre elas segue o id (UUID), aleatória no teste.
    expect(package.field_values).to match("portao" => gate.id, "bomba" => pump.id, "cameras" => contain_exactly(cam1.id, cam2.id))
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
    binds = widgets.filter_map { |w| w["bind"] }
    # A 3ª câmera saiu; as duas que ficam seguem o id (UUID) no empate do nome, como acima.
    expect(binds.first(2)).to eq([ gate.id, pump.id ])
    expect(binds.drop(2)).to contain_exactly(cam1.id, cam2.id)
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
      m["items"] << { "type" => "alert_rule", "key" => "x3", "name" => "Pelo mensageiro", "point" => "{{ fields.portao }}", "operator" => "eq", "value" => true, "channels" => [ "messenger:#{SecureRandom.uuid}" ] }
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

# Kits 2a (issues#150): item script e `{{ items.<tipo>.<key> }}` ligando as
# peças do mesmo kit (helper, script, cena, automação, alerta e painel).
RSpec.describe "Pacotes: kits com itens ligados (script e items)" do
  let(:tenant) { create(:tenant) }
  let(:site) { create(:site) }
  let!(:lamp) { create(:point, site: site, device: create(:device, site: site, name: "Sala"), name: "Luz da sala", capability: "onoff", value: true) }
  let(:kit) { JSON.parse(file_fixture("kit_modo_noite.json").read) }
  let(:url) { "https://x.test/modo-noite.json" }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  def ids(package) = package.installed.to_h { |r| [ "#{r['type']}:#{r['key']}", r["id"] ] }
  def plan(manifest, given = nil, package = nil) = Packages.preview(site, manifest, package, Packages.kit(site, manifest, package, given)).index_by { |i| "#{i['type']}:#{i['key']}" }

  it "instala na ordem das referências, troca cada marcador pelo id certo e não executa nada" do
    expect(Packages.errors(kit, site)).to eq([])
    expect(Packages.preview(site, kit).pluck("key")).to eq(kit["items"].pluck("key")) # o plano segue a ordem do manifesto
    expect(plan(kit)["script:boa-noite"]).to include("type_label" => "Script", "action" => "add")

    package = nil
    expect { package = Packages.install!(site, kit, url) }.not_to change { [ Command.count, AutomationRun.count, Event.where(kind: "scene").count ] }
    expect(package.installed.pluck("type")).to eq(%w[helper script script dashboard scene automation alert_rule])
    id = ids(package)

    modo = site.points.helpers.find(id["helper:modo"])
    apagar = site.scripts.find(id["script:apagar"])
    boa = site.scripts.find(id["script:boa-noite"])
    expect([ apagar, boa ].map(&:kind)).to eq(%w[script script])
    expect([ apagar, boa ].map(&:published?)).to eq([ true, true ])
    expect(boa).to have_attributes(icon: "moon", fields: [ hash_including("name" => "aviso", "type" => "text") ])
    expect(boa.definition["actions"].first).to include("type" => "script", "script" => apagar.id)
    expect(apagar.definition["actions"].first["point"]).to eq(lamp.id) # o `fields` convive com o `items`
    boa_point = Scripts.point_for(boa)
    expect(package.ref("script", "boa-noite")).to include("id" => boa.id, "point_id" => boa_point.id, "digest" => be_present)

    auto = site.automations.find(id["automation:virou-noite"])
    expect(auto.definition["triggers"].first).to include("point" => modo.id, "to" => "Noite")
    expect(auto.definition["actions"].pluck("scene", "script")).to eq([ [ id["scene:noite"], nil ], [ nil, boa.id ] ])
    expect(auto.enabled).to be false
    expect(site.scenes.find(id["scene:noite"]).items.pluck("point_id")).to eq([ lamp.id, modo.id ])
    expect(site.alert_rules.find(id["alert_rule:fora"]).point_id).to eq(modo.id)
    widgets = site.dashboards.find(id["dashboard:painel-noite"]).definition["views"].first["sections"].first["widgets"]
    expect(widgets.pluck("bind")).to eq([ boa_point.id, modo.id ]) # `.point` = o ponto do script, não o script
    expect(lamp.reload.value).to be true

    again = Packages.install!(site, kit, url)
    expect(ids(again)).to eq(id) # reinstalar mantém os registros e as ligações
    expect(again.ref("script", "boa-noite")["point_id"]).to eq(boa_point.id)
    expect(site.automations.find(id["automation:virou-noite"]).definition["actions"].last["script"]).to eq(boa.id)
    expect([ site.scripts.count, Point.where(capability: "script").count, AutomationRun.count, Command.count ]).to eq([ 2, 2, 0, 0 ])
  end

  it "script com ponto crítico fica só no rascunho; editado pela pessoa recebe a versão nova só no rascunho" do
    lamp.update!(risk: "critical")
    package = Packages.install!(site, kit, url)
    apagar = site.scripts.find(package.ref("script", "apagar")["id"])
    expect(apagar).to have_attributes(published?: false)
    expect(apagar.draft.to_json).to include(lamp.id)
    expect([ Command.count, AutomationRun.count ]).to eq([ 0, 0 ])

    lamp.update!(risk: "normal")
    boa = site.scripts.find(package.ref("script", "boa-noite")["id"])
    boa.publish!(boa.definition.deep_dup.tap { |d| d["actions"].last["title"] = "Minha casa" })
    expect(Packages.edited(package.reload)).to eq([ "Boa noite" ])
    expect(Packages.preview(site, kit, package).find { |i| i["key"] == "boa-noite" }["note"]).to eq("Você mudou este script: a versão nova vai para o rascunho dele.")

    updated = Packages.install!(site, kit, url)
    expect(updated.warnings).to eq([ "Boa noite: você tinha mudado este script, então a versão nova ficou no rascunho." ])
    expect(boa.reload.definition["actions"].last["title"]).to eq("Minha casa")
    expect(boa.draft["actions"].last["title"]).to eq("Casa")
  end

  it "recusa ciclo, tipo, key e sufixo inexistentes antes de gravar" do
    bad = kit.deep_dup.tap do |m|
      m["items"] << { "type" => "script", "key" => "a", "name" => "A", "definition" => { "actions" => [ { "type" => "script", "script" => "{{ items.script.b }}" } ] } }
      m["items"] << { "type" => "script", "key" => "b", "name" => "B", "definition" => { "actions" => [ { "type" => "script", "script" => "{{ items.script.a }}" } ] } }
      m["items"] << { "type" => "scene", "key" => "eu", "name" => "Eu", "items" => [ { "point" => "{{ items.scene.eu }}", "value" => true } ] }
      m["items"] << { "type" => "automation", "key" => "x1", "name" => "X", "definition" => { "triggers" => [ { "type" => "state", "point" => "{{ items.helper.sumiu }}" } ],
                                                                                         "actions" => [ { "type" => "script", "script" => "{{ items.dashboard.painel-noite }}" },
                                                                                                        { "type" => "scene", "scene" => "{{ items.script.apagar.id }}" } ] } }
      m["items"] << { "type" => "device_map", "key" => "h2", "map" => "tuya", "data" => { "codes" => { "x" => { "name" => "{{ items.helper.modo }}" } } } }
    end
    errors = Packages.errors(bad, site).join(" | ")
    expect(errors).to include("referência em ciclo entre itens: script:a → script:b → script:a")
    expect(errors).to include("item 11 (x1): {{ items.helper.sumiu }}: não há item helper \"sumiu\" no manifesto.")
    expect(errors).to include("item 11 (x1): {{ items.dashboard.painel-noite }}: só dá para apontar para scene, script, helper, automation, alert_rule.")
    expect(errors).to include("item 11 (x1): {{ items.script.apagar.id }}: sufixo \"id\" desconhecido")
    expect(errors).to include("item 12 (h2): o marcador items só vale em automation, script, scene, alert_rule, dashboard, helper.")
    self_ref = kit.deep_dup.tap { |m| m["items"] << { "type" => "scene", "key" => "eu", "name" => "Eu", "items" => [ { "point" => "{{ items.scene.eu }}", "value" => true } ] } }
    expect(Packages.errors(self_ref, site)).to eq([ "referência em ciclo entre itens: scene:eu → scene:eu." ])
    expect { Packages.install!(site, bad, url) }.to raise_error(Packages::Error)
    expect([ site.packages.count, site.scripts.count, site.points.helpers.count ]).to eq([ 0, 0, 0 ])
  end

  it "o erro do tipo, que só aparece com os ids reais, desfaz a instalação inteira" do
    bad = kit.deep_dup.tap { |m| m["items"].find { |i| i["key"] == "fora" }["operator"] = "zz" }
    expect(Packages.errors(bad, site)).to eq([]) # antes de gravar, só a estrutura do marcador
    expect { Packages.install!(site, bad, url) }.to raise_error(Packages::Error, /\Aitem 6 \(fora\): /)
    expect([ site.packages.count, site.scripts.count, site.points.helpers.count, site.scenes.count, site.automations.count, site.dashboards.where(kind: "custom").count ]).to eq([ 0, 0, 0, 0, 0, 0 ])
    expect(Point.where(capability: "script").count).to eq(0)
  end

  it "quem aponta para um item podado sai em cascata e o plano diz por quê; passo de cena e widget saem sozinhos" do
    p = plan(kit, { "luz" => "" })
    expect(p["script:apagar"]).to include("action" => "skip").and(satisfy { |i| !i.key?("reason") }) # papel opcional vazio (parte 1)
    expect(p["script:boa-noite"]).to include("action" => "skip", "reason" => "depende de script Apagar a sala, que ficou de fora")
    expect(p["automation:virou-noite"]).to include("action" => "skip", "reason" => "depende de script Boa noite, que ficou de fora")
    expect(p.values_at("scene:noite", "dashboard:painel-noite", "alert_rule:fora", "helper:modo").pluck("action")).to eq(%w[add add add add])

    package = Packages.install!(site, kit, url, fields: { "luz" => "" })
    expect(package.installed.pluck("type")).to eq(%w[helper dashboard scene alert_rule])
    modo = package.ref("helper", "modo")["id"]
    expect(site.scenes.find(package.ref("scene", "noite")["id"]).items.pluck("point_id")).to eq([ modo ]) # o passo da luz saiu
    board = site.dashboards.find(package.ref("dashboard", "painel-noite")["id"])
    expect(board.definition["views"].first["sections"].first["widgets"].pluck("id")).to eq(%w[modo]) # o botão do script saiu

    # Widget que aponta para um item podado e para outro que ficou sai sozinho; o painel fica.
    two = kit.deep_dup.tap { |m| m["items"].find { |i| i["key"] == "painel-noite" }["definition"]["views"].first["sections"].first["widgets"].first["title"] = "{{ items.helper.modo }}" }
    expect(plan(two, { "luz" => "" })["dashboard:painel-noite"]).to include("action" => "add")

    # Escolhendo a luz depois, tudo entra; tirando de novo, os que saíram em cascata são desinstalados.
    full = Packages.install!(site, kit, url, fields: { "luz" => lamp.id })
    expect(full.installed.size).to eq(7)
    expect(full.ref("helper", "modo")["id"]).to eq(modo)
    again = Packages.install!(site, kit, url, fields: { "luz" => "" })
    expect(again.installed.size).to eq(4)
    expect([ site.scripts.count, site.automations.count, Point.where(capability: "script").count ]).to eq([ 0, 0, 0 ])
    expect(plan(kit, { "luz" => "" }, again)["script:boa-noite"]).to include("action" => "skip", "reason" => be_present)
  end

  it "script por blueprint de script (do manifesto); domínio trocado é recusado nos dois sentidos" do
    bp = { "type" => "blueprint", "key" => "desligar", "name" => "Desligar", "domain" => "script", "mode" => "single",
           "inputs" => [ { "key" => "alvo", "label" => "Alvo", "type" => "point" } ],
           "definition" => { "actions" => [ { "type" => "command", "point" => { "!input" => "alvo" }, "command" => "off" } ] } }
    manifest = { "format" => 1, "key" => "bp-script", "name" => "BP", "version" => "1.0.0",
                 "items" => [ bp, { "type" => "script", "key" => "sala", "name" => "Desligar a sala", "blueprint" => "desligar", "inputs" => { "alvo" => lamp.id } } ] }
    package = Packages.install!(site, manifest, url)
    script = site.scripts.find(package.ref("script", "sala")["id"])
    expect(script).to have_attributes(published?: true, mode: "single", blueprint: site.blueprints.find(package.ref("blueprint", "desligar")["id"]))
    expect(script.definition["actions"].first["point"]).to eq(lamp.id)
    expect(package.ref("script", "sala")["point_id"]).to eq(Scripts.point_for(script).id)
    expect([ Command.count, AutomationRun.count ]).to eq([ 0, 0 ])

    wrong = manifest.deep_dup.tap do |m|
      m["items"] << { "type" => "automation", "key" => "auto", "name" => "A", "blueprint" => "desligar", "inputs" => { "alvo" => lamp.id } }
      m["items"] << kit["items"].find { |i| i["key"] == "apagar" }.merge("key" => "dois", "definition" => nil, "blueprint" => "builtin:aviso_aberto", "inputs" => {}).compact
      m["items"] << { "type" => "script", "key" => "tres", "name" => "T", "fields" => [ { "name" => "Ruim!", "type" => "nada" } ], "definition" => { "actions" => [ { "type" => "notify", "title" => "x" } ] } }
      m["items"] << { "type" => "script", "key" => "quatro", "name" => "Q", "definition" => { "triggers" => [ { "type" => "manual" } ], "actions" => [ { "type" => "notify", "title" => "x" } ] } }
    end
    errors = Packages.errors(wrong, site).join(" | ")
    expect(errors).to include("item 3 (auto): o blueprint \"desligar\" é de script; aqui só automação.")
    expect(errors).to include("item 4 (dois): o blueprint \"builtin:aviso_aberto\" é de automação; aqui só script.")
    expect(errors).to include("item 5 (tres): Fields têm tipo inválido em Ruim!") # Automation#fields_valid
    expect(errors).to include("item 6 (quatro): Script não tem gatilho nem condição")
  end

  it "remover apaga os scripts e os pontos deles, e só o que o kit pôs" do
    package = Packages.install!(site, kit, url, fields: { "luz" => lamp.id })
    mine = site.scripts.create!(name: "Meu script", draft: { "actions" => [] })
    expect(Point.where(capability: "script").count).to eq(3)
    Packages.uninstall!(package)
    expect(site.scripts.pluck(:id)).to eq([ mine.id ])
    expect(Point.where(capability: "script").pluck("address")).to eq([ { "script_id" => mine.id } ])
    expect([ site.automations.count, site.scenes.count, site.alert_rules.count, site.points.helpers.count, site.dashboards.where(kind: "custom").count ]).to eq([ 0, 0, 0, 0, 0 ])
    expect(lamp.reload).to be_present
  end
end
