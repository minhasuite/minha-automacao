require "rails_helper"

# appweb: telas da web pelo app (AppScreen). A página que o navegador recebe
# vira blocos; o envio do formulário passa pelo mesmo controlador da web. O
# formulário de plugin (aqui um plugin de integração falso, com a partial
# dele) chega ao app sem tela fixa por tipo.
RSpec.describe "Telas do servidor no app (appweb)" do
  let(:user) { create(:user, name: "Teste Dono") }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Teste Casa") } }

  def screen(path) = get("/api/v1/screen", params: { path: path }, headers: auth_headers(user))
  def submit(path, fields, method: "post") = post("/api/v1/screen", params: { path: path, method: method, fields: fields }, headers: auth_headers(user), as: :json)
  def page = response.parsed_body.dig("data", "page")
  def walk(blocks, &) = blocks.each { |b| yield b; walk(Array(b["c"]), &); Array(b["rows"]).flatten.each { |c| walk(Array(c), &) } if b["rows"] }
  def all_blocks = [].tap { |out| walk(page["blocks"] + page["actions"].to_a) { |b| out << b } }

  it "exige o token do app" do
    get "/api/v1/screen", params: { path: "/configuracoes" }
    expect(response).to have_http_status(:unauthorized)
  end

  it "não abre rota fora da web nem as de sessão" do
    [ "/api/v1/me", "/entrar", "//exemplo.com", "/nao-existe", "https://exemplo.com/" ].each do |p|
      screen(p)
      expect(response).to have_http_status(:not_found), p
    end
  end

  it "transcodifica a tela: título, voltar, submenu, selos e o menu lateral" do
    screen("/configuracoes/saude")
    expect(response).to have_http_status(:ok)
    expect(page["title"]).to be_present
    expect(page["menu"].map { |m| m["href"] }).to include("/configuracoes")
    sub = all_blocks.find { |b| b["t"] == "subnav" }
    expect(sub["items"]).to include(a_hash_including("href" => "/configuracoes/saude", "current" => true))
    expect(all_blocks.map { |b| b["t"] }).to include("card", "badge", "heading")
    expect(all_blocks.select { |b| b["t"] == "heading" }.map { |b| b["icon"] }).to include("shield-check")
  end

  it "cabeçalho do Ss::PageComponent (voltar, subtítulo) e a escolha de ícone da gem como select" do
    screen("/locais/#{site.id}/helpers/novo?tipo=toggle")
    expect(page["title"]).to be_present
    expect(page["back"]).to be_present
    expect(page["subtitle"]).to be_present
    pick = all_blocks.find { |b| b["t"] == "field" && b["name"] == "helper[icon]" }
    expect(pick).to include("kind" => "select")
    expect(pick["options"].map { |o| o["value"] }).to include("", "sun")
  end

  describe "formulário de plugin de integração (plugin falso por stub_const)" do
    let(:fake) do
      Class.new(Integrations::Plugin) do
        describe key: "teste_app", title: "Teste App", icon: "cube", description: "Plugin falso", driver: "virtual"
        def self.setup(site, form)
          return outcome(:form, alert: "Informe o endereço.") if form[:host].blank?

          integ = new_integration(site, name: form[:name].presence || title, settings: { "host" => form[:host], "modo" => form[:modo] })
          integ.save!
          outcome(:list, integration: integ, notice: "Teste App conectado.")
        end
      end
    end
    let(:views) { Dir.mktmpdir }

    before do
      stub_const("Integrations::TesteAppPlugin", fake)
      stub_const("Integrations::PLUGINS", Integrations::PLUGINS + %w[TesteAppPlugin])
      FileUtils.mkdir_p("#{views}/web/integrations/forms")
      File.write("#{views}/web/integrations/forms/_teste_app.html.erb", <<~ERB)
        <div><%= f.label :host, "Endereço", class: "ss-label" %><%= f.text_field :host, class: "ss-input", placeholder: "192.168.0.9", required: true %></div>
        <div><%= f.label :modo, "Modo", class: "ss-label" %><%= f.select :modo, [["Rápido", "r"], ["Lento", "l"]], {}, class: "ss-input" %></div>
        <label><%= f.check_box :local %> Só na rede local</label>
      ERB
      Web::IntegrationsController.prepend_view_path(views)
    end

    after { FileUtils.rm_rf(views) }

    it "chega como campos e o envio cria pela mesma regra da web, com o aviso" do
      screen("/locais/#{site.id}/integracoes/nova?tipo=teste_app")
      expect(response).to have_http_status(:ok)
      form = all_blocks.find { |b| b["t"] == "form" }
      expect(form).to include("method" => "post")
      fields = all_blocks.select { |b| b["t"] == "field" }.index_by { |f| f["name"] }
      expect(fields["integration[host]"]).to include("kind" => "text", "label" => "Endereço", "placeholder" => "192.168.0.9", "required" => true)
      expect(fields["integration[modo]"]["options"].map { |o| o["value"] }).to eq(%w[r l])
      expect(fields["integration[local]"]).to include("kind" => "checkbox", "label" => "Só na rede local", "checked" => false)
      expect(all_blocks).to include(a_hash_including("t" => "submit"))

      submit(form["action"], form["hidden"] + [ [ "integration[host]", "" ] ])
      expect(response.parsed_body.dig("meta", "status")).to eq(422)
      expect(page["flash"]).to include(a_hash_including("tone" => "danger", "text" => "Informe o endereço."))

      submit(form["action"], form["hidden"] + [ [ "integration[host]", "10.0.0.9" ], [ "integration[modo]", "l" ] ])
      expect(response.parsed_body.dig("meta", "status")).to eq(200)
      expect(page["path"]).to eq("/locais/#{site.id}/integracoes")
      expect(page["flash"]).to include(a_hash_including("tone" => "success", "text" => "Teste App conectado."))
      expect(within(tenant) { site.integrations.find_by(driver: "virtual").settings }).to include("host" => "10.0.0.9", "modo" => "l")
    end
  end

  it "Diário, Histórico e Mapa trazem a troca de local (do menu da moldura) como faixa no topo" do
    other = within(tenant) { create(:site, name: "Teste Loja") }
    %w[/diario /historico /mapa].each do |path|
      screen("#{path}?site_id=#{other.id}")
      expect(response).to have_http_status(:ok), path
      sub = page["blocks"].first
      expect(sub["t"]).to eq("subnav"), path
      expect(sub["items"].map { |i| [ i["label"], i["current"] ] }).to contain_exactly([ "Teste Casa", false ], [ "Teste Loja", true ])
      expect(sub["items"].map { |i| i["href"] }).to include("#{path}?site_id=#{other.id}")
    end
  end

  # issues#133: o acesso técnico abre no app pela mesma página da pessoa (sem tela nativa).
  it "acesso técnico: a página da pessoa traz selo, tempo restante e o encerrar com confirmação; o envio libera e encerra" do
    tec = create(:user, tenant: tenant, name: "Teste Técnico", role: "member")
    path = "/configuracoes/pessoas/#{tec.id}"
    screen(path)
    grant = all_blocks.find { |b| b["t"] == "form" && b["action"] == "#{path}/acesso-tecnico" }
    fields = all_blocks.select { |b| b["t"] == "field" }.index_by { |f| f["name"] }
    expect(fields["support[duration]"]["options"].map { |o| o["value"] }).to eq(%w[1 4 24 72 until])
    expect(fields["support[site_ids][]"]).to include("kind" => "checkbox", "value" => site.id, "checked" => true)
    submit(grant["action"], grant["hidden"] + [ [ "support[duration]", "4" ], [ "support[site_ids][]", site.id ] ])
    expect(page["flash"]).to include(a_hash_including("tone" => "success"))
    access = within(tenant) { SupportAccess.sole }

    screen(path)
    # O selo chega como trecho com tom (cabeçalho e card): o texto com a hora e o tempo restante.
    expect(all_blocks.to_s).to include("Acesso técnico até #{within(tenant) { access.until_label }}", "Faltam 3 h 59 min")
    stop = all_blocks.find { |b| b["t"] == "form" && b["action"] == "#{path}/acesso-tecnico/#{access.id}" }
    expect(stop).to include("method" => "delete", "confirm" => a_string_including("perde o acesso técnico"))
    submit(stop["action"], stop["hidden"], method: stop["method"])
    expect(access.reload).to be_revoked
    expect(page["flash"]).to include(a_hash_including("tone" => "success"))
  end

  it "respeita o papel: leitor não abre a tela de técnico" do
    reader = create(:user, tenant: tenant, name: "Teste Leitor", role: "member")
    get "/api/v1/screen", params: { path: "/locais/#{site.id}/integracoes/nova?tipo=shelly" }, headers: auth_headers(reader)
    expect(response.parsed_body.dig("data", "page", "blocks").to_s).not_to include("integration[host]")
  end

  it "link de uso único abre a web já logado, uma vez só" do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    post "/api/v1/screen/bridge", params: { to: "/configuracoes/seguranca" }, headers: auth_headers(user)
    url = response.parsed_body.dig("data", "url")
    expect(url).to include("/entrar/ponte?t=")
    get URI.parse(url).request_uri
    expect(response).to redirect_to("/configuracoes/seguranca")
    get "/configuracoes/seguranca"
    expect(response).to have_http_status(:ok)
    reset!
    get URI.parse(url).request_uri
    expect(response).to redirect_to(login_path)
  end

  # Toda tela de configuração da web abre pelo app (sem erro e com título).
  # APPWEB_DUMP=dir grava as páginas (fixtures das capturas do app).
  it "abre as telas de configuração da web" do
    sala = within(tenant) { create(:area, site: site, name: "Sala") }
    dev = within(tenant) { create(:device, site: site, area: sala, name: "Teste Luminária", driver: "virtual") }
    pt = within(tenant) { create(:point, device: dev, site: site, name: "Luz", capability: "onoff") }
    auto = within(tenant) { site.automations.create!(name: "Teste Luz ao anoitecer") }
    cena = within(tenant) { site.scenes.create!(name: "Teste Noite", items: [ { "point_id" => pt.id, "command" => "off" } ]) }
    paths = {
      "configuracoes" => "/configuracoes", "sistema" => "/configuracoes/sistema", "saude" => "/configuracoes/saude",
      "seguranca" => "/configuracoes/seguranca", "pessoas" => "/configuracoes/pessoas", "backups" => "/configuracoes/backups",
      "aparencia" => "/configuracoes/aparencia", "rotulos" => "/configuracoes/rotulos",
      "acesso_remoto" => "/configuracoes/acesso-remoto", "ia" => "/configuracoes/ia", "logs" => "/configuracoes/logs",
      "conta" => "/configuracoes/conta", "paineis" => "/configuracoes/paineis", "aplicativos" => "/configuracoes/aplicativos",
      "local" => "/locais/#{site.id}", "integracoes" => "/locais/#{site.id}/integracoes",
      "integracao_nova" => "/locais/#{site.id}/integracoes/nova?tipo=shelly", "dispositivos" => "/locais/#{site.id}/dispositivos",
      "dispositivo" => "/dispositivos/#{dev.id}", "ponto" => "/pontos/#{pt.id}/editar", "area" => "/areas/#{sala.id}/editar",
      "regras" => "/locais/#{site.id}/regras", "automacao" => "/automacoes/#{auto.id}/editar", "automacao_json" => "/automacoes/#{auto.id}/json",
      "scripts" => "/locais/#{site.id}/scripts", "cenas" => "/locais/#{site.id}/cenas", "blueprints" => "/locais/#{site.id}/blueprints",
      "helpers" => "/locais/#{site.id}/helpers", "helper_novo" => "/locais/#{site.id}/helpers/novo?tipo=timer",
      "helper_presenca_simulada" => "/locais/#{site.id}/helpers/novo?tipo=presence_sim",
      "assistente" => "/locais/#{site.id}/assistente", "expor" => "/locais/#{site.id}/expor", "listas" => "/locais/#{site.id}/listas",
      "agenda" => "/locais/#{site.id}/agenda", "pacotes" => "/locais/#{site.id}/pacotes", "ferramentas" => "/locais/#{site.id}/ferramentas",
      "prontos" => "/locais/#{site.id}/paineis/prontos", "busca" => "/busca?q=luz",
      "avisos_preferencias" => "/notificacoes/preferencias", "cena" => "/cenas/#{cena.id}/editar"
    }
    dir = ENV["APPWEB_DUMP"].presence
    FileUtils.mkdir_p(dir) if dir
    paths.each do |name, path|
      screen(path)
      expect(response).to have_http_status(:ok), path
      expect(response.parsed_body.dig("meta", "status")).to eq(200), "#{path}: #{response.parsed_body.dig('meta', 'status')}"
      expect(page["title"]).to be_present, path
      File.write("#{dir}/#{name}.json", JSON.pretty_generate(response.parsed_body)) if dir
    end
  end

  # issues#391: o botão-barra (Ss::MorphButtonComponent(variant: :bar)) do backup e do atualizar vira submit com
  # morph: "bar", os textos do fim e o rótulo limpo (sem o "Pronto"/"Não deu certo" de dentro do botão). O form segue
  # com a confirmação e o hidden tag. APPWEB_DUMP grava sistema_atualizar.json (com versão nova e o supervisor).
  it "botão-barra do backup e do atualizar: submit com morph bar, done e failed, rótulo limpo" do
    screen("/configuracoes/backups")
    sub = all_blocks.find { |b| b["t"] == "submit" && b["morph"] }
    expect(sub).to include("s" => I18n.t("resto.backup.now"), "morph" => "bar", "done" => "Pronto", "failed" => "Não deu certo", "icon" => "download")
    expect(sub["s"]).not_to include("Pronto")

    old = ENV.values_at("SUPERVISOR_URL", "SUPERVISOR_TOKEN", "IMAGE")
    ENV["SUPERVISOR_URL"], ENV["SUPERVISOR_TOKEN"], ENV["IMAGE"] = "http://supervisor:8099", "x" * 40, "ghcr.io/minhasuite/minha-automacao:v1.0.0"
    Rails.cache.delete(Updates::CACHE_KEY)
    stub_request(:get, "https://api.github.com/repos/minhasuite/minha-automacao/releases/latest")
      .to_return(status: 200, body: { tag_name: "v1.1.0", name: "1.1", body: "Novidades", html_url: "https://x", published_at: "2026-11-01T10:00:00Z" }.to_json)
    screen("/configuracoes/sistema")
    dir = ENV["APPWEB_DUMP"].presence
    File.write("#{dir}/sistema_atualizar.json", JSON.pretty_generate(response.parsed_body)) if dir
    form = all_blocks.find { |b| b["t"] == "form" && b["action"] == "/configuracoes/sistema/atualizar" }
    expect(form).to include("method" => "post", "hidden" => [ [ "tag", "v1.1.0" ] ])
    expect(form["confirm"]).to include("v1.1.0")
    sub = []
    walk(form["c"]) { |b| sub << b if b["t"] == "submit" }
    expect(sub.sole).to include("s" => "Atualizar agora", "morph" => "bar", "done" => "Atualização iniciada", "failed" => "Não deu certo")

    # A recusa do supervisor volta com 422 (o app termina em ✗) e o aviso em tom de erro.
    stub_request(:post, "http://supervisor:8099/system/update").to_return(status: 409, body: { error: "Já há uma atualização em andamento." }.to_json)
    submit("/configuracoes/sistema/atualizar", [ [ "tag", "v1.1.0" ] ])
    expect(response.parsed_body.dig("meta", "status")).to eq(422)
    expect(page["flash"]).to include(a_hash_including("tone" => "danger", "text" => "Já há uma atualização em andamento."))
  ensure
    ENV["SUPERVISOR_URL"], ENV["SUPERVISOR_TOKEN"], ENV["IMAGE"] = old
  end

  # issues#117: a aba Matter nos estados que o app desenha (bloco qr, código com copiar, ligar/desligar).
  # APPWEB_DUMP grava cada estado como fixture (ponte_matter_<estado>.json).
  it "ponte Matter: desligada, aguardando pareamento, pareada e sem supervisor" do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    base = "http://supervisor:8099"
    path = "/locais/#{site.id}/pontes/matter"
    within(tenant) do
      d = create(:device, site: site, name: "Teste Sala", driver: "virtual")
      create(:point, device: d, site: site, name: "Luz da sala", capability: "onoff")
    end
    dir = ENV["APPWEB_DUMP"].presence
    FileUtils.mkdir_p(dir) if dir
    dump = lambda do |name|
      screen(path)
      expect(response.parsed_body.dig("meta", "status")).to eq(200)
      File.write("#{dir}/ponte_matter_#{name}.json", JSON.pretty_generate(response.parsed_body)) if dir
      all_blocks
    end
    old = ENV.values_at("SUPERVISOR_URL", "SUPERVISOR_TOKEN")
    ENV["SUPERVISOR_URL"] = base
    ENV["SUPERVISOR_TOKEN"] = "x" * 40
    stub_request(:get, "#{base}/system/matter-bridge").to_return(body: { data: { manual: false, state: nil } }.to_json)
    off = dump.("desligada")
    expect(off).to include(a_hash_including("t" => "form", "method" => "post"), a_hash_including("t" => "submit", "s" => "Ligar a ponte"))
    expect(off.none? { |b| b["t"] == "qr" }).to be(true)

    stub_request(:get, "#{base}/system/matter-bridge").to_return(body: { data: { manual: false, state: "running" } }.to_json)
    Bridges.report_status!(Bridges::MatterBridge, tenant, { qr: "MT:Y.K90AFN00KA0648G00", manual: "34970112332", commissioned: false })
    waiting = dump.("aguardando")
    expect(waiting).to include(a_hash_including("t" => "qr", "s" => "MT:Y.K90AFN00KA0648G00"), a_hash_including("t" => "code", "s" => "3497-011-2332"),
                               a_hash_including("t" => "badge", "s" => "Esperando pareamento"), a_hash_including("t" => "submit", "s" => "Desligar a ponte"))

    Bridges.report_status!(Bridges::MatterBridge, tenant, { qr: "MT:Y.K90AFN00KA0648G00", manual: "34970112332", commissioned: true, fabrics: 2 })
    expect(dump.("pareada")).to include(a_hash_including("t" => "badge", "s" => "Pareada · 2 app(s)"))

    ENV["SUPERVISOR_URL"] = nil
    expect(dump.("sem_supervisor").none? { |b| b["t"] == "submit" && b["s"].to_s.start_with?("Ligar") }).to be(true)
  ensure
    ENV["SUPERVISOR_URL"], ENV["SUPERVISOR_TOKEN"] = old
  end

  # issues#306: a situação do nome na Alexa chega ao app pela mesma aba Matter (sem código Flutter).
  it "ponte Matter: situação da renomeação na Alexa por ponto" do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    ok, falhou = within(tenant) do
      d = create(:device, site: site, name: "Teste Sala", driver: "virtual")
      [ "Luz da sala", "Abajur" ].map do |n|
        BridgeExposure.create!(site: site, point: create(:point, device: d, site: site, name: n, capability: "onoff"), bridge: "matter", name: n)
      end
    end
    ok.update_column(:alexa_name, { "status" => "ok", "sent" => "Luz da sala" })
    falhou.update_column(:alexa_name, { "status" => "manual", "reason" => "no_account" })
    screen("/locais/#{site.id}/pontes/matter")
    expect(response.parsed_body.dig("meta", "status")).to eq(200)
    texts = all_blocks.map { |b| b["s"].to_s + Array(b["runs"]).sum("") { |r| r["s"].to_s } } # selo (s) e nota (para com runs)
    expect(texts).to include("Nome atualizado na Alexa")
    expect(texts).to include(a_string_including("Não deu para renomear na Alexa: renomeie no app Alexa", "Nenhuma conta Alexa ligada"))
  end

  # issues#118: a ponte com sugeridos marcados (?sugerir=1), um ponto já na skill da Alexa e o botão de
  # copiar com a confirmação. APPWEB_DUMP grava a fixture ponte_matter_sugestoes.json.
  it "ponte Matter: marcar sugeridos, selo e aviso da skill e copiar com confirmação" do
    within(tenant) do
      d = create(:device, site: site, name: "Teste Sala", driver: "virtual")
      create(:point, device: d, site: site, name: "Luz da sala", capability: "onoff")
      create(:point, device: d, site: site, name: "Abajur", capability: "onoff", alexa_exposed: true, alexa_name: "Luz de leitura")
    end
    screen("/locais/#{site.id}/pontes/matter?sugerir=1")
    expect(response.parsed_body.dig("meta", "status")).to eq(200)
    if (dir = ENV["APPWEB_DUMP"].presence)
      FileUtils.mkdir_p(dir)
      File.write("#{dir}/ponte_matter_sugestoes.json", JSON.pretty_generate(response.parsed_body))
    end
    blocks = all_blocks
    texts = blocks.flat_map { |b| [ b["s"], *Array(b["runs"]).map { |r| r["s"] } ] }.compact.join(" ")
    expect(blocks).to include(a_hash_including("t" => "link", "s" => "Marcar sugeridos", "href" => "/locais/#{site.id}/pontes/matter?sugerir=1"),
                              a_hash_including("t" => "badge", "s" => "Já na Alexa (skill)"),
                              a_hash_including("t" => "form", "action" => "/locais/#{site.id}/pontes/matter/copiar-da-alexa",
                                                              "confirm" => "1 ponto será exposto na ponte, com o nome falado da skill."),
                              a_hash_including("t" => "submit", "s" => "Copiar da skill da Alexa"))
    expect(texts).to include("aparece duas vezes na Alexa", "1 sugerido marcado")
    checks = blocks.select { |b| b["t"] == "field" && b["kind"] == "checkbox" && b["name"].to_s.end_with?("[exposed]") }
    expect(checks.map { |c| c["checked"] }).to contain_exactly(true, false)
  end
end
