require "rails_helper"

# Exportar a casa como kit (issues#162): o caminho de ida do importador de kits
# (issues#129/#150). Ida e volta num local vazio, segredos e rede fora, papéis e
# marcadores `items`, fechamento transitivo e limites.
RSpec.describe Packages::KitExport do
  let(:tenant) { create(:tenant) }
  let(:origin) { create(:site, name: "Casa da Praia") }
  let!(:lamp) { create(:point, site: origin, device: create(:device, site: origin, name: "Sala"), name: "Luz da sala", key: "sala.luz", capability: "onoff", value: false) }
  let!(:temp) { create(:point, site: origin, device: create(:device, site: origin, name: "Termômetro"), name: "Temperatura", key: "sala.temp", capability: "measure", unit: "°C", value: 20) }
  # A casa de origem, montada pelo próprio importador (fica igual a uma casa configurada à mão).
  let(:house) do
    {
      "format" => 1, "key" => "casa", "name" => "Casa", "version" => "1.0.0",
      "fields" => [ { "key" => "luz", "label" => "Luz", "kind" => "point", "required" => true },
                    { "key" => "temp", "label" => "Temperatura", "kind" => "point", "required" => true } ],
      "items" => [
        { "type" => "helper", "key" => "modo", "name" => "Modo da casa", "helper" => "select", "form" => { "options_text" => "Casa, Fora, Noite" } },
        { "type" => "helper", "key" => "calor", "name" => "Calor na sala", "helper" => "threshold",
          "form" => { "source" => "{{ fields.temp }}", "upper" => "28", "hysteresis" => "1" } },
        { "type" => "script", "key" => "apagar", "name" => "Apagar a sala",
          "definition" => { "actions" => [ { "type" => "command", "point" => "{{ fields.luz }}", "command" => "off" } ] } },
        { "type" => "script", "key" => "boa-noite", "name" => "Boa noite", "icon" => "moon",
          "fields" => [ { "name" => "aviso", "label" => "Aviso", "type" => "text", "default" => "Boa noite" } ],
          "definition" => { "actions" => [ { "type" => "script", "script" => "{{ items.script.apagar }}", "wait" => true } ] } },
        { "type" => "scene", "key" => "noite", "name" => "Noite",
          "items" => [ { "point" => "{{ fields.luz }}", "value" => false }, { "point" => "{{ items.helper.modo }}", "command" => "select", "value" => "Noite" } ] },
        { "type" => "automation", "key" => "virou-noite", "name" => "Virou noite",
          "definition" => { "triggers" => [ { "type" => "time", "at" => "22:00" } ],
                            "conditions" => [ { "type" => "state", "point" => "{{ items.helper.modo }}", "is" => "Noite" } ],
                            "actions" => [ { "type" => "scene", "scene" => "{{ items.scene.noite }}" },
                                           { "type" => "script", "script" => "{{ items.script.boa-noite }}" } ] } },
        { "type" => "alert_rule", "key" => "calor", "name" => "Sala quente", "point" => "{{ items.helper.calor }}", "operator" => "eq", "value" => true },
        { "type" => "dashboard", "key" => "painel", "name" => "Noite", "definition" => { "schema_version" => 1, "views" => [ { "id" => "casa", "title" => "Casa",
          "sections" => [ { "id" => "noite", "title" => "Noite", "widgets" => [ { "id" => "cenas", "type" => "scene_bar", "scenes" => [ "{{ items.scene.noite }}" ] },
                                                                              { "id" => "modo", "type" => "tile", "bind" => "{{ items.helper.modo }}" } ] } ] } ] } }
      ]
    }
  end

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  before do
    Packages.install!(origin, house, "arquivo:casa.json", fields: { "luz" => lamp.id, "temp" => temp.id })
    origin.dashboards.find_by!(name: "Noite").then { |d| d.publish!(d.definition) unless d.version.positive? }
  end

  def local_ids(site) = [ site.id, *site.points.pluck(:id), *site.areas.pluck(:id), *Automation.where(site: site).pluck(:id), *site.scenes.pluck(:id),
                          *site.alert_rules.pluck(:id), *site.dashboards.pluck(:id), *site.devices.pluck(:id), *Package.where(site: site).pluck(:id) ]

  it "exporta e importa num local vazio recriando tudo ligado certo, sem id do local e sem publicar o que é crítico" do
    result = described_class.call(origin)
    expect(result.error).to be_nil
    json = result.json
    local_ids(origin).each { |id| expect(json).not_to include(id) }
    kit = JSON.parse(json)
    expect(kit).to include("format" => 1, "key" => "casa-da-praia", "name" => "Casa da Praia", "version" => "1.0.0")
    expect(kit["items"].map { |i| i["type"] }.tally).to eq("helper" => 2, "script" => 2, "scene" => 1, "automation" => 1, "alert_rule" => 1, "dashboard" => 1)
    keys = kit["items"].map { |i| "#{i['type']}:#{i['key']}" }
    expect(keys.index("script:apagar-a-sala")).to be < keys.index("script:boa-noite") # a dependência antes de quem usa
    expect(keys.index("scene:noite")).to be < keys.index("automation:virou-noite")
    expect(kit["fields"]).to contain_exactly(include("label" => "Luz da sala", "kind" => "point", "filter" => { "capability" => "onoff" }),
                                             include("label" => "Temperatura", "kind" => "point", "filter" => { "capability" => "measure" }))
    auto = kit["items"].find { |i| i["type"] == "automation" }
    expect(auto["definition"]["conditions"].first["point"]).to eq("{{ items.helper.modo-da-casa }}")
    expect(auto["definition"]["actions"].map { |a| a["scene"] || a["script"] }).to eq([ "{{ items.scene.noite }}", "{{ items.script.boa-noite }}" ])
    expect(kit["items"].find { |i| i["key"] == "calor-na-sala" && i["type"] == "helper" }["form"]["source"]).to match(/\A\{\{ fields\.\w+ \}\}\z/)
    expect(Packages.errors(kit, create(:site))).to eq([])

    # O destino: outro local, a luz é crítica.
    dest = create(:site, name: "Apartamento")
    lamp2 = create(:point, site: dest, device: create(:device, site: dest, name: "Quarto"), name: "Abajur", capability: "onoff", value: false, risk: "critical")
    temp2 = create(:point, site: dest, device: create(:device, site: dest, name: "Sensor"), name: "Termo", capability: "measure", value: 18)
    roles = kit["fields"].to_h { |f| [ f["key"], f["label"] == "Luz da sala" ? lamp2.id : temp2.id ] }
    package = nil
    expect { package = Packages.install!(dest, kit, "arquivo:casa-da-praia.json", fields: roles) }.not_to change { [ Command.count, AutomationRun.count ] }

    count = ->(s) { { "helper" => s.points.helpers.count, "script" => s.scripts.count, "scene" => s.scenes.count, "automation" => s.automations.count,
                      "alert_rule" => s.alert_rules.count, "dashboard" => s.dashboards.where(auto: false).count } }
    expect(count.(dest)).to eq(count.(origin))

    # Mapa origem → destino (registros pelo nome, os pontos deles e os papéis), para comparar as definições.
    map = { lamp.id => lamp2.id, temp.id => temp2.id }
    %i[scripts automations scenes alert_rules].each { |rel| origin.public_send(rel).each { |r| map[r.id] = dest.public_send(rel).find_by!(name: r.name).id } }
    origin.points.helpers.each { |h| map[h.id] = dest.points.helpers.find_by!(name: h.name).id }
    swap = ->(obj) { JSON.parse(map.reject { |a, b| a.blank? || b.blank? }.reduce(JSON.generate(obj)) { |text, (a, b)| text.gsub(a, b) }) }
    body = ->(r) { r.published? ? r.definition : r.draft }

    origin.scripts.each { |s| expect(body.(dest.scripts.find_by!(name: s.name))).to eq(swap.(s.definition)) }
    origin.automations.each { |a| expect(body.(dest.automations.find_by!(name: a.name))).to eq(swap.(a.definition)) }
    expect(dest.scenes.first.items).to eq(swap.(origin.scenes.first.items))
    expect(dest.alert_rules.first.point_id).to eq(map[origin.alert_rules.first.point_id])
    calor = dest.points.helpers.find_by!(name: "Calor na sala")
    expect(calor.address["sources"]).to eq([ temp2.id ])
    expect(calor.address.slice("upper", "hysteresis")).to eq(origin.points.helpers.find_by!(name: "Calor na sala").address.slice("upper", "hysteresis"))
    board = dest.dashboards.find_by!(name: "Noite")
    expect(board.definition).to eq(swap.(origin.dashboards.find_by!(name: "Noite").published))

    # Ponto crítico: o que comanda a luz fica só no rascunho; nada nasce ligado.
    expect(dest.scripts.find_by!(name: "Apagar a sala").published?).to be false # comanda a luz crítica
    expect(dest.scripts.find_by!(name: "Apagar a sala").draft).to be_present
    expect(dest.automations.map(&:enabled)).to all(be false)
    expect(package.installed.size).to eq(8)
    expect(origin.scripts.count).to eq(2) # validar o kit não deixa script vazio no local (autosave)
  end

  it "filtra por tipo e registro e leva junto o que é citado (script que chama script, helper do alerta)" do
    auto = origin.automations.first
    result = described_class.call(origin, ids: { "automation" => [ auto.id ] })
    expect(result.kit["items"].map { |i| "#{i['type']}:#{i['key']}" })
      .to contain_exactly("helper:modo-da-casa", "script:apagar-a-sala", "script:boa-noite", "scene:noite", "automation:virou-noite")
    expect(result.added.pluck("type", "key")).to contain_exactly(%w[helper modo-da-casa], %w[script apagar-a-sala], %w[script boa-noite], %w[scene noite])

    only = described_class.call(origin, types: %w[alert_rule])
    expect(only.kit["items"].map { |i| i["type"] }).to eq(%w[helper alert_rule])
    expect(only.added).to eq([ { "type" => "helper", "key" => "calor-na-sala", "name" => "Calor na sala" } ])

    none = described_class.call(origin, types: [])
    expect(none.error).to eq(I18n.t("packages.export.errors.empty"))
  end

  it "deixa fora o nunca publicado, com aviso" do
    origin.scripts.create!(name: "Rascunho", draft: { "actions" => [] })
    result = described_class.call(origin)
    expect(result.warnings).to include(a_string_including("Rascunho"))
    expect(result.kit["items"].pluck("name")).not_to include("Rascunho")
  end

  it "nunca leva segredo, cabeçalho, credencial, IP, MAC nem mensageiro; troca a Echo por papel" do
    echo = create(:point, site: origin, device: create(:device, site: origin, name: "Echo", address: { "ip" => "192.168.0.50", "mac" => "AA:BB:CC:DD:EE:FF", "credential" => "senha-do-aparelho" }),
                          name: "Echo da sala", capability: "speaker")
    integ = origin.integrations.create!(driver: "alexa", name: "Alexa", credentials: { "token" => "tok-da-integracao" }.to_json)
    defn = { "triggers" => [ { "type" => "manual" } ], "actions" => [
      { "type" => "http", "method" => "POST", "url" => "http://admin:senha123@192.168.0.10/api", "headers" => "Authorization: Bearer tok-cabecalho", "secret" => "meu-segredo" },
      { "type" => "http", "method" => "GET", "url" => "https://api.exemplo.com/status?token=tok-na-url" },
      { "type" => "http", "method" => "GET", "url" => "https://api.exemplo.com/status" },
      { "type" => "notify", "channels" => [ "in_app", "messenger:#{integ.id}", "alexa:#{echo.id}" ], "title" => "Casa",
        "message" => "Aparelho AA:BB:CC:DD:EE:01 em 10.0.0.7 caiu" }
    ] }
    a = origin.automations.create!(name: "Chamar a API", draft: defn)
    a.publish!(a.draft)
    secret_enc = a.reload.definition["actions"].first["secret"]["enc"]

    result = described_class.call(origin, types: %w[automation])
    json = result.json
    [ "senha123", "192.168.0.10", "tok-cabecalho", "meu-segredo", secret_enc, "tok-na-url", "AA:BB:CC:DD:EE:01", "10.0.0.7",
      "192.168.0.50", "AA:BB:CC:DD:EE:FF", "senha-do-aparelho", "tok-da-integracao", integ.id, echo.id ].each { |v| expect(json).not_to include(v) }
    item = result.kit["items"].find { |i| i["name"] == "Chamar a API" }
    acts = item["definition"]["actions"]
    expect(acts[0]).to include("url" => "", "headers" => "", "secret" => "")
    expect(acts[1]["url"]).to eq("")
    expect(acts[2]["url"]).to eq("https://api.exemplo.com/status") # URL pública fica
    expect(acts[3]["channels"]).to eq([ "in_app", "alexa:{{ fields.#{result.roles.find { |r| r['label'] == 'Echo da sala' }['key']} }}" ])
    expect(acts[3]["message"]).to eq("Aparelho [preencher] em [preencher] caiu")
    expect(item["fill"]).to include("definition.actions.0.url", "definition.actions.0.headers", "definition.actions.0.secret", "definition.actions.1.url", "definition.actions.3.message")
    expect(result.fill.pluck("label")).to include("URL", "Cabeçalhos", "Segredo")
    expect(result.warnings).to include(I18n.t("packages.export.warnings.messenger"))

    # Importa: o item com campo a preencher entra só no rascunho, com os campos vazios.
    dest = create(:site)
    echo2 = create(:point, site: dest, device: create(:device, site: dest, name: "Echo"), name: "Echo", capability: "speaker")
    role = result.roles.find { |r| r["label"] == "Echo da sala" }["key"]
    package = Packages.install!(dest, result.kit, "arquivo:x.json", fields: { role => echo2.id })
    copy = dest.automations.find(package.ref("automation", item["key"])["id"])
    expect(copy.published?).to be false
    expect(copy.draft["actions"][0]["url"]).to eq("")
    expect(copy.draft["actions"][3]["channels"]).to eq([ "in_app", "alexa:#{echo2.id}" ])
  end

  it "barra o kit acima dos limites do importador" do
    stub_const("Packages::MAX_ITEMS", 3)
    expect(described_class.call(origin).error).to eq(I18n.t("packages.export.errors.items", n: 8, max: 3))
    stub_const("Packages::MAX_ITEMS", 100)
    stub_const("Packages::MAX_BYTES", 1024)
    expect(described_class.call(origin).error).to start_with("O kit ficou com")
  end

  it "troca id em número e id embutido no texto pelo papel" do
    refs = Dashboards::Export::Refs.new(origin)
    expect(refs.swap({ "a" => lamp.id, "n" => 42 }, "fields")).to eq("a" => "{{ fields.sala_luz }}", "n" => 42)
  end
end
