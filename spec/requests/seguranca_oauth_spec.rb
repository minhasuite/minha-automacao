require "rails_helper"

RSpec::Matchers.define_negated_matcher :exclude, :include unless RSpec::Matchers.method_defined?(:exclude)

# Revisão de segurança, parte 3 (docs/seguranca.md, itens 3.1 a 3.3): account linking da Alexa e do
# Google Home (/oauth/autorizar, /oauth/token) e os endpoints que recebem o token deles
# (/alexa/smart_home, /google/smart_home). Cada `it` é um item O1…O9 do checklist. Nada sai para a
# rede: o HomeGraph não está configurado e o comando vai para aparelho virtual.
RSpec.describe "Segurança: OAuth da Alexa e do Google Home" do
  let(:owner) { create(:user) }
  let(:tenant) { owner.tenant }
  let(:redirect) { "https://layla.amazon.com/api/skill/link/M2X" }
  let!(:casa) { within(tenant) { create(:site, name: "Casa") } }
  let!(:loja) { within(tenant) { create(:site, name: "Loja") } }
  let!(:luz) { within(tenant) { create(:point, site: casa, device: create(:device, site: casa, driver: "virtual"), name: "Luz", value: false, writable: true, alexa_exposed: true, expose: { "google" => true }) } }
  let!(:portao) do
    within(tenant) do
      create(:point, site: casa, device: luz.device, name: "Portão", capability: "gate", value: "closed", options: %w[open closed], risk: "critical",
                     writable: true, alexa_exposed: true, alexa_risk_confirmed: true, expose: { "google" => true })
    end
  end
  let!(:escondido) { within(tenant) { create(:point, site: casa, device: luz.device, name: "Sirene", value: false, writable: true) } }
  let!(:luz_loja) { within(tenant) { create(:point, site: loja, device: create(:device, site: loja, driver: "virtual"), name: "Luz da loja", value: false, writable: true, alexa_exposed: true, expose: { "google" => true }) } }
  let!(:secret) { tenant.generate_alexa_client!(redirect) }
  let(:client_id) { tenant.reload.alexa_client_id }

  before { Onboarding.finish!(tenant) }

  def sign_in(user = owner) = post("/entrar", params: { email: user.email, password: "12345678" })
  def basic(id = client_id, pass = secret) = { "HTTP_AUTHORIZATION" => ActionController::HttpAuthentication::Basic.encode_credentials(id, pass) }

  def authorize!(site = casa, user = owner)
    sign_in(user)
    post "/oauth/autorizar", params: { client_id: client_id, redirect_uri: redirect, state: "s", response_type: "code", site_id: site.id }
    Rack::Utils.parse_query(URI(response.location).query)["code"]
  end

  def exchange(code, headers: basic) = post("/oauth/token", params: { grant_type: "authorization_code", code: code, redirect_uri: redirect }, headers: headers)

  def alexa_access(site = casa, user = owner)
    exchange(authorize!(site, user))
    json["access_token"]
  end

  def directive(token, namespace: "Alexa.PowerController", name: "TurnOn", endpoint: luz.id)
    d = { header: { namespace: namespace, name: name, payloadVersion: "3", messageId: "m1", correlationToken: "c1" },
          endpoint: { scope: { type: "BearerToken", token: token }, endpointId: endpoint, cookie: {} }, payload: {} }
    d = { header: d[:header].merge(namespace: "Alexa.Discovery", name: "Discover"), payload: { scope: { type: "BearerToken", token: token } } } if namespace == "Alexa.Discovery"
    post "/alexa/smart_home", params: { directive: d }.to_json, headers: { "CONTENT_TYPE" => "application/json" }
    json.dig("event", "payload", "type") || json.dig("event", "header", "name")
  end

  it "O1 redirect_uri só por igualdade exata com a lista do cliente" do
    sign_in
    [ "#{redirect}/", "#{redirect}x", "#{redirect}?a=1", redirect.upcase, "#{redirect}#f", "https://layla.amazon.com.mal.com/api/skill/link/M2X",
      "https://mal.com/?#{redirect}", "" ].each do |uri|
      get "/oauth/autorizar", params: { client_id: client_id, redirect_uri: uri, state: "s", response_type: "code" }
      expect(response).to have_http_status(:bad_request), uri
      post "/oauth/autorizar", params: { client_id: client_id, redirect_uri: uri, state: "s", site_id: casa.id }
      expect(response).to have_http_status(:bad_request), uri
    end
    get "/oauth/autorizar", params: { client_id: client_id, redirect_uri: redirect, state: "s", response_type: "token" }
    expect(response).to have_http_status(:bad_request) # só authorization code
  end

  it "O2 cliente de outra instalação é recusado na tela e na troca" do
    other = create(:user)
    other_secret = other.tenant.generate_alexa_client!(redirect)
    sign_in
    get "/oauth/autorizar", params: { client_id: other.tenant.reload.alexa_client_id, redirect_uri: redirect, state: "s", response_type: "code" }
    expect(response).to have_http_status(:bad_request)

    code = authorize!
    exchange(code, headers: basic(other.tenant.alexa_client_id, other_secret))
    expect(json).to eq("error" => "invalid_grant")
    expect(within(tenant) { ApiToken.where(client: "alexa").active.count }).to eq(0) # o código usado do lado errado morre
  end

  it "O3 código de uso único, vence em 5 min e só um de dois pedidos simultâneos ganha token" do
    code = authorize!
    travel 5.minutes + 1.second do
      exchange(code)
      expect(json).to eq("error" => "invalid_grant")
    end

    code = authorize!
    exchange(code)
    expect(json["access_token"]).to be_present
    exchange(code)
    expect(json).to eq("error" => "invalid_grant")

    # Corrida: o segundo pedido acha o código antes do primeiro marcar o uso.
    code = authorize!
    nested = nil
    allow(ApiToken).to receive(:claim_code!).and_wrap_original do |m, token|
      if nested.nil?
        nested = :running
        nested = ApiToken.redeem_code(code, redirect, client: "alexa")
      end
      m.call(token)
    end
    outer = ApiToken.redeem_code(code, redirect, client: "alexa")
    expect(nested).to be_a(Array)
    expect(outer).to be_nil
  end

  it "O4 client_secret conferido pelo digest em tempo constante" do
    allow(ActiveSupport::SecurityUtils).to receive(:secure_compare).and_call_original
    code = authorize!
    exchange(code, headers: basic(client_id, "#{secret}x"))
    expect(response).to have_http_status(:unauthorized)
    expect(ActiveSupport::SecurityUtils).to have_received(:secure_compare).with(ApiToken.digest(secret), ApiToken.digest("#{secret}x"))
    exchange(code, headers: {})
    expect(response).to have_http_status(:unauthorized) # sem segredo
    expect(tenant.alexa.keys).not_to include("secret") # só o digest fica guardado
  end

  it "O5 token da Alexa não vale na API do app, no /cable nem no Google; o do app não vale na Alexa" do
    access = alexa_access
    get "/api/v1/me", headers: { "Authorization" => "Bearer #{access}" }
    expect(response).to have_http_status(:unauthorized)
    expect(ApiToken.find_by_access(access)).to be_nil # o /cable autentica por aqui
    post "/google/smart_home", params: { requestId: "1", inputs: [ { intent: "action.devices.SYNC" } ] }.to_json,
                               headers: { "Authorization" => "Bearer #{access}", "CONTENT_TYPE" => "application/json" }
    expect(response).to have_http_status(:unauthorized)
    post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "ping" }.to_json, headers: { "Authorization" => "Bearer #{access}" }
    expect(response).to have_http_status(:unauthorized)

    _t, app_access, = ApiToken.issue(owner)
    expect(directive(app_access)).to eq("INVALID_AUTHORIZATION_CREDENTIAL")
    expect(ApiToken.find_alexa(authorize!)).to be_nil # código ainda não trocado também não
  end

  it "O6 o token só age no local do vínculo" do
    access = alexa_access(casa)
    expect(directive(access, endpoint: luz_loja.id)).to eq("NO_SUCH_ENDPOINT")
    expect(within(tenant) { luz_loja.reload.value }).to be(false)
    expect(directive(access)).to eq("Response")
    names = (directive(access, namespace: "Alexa.Discovery") && json.dig("event", "payload", "endpoints")).pluck("friendlyName")
    expect(names).to include("Luz").and(exclude("Luz da loja"))
  end

  it "O7 diretiva respeita alexa_exposed, a confirmação do crítico e o papel x risco" do
    access = alexa_access
    expect(directive(access, endpoint: escondido.id)).to eq("NO_SUCH_ENDPOINT")
    sirene = within(tenant) { create(:point, site: casa, device: luz.device, name: "Sirene crítica", value: false, writable: true, risk: "critical") }
    expect(within(tenant) { sirene.update(alexa_exposed: true) }).to be(false) # crítico só com alexa_risk_confirmed
    within(tenant) { sirene.update!(alexa_exposed: true, alexa_risk_confirmed: true) }

    member = create(:user, tenant: tenant, role: "member")
    within(tenant) { create(:site_membership, site: casa, user: member, role: "operator") }
    token = alexa_access(casa, member)
    expect(directive(token, endpoint: sirene.id)).to eq("INSUFFICIENT_PERMISSIONS") # crítico pede resident+
    expect(within(tenant) { sirene.reload.value }).to be(false)
    expect(directive(token)).to eq("Response") # normal passa
  end

  it "O8 vínculo desfeito, pessoa desativada ou sem papel param de funcionar" do
    member = create(:user, tenant: tenant, role: "member")
    membership = within(tenant) { create(:site_membership, site: casa, user: member, role: "resident") }
    token = alexa_access(casa, member)
    expect(directive(token)).to eq("Response")

    within(tenant) { membership.destroy! }
    expect(directive(token)).to eq("INVALID_AUTHORIZATION_CREDENTIAL")

    within(tenant) { create(:site_membership, site: casa, user: member, role: "resident") }
    expect(directive(token)).to eq("Response")
    member.disable!
    expect(directive(token)).to eq("INVALID_AUTHORIZATION_CREDENTIAL")

    access = alexa_access
    ApiToken.find_alexa(access).revoke! # desvincular
    expect(directive(access)).to eq("INVALID_AUTHORIZATION_CREDENTIAL")
  end

  describe "Google Home" do
    let(:project) { "casa-seg-teste" }
    let(:gredirect) { "https://oauth-redirect.googleusercontent.com/r/#{project}" }

    def google_client(site)
      within(tenant) do
        i = Integrations::GoogleHomePlugin.setup(site, ActionController::Parameters.new(project_id: project)).integration
        gsecret = i.plugin.panel_action(i, "secret", ActionController::Parameters.new).notice[/: (\S+)\z/, 1]
        [ i.reload.settings["client_id"], gsecret ]
      end
    end

    def google_code(gclient, site)
      sign_in
      post "/oauth/autorizar", params: { client_id: gclient, redirect_uri: gredirect, state: "s", response_type: "code", site_id: site.id }
      Rack::Utils.parse_query(URI(response.location).query)["code"]
    end

    def intent(token, name, payload = {})
      post "/google/smart_home", params: { requestId: "r", inputs: [ { intent: "action.devices.#{name}", payload: payload } ] }.to_json,
                                 headers: { "Authorization" => "Bearer #{token}", "CONTENT_TYPE" => "application/json" }
    end

    it "O9 cliente de um local: só autoriza aquele local, código de outro local não vale e o token só vê o local dele" do
      c_casa, s_casa = google_client(casa)
      c_loja, s_loja = google_client(loja)
      sign_in
      expect { post "/oauth/autorizar", params: { client_id: c_casa, redirect_uri: gredirect, state: "s", site_id: loja.id } }
        .not_to(change { ApiToken.count })
      expect(response).to have_http_status(:not_found)

      code_loja = google_code(c_loja, loja)
      post "/oauth/token", params: { grant_type: "authorization_code", code: code_loja, redirect_uri: gredirect, client_id: c_casa, client_secret: s_casa }
      expect(json).to eq("error" => "invalid_grant")

      code = google_code(c_casa, casa)
      post "/oauth/token", params: { grant_type: "authorization_code", code: code, redirect_uri: gredirect, client_id: c_casa, client_secret: s_casa }
      token, refresh = json.values_at("access_token", "refresh_token")
      post "/oauth/token", params: { grant_type: "refresh_token", refresh_token: refresh, client_id: c_loja, client_secret: s_loja }
      expect(json).to eq("error" => "invalid_grant") # refresh do cliente da casa no cliente da loja

      code = google_code(c_casa, casa)
      post "/oauth/token", params: { grant_type: "authorization_code", code: code, redirect_uri: gredirect, client_id: c_casa, client_secret: s_casa }
      token = json["access_token"]
      intent(token, "SYNC")
      expect(json.dig("payload", "devices").pluck("id")).to include(luz.id).and(exclude(luz_loja.id))
      intent(token, "EXECUTE", commands: [ { devices: [ { id: luz_loja.id } ], execution: [ { command: "action.devices.commands.OnOff", params: { on: true } } ] } ])
      expect(within(tenant) { luz_loja.reload.value }).to be(false)
      intent(token, "EXECUTE", commands: [ { devices: [ { id: portao.id } ], execution: [ { command: "action.devices.commands.OpenClose", params: { openPercent: 100 } } ] } ])
      expect(json.dig("payload", "commands", 0, "errorCode")).to eq("challengeNeeded") # crítico pede confirmação
      expect(within(tenant) { portao.reload.value }).to eq("closed")

      _t, app_access, = ApiToken.issue(owner)
      intent(app_access, "SYNC")
      expect(response).to have_http_status(:unauthorized)
      intent(token, "DISCONNECT")
      intent(token, "SYNC")
      expect(response).to have_http_status(:unauthorized)
    end
  end
end

RSpec.describe ApplicationCable::Connection, type: :channel do
  it "O5 /cable recusa o token da Alexa e aceita o do app" do
    user = create(:user)
    site = ActsAsTenant.with_tenant(user.tenant) { create(:site) }
    code = ActsAsTenant.with_tenant(user.tenant) { ApiToken.alexa_code!(user, site, "https://x.amazon.com/cb") }
    _t, alexa, = ApiToken.redeem_alexa_code(code, "https://x.amazon.com/cb")
    expect { connect "/cable", params: { access_token: alexa } }.to have_rejected_connection
    _t, app, = ApiToken.issue(user)
    connect "/cable", params: { access_token: app }
    expect(connection.current_user).to eq(user)
  end
end
