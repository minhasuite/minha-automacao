require "rails_helper"

# issues#360: carrossel com profundidade acima da lista de cenas. Só leva as cenas que o papel pode acionar, some na
# busca/rótulo e não vai para o app pela tela do servidor (o app tem a aba Cenas nativa).
RSpec.describe "Cenas: carrossel de acionar" do
  let(:owner) { create(:user) }
  let(:tenant) { owner.tenant }
  let!(:site) { within(tenant) { create(:site) } }
  let!(:device) { within(tenant) { create(:device, site: site, name: "Quadro") } }
  let!(:luz) { within(tenant) { create(:point, device: device, name: "Luz") } }
  let!(:portao) { within(tenant) { create(:point, device: device, name: "Portão", risk: "critical") } }
  let!(:chegada) { within(tenant) { site.scenes.create!(name: "Chegada", items: [ { "point_id" => luz.id, "command" => "on" } ]) } }
  let!(:saida) { within(tenant) { site.scenes.create!(name: "Saída", items: [ { "point_id" => portao.id, "command" => "on" } ]) } }

  def sign_in(u) = post("/entrar", params: { email: u.email, password: "12345678" })
  def carousel = Nokogiri::HTML(response.body).at_css("section.ss-carousel.ss-carousel--depth")
  def slides = carousel.css(".ss-carousel-slide [id^='scene-slide-']").map { |n| n["id"].delete_prefix("scene-slide-") }
  def list_ids = Nokogiri::HTML(response.body).css("li[id^='scene-']").map { |n| n["id"].delete_prefix("scene-") }

  it "dono: todas as cenas no carrossel, na ordem da lista, com o Acionar confirmado" do
    sign_in(owner)
    get "/locais/#{site.id}/cenas"
    expect(response).to have_http_status(:ok)
    expect(carousel["aria-label"]).to eq("Acionar uma cena")
    expect(slides).to eq([ chegada.id, saida.id ])
    expect(list_ids).to eq([ chegada.id, saida.id ])
    form = carousel.at_css("form[action='/cenas/#{chegada.id}/acionar']")
    expect(form).to be_present
    expect(form.to_html).to include("Acionar a cena Chegada?")
    expect(carousel.at_css(".ss-carousel-dots")).to be_present
  end

  it "operator: a cena crítica fica fora do carrossel e continua na lista" do
    op = create(:user, tenant: tenant, role: "member")
    within(tenant) { create(:site_membership, site: site, user: op, role: "operator") }
    sign_in(op)
    get "/locais/#{site.id}/cenas"
    expect(slides).to eq([ chegada.id ])
    expect(list_ids).to eq([ chegada.id, saida.id ])
    expect(carousel.at_css(".ss-carousel-foot")).to be_nil # uma cena só: sem indicador
  end

  it "sem cena que o papel aciona, não há carrossel" do
    guest = create(:user, tenant: tenant, role: "member")
    within(tenant) { create(:site_membership, site: site, user: guest, role: "guest") }
    within(tenant) { chegada.update!(items: [ { "point_id" => portao.id, "command" => "on" } ]) }
    sign_in(guest)
    get "/locais/#{site.id}/cenas"
    expect(response).to have_http_status(:ok)
    expect(carousel).to be_nil
    expect(list_ids).to eq([ chegada.id, saida.id ])
  end

  it "some com a busca e com o rótulo" do
    sign_in(owner)
    get "/locais/#{site.id}/cenas", params: { q: "Che" }
    expect(carousel).to be_nil
    expect(list_ids).to eq([ chegada.id ])
    get "/locais/#{site.id}/cenas", params: { rotulo: "qualquer" }
    expect(carousel).to be_nil
  end

  it "acima de 7 cenas, contador no lugar das bolinhas" do
    within(tenant) { 6.times { |i| site.scenes.create!(name: "Cena #{i}", items: [ { "point_id" => luz.id, "command" => "on" } ]) } }
    sign_in(owner)
    get "/locais/#{site.id}/cenas"
    expect(slides.size).to eq(8)
    expect(carousel.at_css(".ss-carousel-count").text).to eq("1/8")
    expect(carousel.at_css(".ss-carousel-dots")).to be_nil
  end

  it "local sem cenas: só o estado vazio" do
    within(tenant) { Scene.delete_all }
    sign_in(owner)
    get "/locais/#{site.id}/cenas"
    expect(carousel).to be_nil
    expect(response.body).to include("Nenhuma cena neste local.")
  end

  it "pela tela do servidor (app), o carrossel não vem" do
    get "/api/v1/screen", params: { path: "/locais/#{site.id}/cenas" }, headers: auth_headers(owner)
    expect(response).to have_http_status(:ok)
    json = response.parsed_body.to_json
    expect(json).to include("Chegada")
    expect(json).not_to include("Acionar uma cena")
    expect(json.scan("Acionar a cena Chegada?").size).to eq(1) # só o Acionar da lista
  end
end
