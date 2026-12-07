require "rails_helper"

# Exportar como kit (issues#162) na web (Pacotes do local) e na API
# (`GET /api/v1/sites/:site_id/kit/export`): técnico ou dono; chave com `read`.
RSpec.describe "Pacotes: exportar como kit" do
  let(:user) { create(:user, role: "owner") }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa do Lago") } }
  let!(:lamp) { within(tenant) { create(:point, site: site, device: create(:device, site: site, name: "Sala"), name: "Luz", capability: "onoff", value: false) } }
  let!(:scene) { within(tenant) { site.scenes.create!(name: "Sair", items: [ { "point_id" => lamp.id, "command" => "off" } ]) } }
  let!(:script) do
    within(tenant) do
      site.scripts.create!(name: "Apagar", draft: { "actions" => [ { "type" => "scene", "scene" => scene.id } ] }).tap { |s| s.publish!(s.draft) }
    end
  end
  let(:technician) { create(:user, tenant: tenant, role: "member").tap { |u| within(tenant) { create(:site_membership, site: site, user: u, role: "technician") } } }
  let(:resident) { create(:user, tenant: tenant, role: "member").tap { |u| within(tenant) { create(:site_membership, site: site, user: u, role: "resident") } } }

  def sign_in(u = user) = post("/entrar", params: { email: u.email, password: "12345678" })

  describe "web" do
    it "mostra o botão ao lado do Importar, escolhe, mostra o que vai junto e baixa o .json pelo slug do local" do
      sign_in(technician)
      get "/locais/#{site.id}/pacotes"
      expect(response.body).to include("Exportar como kit", "/locais/#{site.id}/pacotes/exportar")

      get "/locais/#{site.id}/pacotes/exportar"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("O que vai no kit", "casa-do-lago.json", "Apagar", "Sair", "Papéis (1)", "Baixar kit")

      get "/locais/#{site.id}/pacotes/exportar", params: { sent: "1", types: %w[script], ids: { "script" => [ script.id ] } }
      expect(response.body).to include("Vão junto (outro item usa)")
      # Tipo desmarcado: os registros dele ficam esmaecidos; o tipo marcado, não.
      expect(response.body).to include('ss-chips mt-3 opacity-50" role="group" aria-label="Cenas do kit"')
      expect(response.body).to include('ss-chips mt-3" role="group" aria-label="Scripts do kit"')

      get "/locais/#{site.id}/pacotes/exportar/baixar", params: { sent: "1", types: %w[script], ids: { "script" => [ script.id ] } }
      expect(response).to have_http_status(:ok)
      expect(response.headers["Content-Disposition"]).to include("casa-do-lago.json")
      kit = JSON.parse(response.body)
      expect(kit["items"].pluck("type")).to eq(%w[scene script])
      expect(response.body).not_to include(lamp.id, scene.id, script.id)
    end

    it "barra o kit grande com a mensagem e não baixa" do
      sign_in
      stub_const("Packages::MAX_ITEMS", 1)
      get "/locais/#{site.id}/pacotes/exportar/baixar", params: { sent: "1", types: %w[script scene] }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("O kit ficou com 2 itens e o importador aceita até 1. Escolha menos.")
    end

    it "morador não vê o botão nem abre a exportação" do
      sign_in(resident)
      get "/locais/#{site.id}/pacotes"
      expect(response.body).not_to include("Exportar como kit")
      get "/locais/#{site.id}/pacotes/exportar"
      expect(response).to have_http_status(:forbidden).or have_http_status(:redirect)
      expect(response.body).not_to include("O que vai no kit")
    end

    it "local vazio mostra o estado vazio" do
      other = within(tenant) { create(:site, name: "Vazio") }
      sign_in
      get "/locais/#{other.id}/pacotes/exportar"
      expect(response.body).to include("Nada para exportar")
    end
  end

  describe "API" do
    let(:path) { "/api/v1/sites/#{site.id}/kit/export" }

    it "técnico recebe o kit, com filtro de tipos e ids e o que entrou junto" do
      get path, headers: auth_headers(technician)
      expect(response).to have_http_status(:ok)
      data = response.parsed_body["data"]
      expect(data["kit"]["items"].pluck("type")).to eq(%w[scene script]) # a cena (usada) antes do script
      expect(data["added"]).to eq([])
      expect(data["fields"].pluck("kind")).to eq(%w[point])

      get path, params: { ids: { "script" => [ script.id ] } }, headers: auth_headers(technician)
      data = response.parsed_body["data"]
      expect(data["added"]).to eq([ { "type" => "scene", "key" => "sair", "name" => "Sair" } ])
      web = within(tenant) { Packages::KitExport.call(site, ids: { "script" => [ script.id ] }).kit }
      expect(data["kit"]).to eq(JSON.parse(web.to_json)) # o mesmo serviço da web
    end

    it "morador recebe 403, outra instalação 404, kit grande 422" do
      get path, headers: auth_headers(resident)
      expect(response).to have_http_status(:not_found) # só morador em todo lugar = modo cliente (ClientMode): a API fecha com 404

      within(tenant) { create(:site_membership, site: create(:site), user: resident, role: "technician") } # técnico noutro local: sai do modo cliente
      get path, headers: auth_headers(resident)
      expect(response).to have_http_status(:forbidden)

      stranger = create(:user, role: "owner")
      get path, headers: auth_headers(stranger)
      expect(response).to have_http_status(:not_found)

      stub_const("Packages::MAX_ITEMS", 1)
      get path, headers: auth_headers(user)
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body.dig("error", "message")).to include("importador aceita até 1")
    end

    it "chave de integração precisa de read e do local" do
      key = ->(scopes, sites) { { "X-Api-Key" => within(tenant) { ServiceApiKey.issue(user, name: "k", scopes: scopes, site_ids: sites).last } } }
      get path, headers: key.(%w[read], [ site.id ])
      expect(response).to have_http_status(:ok)
      other = within(tenant) { create(:site) }
      get path, headers: key.(%w[read], [ other.id ])
      expect(response).to have_http_status(:not_found)
      get path, headers: key.(%w[command], [ site.id ])
      expect(response).to have_http_status(:forbidden)
    end
  end
end
