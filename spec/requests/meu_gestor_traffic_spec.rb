require "rails_helper"

# Meu Gestor · Movimento da loja (minhasuite/issues#325): técnico do local configura (não é só do Dono), a tela mostra a
# lista de lojas (ou o recado de cadastrar), os pontos com o aviso do movimento comum, e nunca a chave.
RSpec.describe "Meu Gestor · Movimento da loja na web" do
  let(:owner) { create(:user) }
  let(:tenant) { owner.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Loja") } }
  let(:camera) { within(tenant) { create(:device, site: site, name: "Câmera da porta") } }

  def sign_in(u) = post("/entrar", params: { email: u.email, password: "12345678" })

  def integration!(stores:)
    within(tenant) do
      site.integrations.create!(driver: "meu_gestor_traffic", name: "Meu Gestor · Movimento da loja", poll_s: 0,
                                settings: { "url" => "https://gestor.exemplo.com", "stores" => stores },
                                credentials: { "api_key" => "svc_chave_de_teste" }.to_json)
    end
  end

  it "técnico configura; lojas e pontos na tela, sem a chave; lista vazia pede para cadastrar a loja" do
    within(tenant) do
      create(:point, site: site, device: camera, name: "Linha", capability: "motion", address: { "onvif" => "line" })
      create(:point, site: site, device: camera, name: "Movimento", capability: "motion", address: { "onvif" => "motion" })
    end
    tech = create(:user, tenant: tenant, role: "admin")
    within(tenant) { SiteMembership.create!(site: site, user: tech, role: "technician") }
    sign_in(tech)
    get "/locais/#{site.id}/integracoes/nova", params: { tipo: "meu_gestor_traffic" }
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("https://meugestor.minhasuite.com", "integration[api_key]")

    i = integration!(stores: [ { "id" => "s1", "name" => "Loja Centro" } ])
    get "/integracoes/#{i.id}/conectar"
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Loja Centro", "Câmera da porta · Linha", I18n.t("meu_gestor_traffic.form.motion_warning"))
    expect(response.body).not_to include("svc_chave_de_teste")

    i.update!(settings: i.settings.merge("stores" => []))
    get "/integracoes/#{i.id}/conectar"
    expect(response.body).to include(I18n.t("meu_gestor_traffic.form.no_stores"))
  end
end
