require "rails_helper"

# Ar IR pela rede local (issues#414) na web (página do aparelho) e na API:
# transporte e conjunto com busca, gravar, tirar, estados e papéis.
RSpec.describe "Ar IR local: conjunto de códigos (web e API)" do
  let(:owner) { create(:user) }
  let(:tenant) { owner.tenant }
  let(:site) { within(tenant) { create(:site, name: "Casa") } }
  let(:hub) { within(tenant) { create(:device, site: site, name: "SKH | Controle Remoto", driver: "tuya_local", external_id: "hub1", address: { "host" => "10.0.0.9" }) } }
  let!(:remote) do
    within(tenant) { create(:point, device: hub, site: site, name: "Controle", capability: "remote", address: Tuya::Cloud.remote_points("category" => "wnykq").first["address"]) }
  end
  let(:ac) { within(tenant) { create(:device, site: site, name: "Ar Condicionado", driver: "tuya_cloud", external_id: "ac1", address: { "via" => "hub1" }) } }

  around { |ex| within(tenant) { ex.run } }

  before { Integrations.add_points(ac, "points" => Tuya::IrAc.points("infrared_ac", "ac1", "hub1")) }

  def sign_in(u = owner) = post("/entrar", params: { email: u.email, password: "12345678" })

  def member(role)
    create(:user, tenant: tenant, role: "member").tap { |u| SiteMembership.create!(site: site, user: u, role: role) if role }.then { |u| modo_completo!(u) }
  end

  describe "web" do
    it "mostra o transporte e a busca, grava o conjunto e tira" do
      sign_in
      get "/dispositivos/#{ac.id}"
      expect(response.body).to include("Controle pela rede local", "SKH | Controle Remoto · Controle", "Midea · MSY-12HRDN1 (1382)", "Midea · modelo não informado (1380)")
      expect(response.body).to include("Sem conjunto, o ar segue pelo projeto Tuya IoT")

      get "/dispositivos/#{ac.id}", params: { ir_q: "msy" }
      expect(response.body).to include("Midea · MSY-12HRDN1 (1382)")
      expect(response.body).not_to include("(1380)")

      patch "/dispositivos/#{ac.id}/ar-ir", params: { set_id: "1382", transport_id: remote.id }
      expect(response).to redirect_to("/dispositivos/#{ac.id}#ar-ir")
      expect(ac.reload.address).to include("ir_codes" => "1382", "ir_transport" => remote.id)
      follow_redirect!
      expect(response.body).to include("Conjunto gravado", "Tirar conjunto", "O estado aqui é o último comando mandado")

      delete "/dispositivos/#{ac.id}/ar-ir"
      expect(ac.reload.address).not_to include("ir_codes", "ir_transport")
    end

    it "estados: busca sem resultado, sem transporte no local, hub fora da rede e conjunto inválido como aviso" do
      sign_in
      get "/dispositivos/#{ac.id}", params: { ir_q: "samsung" }
      expect(response.body).to include("Nenhum conjunto para “samsung”")

      patch "/dispositivos/#{ac.id}/ar-ir", params: { set_id: "9999", transport_id: remote.id }
      expect(response).to have_http_status(:see_other)
      expect(flash[:alert]).to eq("Conjunto de códigos inválido ou fora da biblioteca.")

      IrClimate.assign!(ac, set_id: "1382", transport_id: remote.id)
      remote.report!(remote.value, quality: "unavailable")
      get "/dispositivos/#{ac.id}"
      expect(response.body).to include("SKH | Controle Remoto · Controle está fora da rede")

      remote.destroy!
      get "/dispositivos/#{ac.id}"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Nenhum hub IR neste local")
    end

    it "aparelho que não é ar IR não mostra a escolha" do
      sign_in
      get "/dispositivos/#{hub.id}"
      expect(response.body).not_to include("Controle pela rede local")
    end

    it "morador vê mas não grava; sem papel no local = 404" do
      sign_in(member("resident"))
      get "/dispositivos/#{ac.id}"
      expect(response.body).to include("Controle pela rede local")
      expect(response.body).not_to include("/ar-ir")
      patch "/dispositivos/#{ac.id}/ar-ir", params: { set_id: "1382", transport_id: remote.id }
      expect(response).to redirect_to(root_path).or have_http_status(:forbidden)
      expect(ac.reload.address).not_to include("ir_codes")

      sign_in(member(nil))
      patch "/dispositivos/#{ac.id}/ar-ir", params: { set_id: "1382", transport_id: remote.id }
      expect(response).to have_http_status(:not_found)
      expect(ac.reload.address).not_to include("ir_codes")

      sign_in(member("technician"))
      patch "/dispositivos/#{ac.id}/ar-ir", params: { set_id: "1382", transport_id: remote.id }
      expect(ac.reload.address).to include("ir_codes" => "1382")
    end
  end

  describe "API" do
    let(:url) { "/api/v1/devices/#{ac.id}/ir_climate" }

    it "lista e busca conjuntos com os transportes; grava e tira; o aparelho diz o conjunto" do
      get url, headers: auth_headers(owner)
      data = response.parsed_body["data"]
      expect(data).to include("local" => false, "set_id" => nil, "transports" => [ { "id" => remote.id, "label" => "SKH | Controle Remoto · Controle", "available" => true } ])
      expect(data["sets"].pluck("id")).to include("1380", "1382", "7386")

      get url, params: { q: "msy-12" }, headers: auth_headers(owner)
      expect(response.parsed_body.dig("data", "sets")).to eq([ { "id" => "1382", "manufacturer" => "Midea", "models" => [ "MSY-12HRDN1" ], "label" => "Midea · MSY-12HRDN1 (1382)" } ])

      put url, params: { set_id: "1382", transport_point_id: remote.id }, headers: auth_headers(owner), as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["data"]).to include("local" => true, "set_id" => "1382", "transport_point_id" => remote.id, "set_label" => "Midea · MSY-12HRDN1 (1382)")
      get "/api/v1/devices/#{ac.id}", headers: auth_headers(owner)
      expect(response.parsed_body.dig("data", "ir_climate")).to include("set_id" => "1382", "transport_point_id" => remote.id)

      put url, params: { set_id: "nada", transport_point_id: remote.id }, headers: auth_headers(owner), as: :json
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body.dig("error", "code")).to eq("invalid_ir_climate")

      delete url, headers: auth_headers(owner)
      expect(response.parsed_body["data"]).to include("local" => false)
      get "/api/v1/devices/#{ac.id}", headers: auth_headers(owner)
      expect(response.parsed_body.dig("data", "ir_climate")).to be_nil
    end

    it "morador lista mas não grava; outra instalação e aparelho que não é ar IR = 404" do
      resident = member("resident")
      get url, headers: auth_headers(resident)
      expect(response).to have_http_status(:ok)
      put url, params: { set_id: "1382", transport_point_id: remote.id }, headers: auth_headers(resident), as: :json
      expect(response).to have_http_status(:forbidden)
      delete url, headers: auth_headers(resident)
      expect(response).to have_http_status(:forbidden)

      get url, headers: auth_headers(create(:user))
      expect(response).to have_http_status(:not_found)
      get "/api/v1/devices/#{hub.id}/ir_climate", headers: auth_headers(owner)
      expect(response).to have_http_status(:not_found)
      expect(ac.reload.address).not_to include("ir_codes")
    end
  end
end
