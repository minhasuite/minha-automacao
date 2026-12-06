require "rails_helper"

# Revisão de segurança, parte 3 (docs/seguranca.md, item 3.6): servidor MCP (`POST /mcp`). O token é
# de uma pessoa num local; a ferramenta age com o papel atual dessa pessoa x risco do ponto e só no
# local do token. Cada `it` é um item M1…M4. Os pontos são virtuais.
RSpec.describe "Segurança: MCP" do
  let(:owner) { create(:user) }
  let(:tenant) { owner.tenant }
  let(:member) { create(:user, tenant: tenant, role: "member") }
  let!(:casa) { within(tenant) { create(:site, name: "Casa") } }
  let!(:loja) { within(tenant) { create(:site, name: "Loja") } }
  let!(:device) { within(tenant) { create(:device, site: casa, driver: "virtual", area: create(:area, site: casa, name: "Sala")) } }
  let!(:luz) { within(tenant) { create(:point, site: casa, device: device, name: "Luz", value: false, writable: true) } }
  let!(:fechadura) { within(tenant) { create(:point, site: casa, device: device, name: "Fechadura", value: false, writable: true, risk: "sensitive") } }
  let!(:portao) { within(tenant) { create(:point, site: casa, device: device, name: "Portão", value: false, writable: true, risk: "critical") } }
  let!(:vitrine) { within(tenant) { create(:point, site: loja, device: create(:device, site: loja, driver: "virtual"), name: "Vitrine", value: false, writable: true) } }
  let!(:membership) { within(tenant) { create(:site_membership, site: casa, user: member, role: "resident") } }

  def mcp_token(user = member, site = casa) = within(tenant) { ApiToken.mcp!(user, site, "Teste") }.last

  def mcp(token, method, params = {}, id: 1)
    post "/mcp", params: { jsonrpc: "2.0", id: id, method: method, params: params }.to_json,
                 headers: { "Authorization" => "Bearer #{token}", "CONTENT_TYPE" => "application/json" }
    response.parsed_body
  end

  def call_tool(token, name, args) = mcp(token, "tools/call", { name: name, arguments: args })
  def values = within(tenant) { [ luz, fechadura, portao, vitrine ].map { |p| p.reload.value } }

  it "M1 token revogado, de pessoa desativada, sem local ou de quem perdeu o papel dá 401" do
    token = mcp_token
    expect(mcp(token, "ping")).to include("result" => {})

    within(tenant) { membership.update!(expires_at: 1.minute.ago) }
    mcp(token, "ping")
    expect(response).to have_http_status(:unauthorized)
    within(tenant) { membership.update!(expires_at: nil) }
    expect(mcp(token, "ping")).to include("result" => {})
    within(tenant) { membership.destroy! }
    mcp(token, "ping")
    expect(response).to have_http_status(:unauthorized)

    within(tenant) { create(:site_membership, site: casa, user: member, role: "resident") }
    ApiToken.find_mcp(token).revoke!
    mcp(token, "ping")
    expect(response).to have_http_status(:unauthorized)

    token = mcp_token
    member.disable!
    mcp(token, "ping")
    expect(response).to have_http_status(:unauthorized)

    sem_local = within(tenant) { ApiToken.mcp!(owner, nil, "Sem local") }.last
    mcp(sem_local, "ping")
    expect(response).to have_http_status(:unauthorized)

    _t, app_access, = ApiToken.issue(owner)
    mcp(app_access, "ping")
    expect(response).to have_http_status(:unauthorized) # token do app não é token MCP
  end

  it "M2 cada ferramenta respeita papel x risco: crítico nunca, sensível só operator+" do
    token = mcp_token
    call_tool(token, "turn_on", { name: "portão" })
    call_tool(token, "turn_on", { name: "fechadura" })
    call_tool(token, "turn_on", { name: "luz" })
    expect(values).to eq([ true, true, false, false ]) # resident: normal e sensível sim; crítico não (nem para o dono)

    within(tenant) { SiteMembership.find_by(user: member, site: casa).update!(role: "guest") }
    within(tenant) { [ luz, fechadura ].each { |p| p.update!(value: false) } }
    call_tool(token, "turn_on", { name: "fechadura" })
    call_tool(token, "turn_on", { name: "luz" })
    expect(values).to eq([ true, false, false, false ]) # guest: só normal

    dono = mcp_token(owner)
    call_tool(dono, "turn_on", { name: "portão" })
    expect(values[2]).to be(false)
  end

  it "M3 não lê nem comanda ponto de outro local ou de outra instalação" do
    other = create(:user)
    fora = within(other.tenant) { create(:point, device: create(:device, driver: "virtual"), name: "Vitrine", value: false, writable: true) }
    token = mcp_token
    res = call_tool(token, "turn_on", { name: "vitrine" })
    expect(res.dig("result", "structuredContent", "points")).to eq([])
    expect(values[3]).to be(false)
    expect(within(other.tenant) { fora.reload.value }).to be(false)

    ctx = call_tool(token, "get_live_context", {}).dig("result", "content", 0, "text")
    expect(ctx).to include("Luz")
    expect(ctx).not_to include("Vitrine")
  end

  it "M4 corpo acima de 256 KB recusado" do
    token = mcp_token
    post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "ping", params: { x: "a" * 270_000 } }.to_json,
                 headers: { "Authorization" => "Bearer #{token}", "CONTENT_TYPE" => "application/json" }
    expect(response).to have_http_status(:payload_too_large)
  end
end
