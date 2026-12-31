require "rails_helper"

# Câmera ao vivo na TV (minha-automacao-app#39): os campos novos do "Avisar" vêm do plugin, então o editor de blocos
# da web e o do app (AppScreen, a mesma página em blocos) mostram os dois sem tela própria.
RSpec.describe "Avisar: campos da câmera na TV nos editores" do
  let(:user) { create(:user, role: "owner") }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let!(:cam) { within(tenant) { create(:point, site: site, device: create(:device, site: site, name: "DVR"), key: "cam.portao", name: "Portão", capability: "stream") } }
  let!(:automation) do
    within(tenant) do
      Automation.create!(site: site, name: "Campainha", mode: "single").tap do |a|
        a.update!(draft: { "triggers" => [ { "type" => "manual" } ], "actions" => [ { "type" => "notify", "title" => "Campainha", "channels" => [ "in_app" ] } ] })
      end
    end
  end

  def page = response.parsed_body.dig("data", "page")
  def walk(blocks, &) = blocks.each { |b| yield b; walk(Array(b["c"]), &); Array(b["rows"]).flatten.each { |c| walk(Array(c), &) } if b["rows"] }
  def fields = [].tap { |out| walk(page["blocks"] + page["actions"].to_a) { |b| out << b if b["t"] == "field" } }

  it "web: o bloco mostra a câmera da TV (com as câmeras do local) e o tempo aberta, e grava os dois" do
    post("/entrar", params: { email: user.email, password: "12345678" })
    get "/automacoes/#{automation.id}/editar?b=actions.0"
    expect(response.body).to include("Na TV, abrir a câmera ao vivo", "Tempo aberta (s, de 10 a 120; padrão 30)", 'name="block[tv_camera]"', 'name="block[tv_camera_s]"')
    expect(response.body).to include("DVR: Portão")
    patch "/automacoes/#{automation.id}/rascunho", params: { op: "update", target: "actions.0", block: { title: "Campainha", channels: [ "in_app" ], tv_camera: cam.id, tv_camera_s: "45" } }
    expect(within(tenant) { automation.reload.draft["actions"].first }).to include("tv_camera" => cam.id, "tv_camera_s" => 45)
    patch "/automacoes/#{automation.id}/rascunho", params: { op: "update", target: "actions.0", block: { title: "Campainha", channels: [ "in_app" ], tv_camera: cam.id, tv_camera_s: "121" } }
    get "/automacoes/#{automation.id}/editar?b=actions.0"
    expect(response.body).to include("o tempo da câmera na TV vai de 10 a 120 s.")
  end

  it "app (AppScreen): os mesmos dois campos chegam como blocos" do
    get "/api/v1/screen", params: { path: "/automacoes/#{automation.id}/editar?b=actions.0" }, headers: auth_headers(user)
    expect(response).to have_http_status(:ok)
    names = fields.pluck("name")
    expect(names).to include("block[tv_camera]", "block[tv_camera_s]")
    camera = fields.find { |f| f["name"] == "block[tv_camera]" }
    expect(camera["kind"]).to eq("select")
    expect(camera.to_s).to include("Portão")
  end
end
