require "rails_helper"

# issues#133: acesso técnico temporário na web (Configurações → Pessoas → pessoa) e na API própria
# (/api/v1/support_accesses). O prazo vale a cada pedido, sem job.
RSpec.describe "Acesso técnico temporário" do
  let(:owner) { create(:user, name: "Teste Dono", email: "dono@ex.com") }
  let(:tenant) { owner.tenant }
  let!(:casa) { within(tenant) { create(:site, name: "Casa") } }
  let!(:loja) { within(tenant) { create(:site, name: "Loja") } }
  let(:tecnico) { create(:user, tenant: tenant, role: "member", name: "Teste Técnico", email: "tec@ex.com") }

  def label(access) = within(tenant) { access.until_label }
  def sign_in(u) = post("/entrar", params: { email: u.email, password: "12345678" })
  def grant!(hours: 4, sites: [ casa ]) = within(tenant) { SupportAccesses.grant!(by: owner, user: tecnico, site_ids: sites.map(&:id), hours: hours) }

  describe "web" do
    it "o dono libera na página da pessoa, vê o selo e o aviso no topo, e encerra com confirmação de perigo" do
      sign_in(owner)
      get "/configuracoes/pessoas/#{tecnico.id}"
      expect(response.body).to include("Acesso técnico", "Liberar acesso técnico", "72 horas", "Até uma data")

      post "/configuracoes/pessoas/#{tecnico.id}/acesso-tecnico", params: { support: { duration: "1", site_ids: [ casa.id ] } }
      expect(response).to redirect_to("/configuracoes/pessoas/#{tecnico.id}")
      access = within(tenant) { SupportAccess.sole }
      expect(access.site_ids).to eq([ casa.id ])
      expect(within(tenant) { casa.role_for(tecnico) }).to eq("technician")

      get "/configuracoes/pessoas/#{tecnico.id}"
      html = Nokogiri::HTML(response.body)
      expect(response.body).to include("Acesso técnico até #{label(access)}", "Encerrar acesso agora", "Faltam 59 min")
      form = html.at_css("form[action='/configuracoes/pessoas/#{tecnico.id}/acesso-tecnico/#{access.id}']")
      expect(form["data-turbo-confirm"]).to be_present
      expect(form["data-turbo-confirm-tone"]).to eq("danger")
      expect(form["data-turbo-confirm-button"]).to eq("Encerrar")
      expect(html.at_css("[data-support-banner]").text).to include("Acesso técnico liberado para Teste Técnico até #{label(access)}")

      get "/configuracoes/pessoas"
      expect(response.body).to include("Acesso técnico até #{label(access)}")

      delete "/configuracoes/pessoas/#{tecnico.id}/acesso-tecnico/#{access.id}"
      expect(access.reload).to be_revoked
      get "/configuracoes/pessoas/#{tecnico.id}"
      expect(response.body).to include("Últimas liberações", "Encerrado por Teste Dono", "Liberar acesso técnico")
      expect(Nokogiri::HTML(response.body).at_css("[data-support-banner]")).to be_nil
    end

    it "data própria além de 30 dias dá erro na tela, sem liberar" do
      sign_in(owner)
      post "/configuracoes/pessoas/#{tecnico.id}/acesso-tecnico",
           params: { support: { duration: "until", until: 40.days.from_now.strftime("%Y-%m-%dT%H:%M"), site_ids: [ casa.id ] } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("A data do fim precisa cair em até 30 dias.")
      expect(within(tenant) { SupportAccess.count }).to eq(0)
    end

    it "administrador vê o card de acesso total com o atalho Trocar para membro; o administrador da instalação não libera" do
      admin = create(:user, tenant: tenant, role: "admin", email: "adm@ex.com")
      sign_in(owner)
      get "/configuracoes/pessoas/#{admin.id}"
      expect(response.body).to include("já tem acesso total", "Trocar para membro")

      reset!
      sign_in(admin)
      get "/configuracoes/pessoas/#{tecnico.id}"
      expect(response.body).to include("Só o dono libera")
      expect(response.body).not_to include("Liberar acesso técnico</")
      post "/configuracoes/pessoas/#{tecnico.id}/acesso-tecnico", params: { support: { duration: "1", site_ids: [ casa.id ] } }
      expect(within(tenant) { SupportAccess.count }).to eq(0)
    end

    it "o técnico vê o aviso do próprio prazo; vencido, o local dá 404 na hora" do
      access = grant!
      sign_in(tecnico)
      get "/locais/#{casa.id}"
      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML(response.body).at_css("[data-support-banner]").text).to include("Você tem acesso técnico até #{label(access)}")

      travel_to(access.expires_at + 1.second) do
        get "/locais/#{casa.id}"
        expect(response).to have_http_status(:not_found)
      end
    end

    it "encerrar: o pedido seguinte do técnico já dá 404" do
      access = grant!
      sign_in(tecnico)
      get "/locais/#{casa.id}"
      expect(response).to have_http_status(:ok)
      within(tenant) { SupportAccesses.revoke!(access, by: owner) }
      get "/locais/#{casa.id}"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "API" do
    it "com papel guest antes, vencida a liberação continua vendo o local como guest (e o outro some)" do
      within(tenant) { SiteMembership.create!(site: loja, user: tecnico, role: "guest") }
      access = grant!(sites: [ casa, loja ])
      expect(within(tenant) { [ casa.role_for(tecnico), loja.role_for(tecnico) ] }).to eq(%w[technician technician])
      travel_to(access.expires_at + 1.second) do
        headers = auth_headers(tecnico)
        get "/api/v1/sites/#{loja.id}", headers: headers
        expect(response).to have_http_status(:ok)
        expect(within(tenant) { loja.role_for(tecnico) }).to eq("guest")
        get "/api/v1/sites/#{casa.id}", headers: headers
        expect(response).to have_http_status(:not_found)
        get "/api/v1/sites", headers: headers
        expect(data.map { |s| s["name"] }).to eq([ "Loja" ])
      end
    end

    it "técnico com liberação vencida recebe 404 no local; dentro do prazo, entra" do
      access = grant!
      headers = auth_headers(tecnico)
      get "/api/v1/sites/#{casa.id}", headers: headers
      expect(response).to have_http_status(:ok)
      travel_to(access.expires_at + 1.second) do
        get "/api/v1/sites/#{casa.id}", headers: auth_headers(tecnico)
        expect(response).to have_http_status(:not_found)
      end
    end

    it "o dono lista, libera e encerra; o members não muda" do
      headers = auth_headers(owner)
      post "/api/v1/support_accesses", params: { user_id: tecnico.id, site_ids: [ casa.id, loja.id ], hours: 24 }, headers: headers, as: :json
      expect(response).to have_http_status(:created)
      expect(data).to include("status" => "active", "site_ids" => [ casa.id, loja.id ])
      expect(data["remaining_s"]).to be_within(5).of(24 * 3600)
      expect(data["user"]).to include("name" => "Teste Técnico")
      expect(data["granted_by"]).to include("name" => "Teste Dono")
      expect(data["sites"].map { |s| s["name"] }).to contain_exactly("Casa", "Loja")
      id = data["id"]

      get "/api/v1/support_accesses", params: { status: "active" }, headers: headers
      expect(data.map { |a| a["id"] }).to eq([ id ])

      get "/api/v1/sites/#{casa.id}/members", headers: headers
      expect(data).to eq([])

      delete "/api/v1/support_accesses/#{id}", headers: headers
      expect(data).to include("status" => "revoked")
      expect(data["revoked_by"]).to include("name" => "Teste Dono")
    end

    it "mesmas regras da web: data além de 30 dias e duração fora da lista dão 422" do
      headers = auth_headers(owner)
      post "/api/v1/support_accesses", params: { user_id: tecnico.id, site_ids: [ casa.id ], expires_at: 31.days.from_now.iso8601 }, headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_content)
      post "/api/v1/support_accesses", params: { user_id: tecnico.id, site_ids: [ casa.id ], hours: 100 }, headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_content)
      post "/api/v1/support_accesses", params: { user_id: tecnico.id, site_ids: [ casa.id ], expires_at: 2.days.from_now.iso8601 }, headers: headers, as: :json
      expect(response).to have_http_status(:created)
    end

    it "administrador e membro recebem 403; chave de integração não entra" do
      admin = create(:user, tenant: tenant, role: "admin")
      member = create(:user, tenant: tenant, role: "member")
      [ admin, member ].each do |u|
        get "/api/v1/support_accesses", headers: auth_headers(u)
        expect(response).to have_http_status(:forbidden)
        post "/api/v1/support_accesses", params: { user_id: tecnico.id, site_ids: [ casa.id ], hours: 1 }, headers: auth_headers(u), as: :json
        expect(response).to have_http_status(:forbidden)
      end
      _key, token = within(tenant) { ServiceApiKey.issue(owner, name: "Teste", site_ids: [ casa.id ], scopes: %w[read command write]) }
      get "/api/v1/support_accesses", headers: { "X-Api-Key" => token }
      expect(response).to have_http_status(:forbidden)
      expect(within(tenant) { SupportAccess.count }).to eq(0)
    end
  end
end
