require "rails_helper"

# Seletor de abas que desliza (componentes-ui v1.96.0+, minhasuite/issues#347 e #366): o tema da revisão do painel
# saiu do .ss-seg montado à mão para o Ss::SegmentedComponent, que liga o ss-indicator; os andares da planta
# (scroll + tablist) seguem com a pílula no andar do aria-selected, que o floorplan#show troca.
RSpec.describe "Seletor que desliza" do
  let(:user) { create(:user) }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let(:dashboard) { within(tenant) { Dashboard.ensure_for(site).first } }

  before { post("/entrar", params: { email: user.email, password: "12345678" }) }

  def seg(label) = Nokogiri::HTML(response.body).at_css(%(.ss-seg[aria-label="#{label}"]))

  it "revisão do painel: o tema é o Ss::SegmentedComponent, com a pílula no tema aberto", :aggregate_failures do
    get "/paineis/#{dashboard.id}/revisar", params: { tema: "dark" }
    nav = seg("Tema da prévia")
    expect(nav).to be_present
    expect(nav["data-controller"].split).to include("ss-indicator")
    expect(nav["data-ss-indicator-key-value"]).to be_present # o deslize continua na página nova
    expect(nav["class"].split).to include("w-full", "sm:w-64")
    links = nav.css("> a")
    expect(links.map { |a| a.text.squish }).to eq(%w[Claro Escuro])
    expect(links.map { |a| Rack::Utils.parse_query(URI(a["href"]).query)["tema"] }).to eq(%w[light dark])
    expect(links.map { |a| a["aria-current"] }).to eq([ nil, "true" ])
    expect(links.map { |a| a.at_css("svg")&.[]("data-icon") }).to eq(%w[sun moon])
    expect(links.map { |a| a["class"] }).to all(be_nil) # sem classe solta no item
  end

  it "planta com dois andares: tablist com scroll, pílula no 1º andar e o floorplan troca pelo aria-selected", :aggregate_failures do
    patch "/paineis/#{dashboard.id}/rascunho", params: { op: "add_view", title: "Teste Planta" }
    v = within(tenant) { dashboard.reload.draft["views"].last["id"] }
    patch "/paineis/#{dashboard.id}/rascunho", params: { op: "add_section", view_id: v, title: "Teste" }
    s = within(tenant) { dashboard.reload.draft["views"].last["sections"].last["id"] }
    patch "/paineis/#{dashboard.id}/rascunho", params: { op: "add_widget", target: s, view_id: v,
                                                         widget: { type: "floorplan", layers: { "0" => { "title" => "Térreo" }, "1" => { "title" => "Superior" } } } }
    within(tenant) { dashboard.reload.publish! }
    view = within(tenant) { dashboard.reload.definition["views"].last["id"] }

    get "/paineis/#{dashboard.id}", params: { view: view }
    nav = seg("Andares")
    expect(nav["role"]).to eq("tablist")
    expect(nav["class"].split).to include("ss-seg", "is-scroll")
    expect(nav["data-controller"].split).to include("ss-indicator", "ss-scroll-current")
    tabs = nav.css("> button[role=tab]")
    expect(tabs.map { |b| b.text.squish }).to eq(%w[Térreo Superior])
    expect(tabs.map { |b| b["aria-selected"] }).to eq(%w[true false])
    expect(tabs.map { |b| b["data-action"] }).to all(eq("floorplan#show"))
  end
end
