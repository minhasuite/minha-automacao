require "rails_helper"

# issues#402: Access ID, Access Secret e região do projeto Tuya IoT no
# formulário da integração Tuya (opcionais, cifrados, o Secret nunca volta).
RSpec.describe "Tuya: projeto Tuya IoT do ar IR no formulário" do # rubocop:disable RSpec/DescribeClass
  let(:user) { create(:user) }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let(:secret) { "SEGREDO-do-projeto-0987" }
  let!(:integration) do
    within(tenant) do
      site.integrations.create!(driver: "tuya", name: "Smart Life", status: "ok", credentials: {
        "user_code" => "abc", "endpoint" => "https://apigw.tuyaus.com",
        "token" => { "t" => 1, "expire_time" => 7200, "access_token" => "AT", "refresh_token" => "RT" }
      }.to_json)
    end
  end

  before do
    post("/entrar", params: { email: user.email, password: "12345678" })
    stub_request(:post, /qrcode\/tokens/).to_return(body: { success: true, result: { qrcode: "QR1" } }.to_json)
  end

  it "campos opcionais na criação; trocar só o projeto não pede o QR; o Secret nunca volta à tela" do
    get "/locais/#{site.id}/integracoes/nova", params: { tipo: "tuya" }
    expect(response.body).to include("integration[access_id]", "integration[access_secret]", "integration[region]", "Américas (oeste)")

    expect do
      post "/integracoes/#{integration.id}/conectar", params: { integration: { user_code: "abc", access_id: " AID-1 ", access_secret: secret, region: "eu" } }
    end.to have_enqueued_job(SyncIntegrationJob)
    expect(response).to redirect_to("/integracoes/#{integration.id}/encontrados")
    expect(integration.reload.secrets).to include("access_id" => "AID-1", "access_secret" => secret, "region" => "eu", "user_code" => "abc")
    expect(integration.secrets.dig("token", "refresh_token")).to eq("RT") # o login por QR continua valendo
    raw = ActiveRecord::Base.connection.select_value(ActiveRecord::Base.sanitize_sql([ "SELECT credentials FROM integrations WHERE id = ?", integration.id ]))
    expect(raw).not_to include(secret) # cifrado no banco

    get "/integracoes/#{integration.id}/conectar"
    expect(response.body).not_to include(secret)
    expect(response.body).not_to include("AID-1")
    expect(response.body).to include("Projeto Tuya IoT guardado")

    # Secret em branco = mantém o guardado; região inválida é ignorada.
    post "/integracoes/#{integration.id}/conectar", params: { integration: { user_code: "abc", access_id: "AID-2", access_secret: "", region: "xx" } }
    expect(integration.reload.secrets).to include("access_id" => "AID-2", "access_secret" => secret, "region" => "eu")
    follow_redirect!
    expect(response.body).not_to include(secret)

    # Sem mexer no projeto, segue o QR como antes.
    post "/integracoes/#{integration.id}/conectar", params: { integration: { user_code: "abc" } }
    expect(response).to redirect_to("/integracoes/#{integration.id}/conectar")
  end
end
