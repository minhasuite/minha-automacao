require "rails_helper"

# Integração "Minha Eva" no web (minhasuite/issues#322): o formulário do código, o erro numa mensagem só e a
# regra de quem liga e desliga (dono e administrador; técnico não). WebMock na Eva.
RSpec.describe "Minha Eva na web" do
  let(:user) { create(:user) }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let(:eva) { "https://eva.minhasuite.com" }

  def sign_in(u = user) = post("/entrar", params: { email: u.email, password: "12345678" })

  before { allow(SafeHttp).to receive(:lookup).and_return([ "93.184.216.34" ]) }

  it "dono: formulário com o código, recusado mostra a mensagem, aceito liga e vira canal" do
    sign_in
    get "/locais/#{site.id}/integracoes/nova", params: { tipo: "eva" }
    expect(response.body).to include("Código da Minha Eva", "Produtos ligados", 'name="integration[codigo]"')

    stub_request(:post, "#{eva}/api/v1/instalacoes").to_return(status: 422, body: { error: { code: "codigo_invalido" } }.to_json)
    post "/locais/#{site.id}/integracoes", params: { tipo: "eva", integration: { codigo: "ABC234" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include("Código inválido ou vencido. Gere outro na Minha Eva.", 'value="ABC234"')

    stub_request(:post, "#{eva}/api/v1/instalacoes").to_return(status: 201, body: { data: { chave: "eva_SEGREDO", conta: SecureRandom.uuid } }.to_json)
    post "/locais/#{site.id}/integracoes", params: { tipo: "eva", integration: { codigo: "ABC234" } }
    expect(response).to redirect_to("/locais/#{site.id}/integracoes")
    follow_redirect!
    expect(response.body).to include("Minha Eva ligada")
    expect(response.body).not_to include("eva_SEGREDO")
    i = within(tenant) { site.integrations.find_by!(driver: "eva") }

    get "/integracoes/#{i.id}/conectar"
    expect(response.body).to include("Ligada à Minha Eva em", 'name="integration[codigo]"')
    expect(response.body).not_to include("eva_SEGREDO")

    delete "/integracoes/#{i.id}"
    expect(within(tenant) { Integration.exists?(i.id) }).to be(false)
    expect(a_request(:any, /eva\.minhasuite\.com.*(eventos|desligar)/)).not_to have_been_made
  end

  it "técnico do local não vê no catálogo, não liga, não reconfigura nem remove; outras integrações seguem liberadas" do
    tec = create(:user, tenant: tenant, role: "member")
    within(tenant) { create(:site_membership, site: site, user: tec, role: "technician") }
    i = within(tenant) { site.integrations.create!(driver: "eva", name: "Minha Eva", poll_s: 0, credentials: { chave: "eva_x", conta: "c" }.to_json) }
    sign_in(tec)

    get "/locais/#{site.id}/integracoes"
    expect(response.body).to include("Telegram")
    expect(response.body).not_to include("tipo=eva")
    expect(response.body).not_to include("/integracoes/#{i.id}/conectar")

    get "/locais/#{site.id}/integracoes/nova", params: { tipo: "eva" }
    expect(response).to have_http_status(:redirect)
    post "/locais/#{site.id}/integracoes", params: { tipo: "eva", integration: { codigo: "ABC234" } }
    expect(a_request(:post, "#{eva}/api/v1/instalacoes")).not_to have_been_made
    post "/integracoes/#{i.id}/conectar", params: { integration: { codigo: "ABC234" } }
    expect(a_request(:post, "#{eva}/api/v1/instalacoes")).not_to have_been_made
    delete "/integracoes/#{i.id}"
    expect(within(tenant) { Integration.exists?(i.id) }).to be(true)

    get "/locais/#{site.id}/integracoes/nova", params: { tipo: "ntfy" }
    expect(response).to have_http_status(:ok)
  end
end
