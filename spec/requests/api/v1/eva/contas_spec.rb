require "rails_helper"

# GET /api/v1/eva/conta (minhasuite/issues#323): a Eva confere a chave de leitura da instalação, sem e-mail
# (minha-eva/docs/INTEGRACAO.md, seção 1). A chave é uma ServiceApiKey comum com `read` e os locais escolhidos.
RSpec.describe "API v1 · Minha Eva · conta", type: :request do
  let(:tenant) { create(:tenant) }
  let!(:owner) { create(:user, tenant: tenant, role: "owner") }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let!(:outro) { within(tenant) { create(:site, name: "Loja") } }
  let(:plain) { within(tenant) { ServiceApiKey.issue(owner, name: "Minha Eva", scopes: %w[read], site_ids: [ site.id ]) }.last }
  let(:headers) { { "X-Api-Key" => plain } }

  it "responde pela chave, ignora o e-mail, com a instalação e só os locais da chave" do
    get "/api/v1/eva/conta", params: { email: "outra@exemplo.com" }, headers: headers
    expect(response).to have_http_status(:ok)
    expect(data).to eq("existe" => true, "email_verified" => true, "vinculo" => "confirmado", "conta_id" => tenant.reload.eva_instalacao_id,
                       "nome" => tenant.name,
                       "empresas" => [ { "id" => site.id.to_s, "nome" => "Casa" } ])
  end

  it "sem chave, chave inválida ou revogada: 401" do
    get "/api/v1/eva/conta"
    expect(response).to have_http_status(:unauthorized)
    get "/api/v1/eva/conta", headers: { "X-Api-Key" => "svc_errada" }
    expect(response).to have_http_status(:unauthorized)
    key = plain
    within(tenant) { ServiceApiKey.find_by_token(key).revoke! }
    get "/api/v1/eva/conta", headers: { "X-Api-Key" => key }
    expect(response).to have_http_status(:unauthorized)
    expect(json.dig("error", "code")).to eq("unauthorized")
  end

  it "chave sem read: 403" do
    _, sem_read = within(tenant) { ServiceApiKey.issue(owner, name: "Só comando", scopes: %w[command], site_ids: [ site.id ]) }
    get "/api/v1/eva/conta", headers: { "X-Api-Key" => sem_read }
    expect(response).to have_http_status(:forbidden)
  end

  it "Bearer do app: 403" do
    get "/api/v1/eva/conta", headers: auth_headers(owner)
    expect(response).to have_http_status(:forbidden)
    expect(json.dig("error", "code")).to eq("forbidden")
  end
end
