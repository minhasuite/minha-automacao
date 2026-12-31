require "rails_helper"

# Editor de painel leve (issues#311): o GET /editar não traz formulário de widget nem a lista de pontos; o
# formulário de cada widget e o "adicionar widget" chegam por frame quando abrem; ajustes do painel e da visão na
# gaveta com abas; erro ao salvar o widget volta no frame dele com 422 e o que foi digitado.
RSpec.describe "Editor de painel leve" do
  let(:user) { create(:user) }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let!(:device) { within(tenant) { create(:device, site: site, name: "Teste Sala") } }
  let!(:lamp) { within(tenant) { create(:point, device: device, name: "Luz da sala", key: "teste.luz", value: true, reported_at: Time.current) } }
  let!(:other) { within(tenant) { create(:point, device: device, name: "Ponto sem widget", key: "teste.outro", value: true, reported_at: Time.current) } }
  let(:defn) do
    { "schema_version" => 1, "views" => [
      { "id" => "v", "title" => "Início", "sections" => [
        { "id" => "s1", "title" => "Um", "widgets" => [
          { "id" => "a", "type" => "tile", "bind" => lamp.id },
          { "id" => "b", "type" => "heading", "title" => "B" },
          { "id" => "st", "type" => "stack", "widgets" => [ { "id" => "c", "type" => "heading", "title" => "Dentro" } ] }
        ] },
        { "id" => "s2", "title" => "Dois", "widgets" => [] }
      ] },
      { "id" => "v2", "title" => "Outra", "sections" => [ { "id" => "s3", "title" => "Três", "widgets" => [ { "id" => "d", "type" => "tile", "bind" => lamp.id } ] } ] },
      { "id" => "v3", "title" => "Vazia", "sections" => [] }
    ] }
  end
  let!(:dashboard) { within(tenant) { site.dashboards.create!(name: "Teste", kind: "custom", definition: defn).tap { |d| d.publish!(defn) } } }

  before { post("/entrar", params: { email: user.email, password: "12345678" }) }

  def draft = within(tenant) { dashboard.reload.draft }
  def frame(id) = Nokogiri::HTML(response.body).at_css("turbo-frame##{id}")

  it "GET editar responde 200 sem formulário de widget nem a lista de pontos" do
    get "/paineis/#{dashboard.id}/editar"
    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)
    expect(html.css("input[name=op][value=update_widget], input[name=op][value=add_widget]")).to be_empty
    expect(html.css("select[name='widget[bind]'], select[name='widget[type]']")).to be_empty
    expect(response.body).not_to include("Ponto sem widget") # o select de pontos não vem
    # resumo de cada widget (o nome do ponto ligado) e os frames preguiçosos
    expect(response.body).to include("Luz da sala")
    expect(frame("dw-wf-a")["src"]).to eq("/paineis/#{dashboard.id}/w/a/ajustes?modo=editor")
    expect(frame("dw-wf-a")["loading"]).to eq("lazy")
    expect(frame("dw-wf-c")).to be_present # widget dentro da pilha
    expect(frame("dw-add-s1")["src"]).to include("/paineis/#{dashboard.id}/novo-widget?target=s1")
    expect(frame("dw-add-st")["src"]).to include("target=st") # "adicionar aqui" do container
    # só a visão aberta é resolvida: o widget da outra visão não está no layout ao vivo
    expect(html.css(".dw-ed-w[data-id=a]")).to be_present
    expect(html.css(".dw-ed-w[data-id=d]")).to be_empty
  end

  it "o frame do widget devolve o formulário com op update_widget, que salva na página toda" do
    get "/paineis/#{dashboard.id}/w/a/ajustes", params: { modo: "editor" }
    expect(response).to have_http_status(:ok)
    f = frame("dw-wf-a")
    expect(f.at_css("input[name=op]")["value"]).to eq("update_widget")
    expect(f.at_css("input[name=target]")["value"]).to eq("a")
    expect(f.at_css("form")["data-turbo-frame"]).to eq("_top")
    expect(f.at_css("input[name=back]")).to be_nil
    expect(response.body).to include("Ponto sem widget") # aqui sim a lista de pontos
  end

  it "a gaveta da edição na própria tela continua no frame dela" do
    get "/paineis/#{dashboard.id}/w/a/ajustes"
    expect(frame("dw-drawer-frame").at_css("input[name=back]")["value"]).to eq("painel")
  end

  it "o frame de adicionar devolve add_widget para a seção ou o container, e recusa outro alvo" do
    get "/paineis/#{dashboard.id}/novo-widget", params: { target: "s2", view_id: "v" }
    expect(response).to have_http_status(:ok)
    f = frame("dw-add-s2")
    expect(f.at_css("input[name=op]")["value"]).to eq("add_widget")
    expect(f.at_css("input[name=target]")["value"]).to eq("s2")

    get "/paineis/#{dashboard.id}/novo-widget", params: { target: "st", view_id: "v" }
    expect(frame("dw-add-st").at_css("input[name=op]")["value"]).to eq("add_widget")

    get "/paineis/#{dashboard.id}/novo-widget", params: { target: "b", view_id: "v" } # título não recebe widget
    expect(response).to have_http_status(:not_found)
  end

  it "?w= abre o widget certo já com o formulário a caminho, e salvar volta com ele aberto" do
    get "/paineis/#{dashboard.id}/editar", params: { view: "v", w: "b" }
    html = Nokogiri::HTML(response.body)
    expect(html.at_css("li#b > details").key?("open")).to be(true)
    expect(frame("dw-wf-b")["loading"]).to be_nil # eager: sem o atributo, carrega na hora
    expect(html.at_css("li#a > details").key?("open")).to be(false)

    patch "/paineis/#{dashboard.id}/rascunho", params: { op: "update_widget", target: "b", view_id: "v", widget: { type: "heading", title: "Novo título" } }
    expect(response).to redirect_to("/paineis/#{dashboard.id}/editar?view=v&w=b#b")
  end

  it "salvar com erro devolve 422 no frame do widget, com a mensagem e o que foi digitado" do
    patch "/paineis/#{dashboard.id}/rascunho", params: { op: "update_widget", target: "a", view_id: "v", widget: { type: "tile", label: "Digitado aqui" } },
                                               headers: { "Accept" => "text/vnd.turbo-stream.html, text/html" }
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.media_type).to eq("text/vnd.turbo-stream.html")
    expect(response.body).to include('target="dw-wf-a"', "Digitado aqui", I18n.t("dashboards.edl.save_failed"), "bind")
    expect(draft).to be_nil # nada foi gravado

    patch "/paineis/#{dashboard.id}/rascunho", params: { op: "add_widget", target: "s2", view_id: "v", widget: { type: "tile", label: "Novo" } },
                                               headers: { "Accept" => "text/vnd.turbo-stream.html, text/html" }
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include('target="dw-add-s2"', "Novo")

    # sem Turbo (e na edição na própria tela) segue o alert de hoje
    patch "/paineis/#{dashboard.id}/rascunho", params: { op: "update_widget", target: "a", view_id: "v", widget: { type: "tile" } }
    expect(response).to redirect_to(%r{/editar})
    expect(flash[:alert]).to include("bind")
  end

  it "ajustes do painel e da visão ficam na gaveta com as quatro abas e voltam na mesma aba" do
    get "/paineis/#{dashboard.id}/editar", params: { view: "v" }
    html = Nokogiri::HTML(response.body)
    drawer = html.at_css("dialog#dw-settings")
    expect(drawer["data-ss-drawer-open-value"]).to eq("false")
    expect(drawer.css("[role=tab]").map(&:text).map(&:strip)).to eq(%w[Painel Visão Aparência Versões])
    expect(drawer.at_css("input[name='dashboard[name]']")).to be_present
    expect(drawer.at_css("input[name=op][value=update_view]")).to be_present
    expect(drawer.css("input[name=op][value=theme]").size).to eq(2) # tema do painel e da visão
    expect(html.at_css("[data-ss-drawer-open=dw-settings]")).to be_present # botão "Ajustes" do cabeçalho

    patch "/paineis/#{dashboard.id}/rascunho", params: { op: "update_view", target: "v", view_id: "v", title: "Casa", ajustes: "visao" }
    expect(response).to redirect_to("/paineis/#{dashboard.id}/editar?ajustes=visao&view=v")
    get "/paineis/#{dashboard.id}/editar", params: { view: "v", ajustes: "visao" }
    drawer = Nokogiri::HTML(response.body).at_css("dialog#dw-settings")
    expect(drawer["data-ss-drawer-open-value"]).to eq("true")
    expect(drawer.at_css("[role=tab][aria-selected=true]").text.strip).to eq("Visão")

    patch "/paineis/#{dashboard.id}", params: { dashboard: { name: "Outro nome" }, ajustes: "painel", view_id: "v" }
    expect(response).to redirect_to("/paineis/#{dashboard.id}/editar?ajustes=painel&view=v")
  end

  it "cabeçalho com Publicar, desfazer/refazer e o menu Mais; ferramentas no menu de cada item" do
    get "/paineis/#{dashboard.id}/editar", params: { view: "v" }
    html = Nokogiri::HTML(response.body)
    more = html.at_css("details#dw-more")
    expect(more.text).to include(I18n.t("dashboards.here.open"), I18n.t("dashboards.cmp.title"), I18n.t("dashboards.ed.json"), I18n.t("dashboards.ed.duplicate"),
                                 I18n.t("dashboards.prefer"), I18n.t("dashboards.ed.delete"))
    expect(more.at_css("form[data-turbo-confirm-tone=danger][action='/paineis/#{dashboard.id}']")).to be_present
    expect(html.css("[data-dw-key=undo], [data-dw-key=redo]").size).to eq(2)
    # a coluna de botões soltos saiu: duplicar, preferir e excluir só existem dentro do menu
    %w[duplicar padrao].each { |a| expect(html.css("form[action$='/#{a}']").map { |f| f.ancestors("details#dw-more").any? }).to eq([ true ]) }
    tools = html.at_css("li#a details[data-dw-tools=widget]")
    expect(tools.at_css("summary")["aria-label"]).to eq(I18n.t("dashboards.edl.menu.actions", name: I18n.t("dashboards.edl.the_widget", name: "Luz da sala")))
    expect(tools.css("button").map(&:text).map(&:strip)).to include("Subir", "Descer", "Copiar", "Duplicar", "Remover")
    expect(tools.at_css("form[data-turbo-confirm-tone=danger]")).to be_present
    expect(html.at_css("[data-dw-section=s1] details[data-dw-tools=section] input#st-s1")).to be_present # nome da seção no menu dela
  end

  it "estados vazios: visão sem seção, seção vazia e painel sem visão" do
    get "/paineis/#{dashboard.id}/editar", params: { view: "v3" }
    expect(response.body).to include(I18n.t("dashboards.edl.no_sections"), "ns-title")
    get "/paineis/#{dashboard.id}/editar", params: { view: "v" }
    expect(Nokogiri::HTML(response.body).at_css("[data-dw-section=s2] .ss-empty-state")).to be_present

    # o Schema não deixa gravar painel sem visão; a tela ainda assim mostra o vazio certo
    allow_any_instance_of(Dashboard).to receive(:working_draft).and_return({ "schema_version" => 1, "views" => [] }) # rubocop:disable RSpec/AnyInstance
    get "/paineis/#{dashboard.id}/editar"
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(I18n.t("dashboards.edl.no_views"))
  end
end
