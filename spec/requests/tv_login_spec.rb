require "rails_helper"

# Entrar na TV sem digitar (minha-automacao-app#35): start → approve (app ou /tv) → poll.
RSpec.describe "Entrar na TV com código ou QR" do
  let(:user) { create(:user) }
  let(:tenant) { user.tenant }

  def start!(name = "  TV   da sala  ")
    post "/api/v1/auth/tv/start", params: { device_name: name }
    data
  end

  def poll(code) = post("/api/v1/auth/tv/poll", params: { device_code: code })
  def approve(code, decision = "approve", headers: auth_headers(user)) = post("/api/v1/auth/tv/approve", params: { user_code: code, decision: decision }, headers: headers)

  def with_throttle
    previous = Rack::Attack.cache.store
    Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
    yield
  ensure
    Rack::Attack.cache.store = previous
  end

  describe "POST /auth/tv/start" do
    it "dá o código curto, o link com QR e o device_code, que vencem em 10 min; no banco só digests" do
      d = start!
      expect(response).to have_http_status(:created)
      expect(d["user_code"]).to match(/\A[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}\z/)
      expect(d).to include("expires_in" => 600, "interval" => 5, "device_name" => "TV da sala",
                           "verification_url" => "http://www.example.com/tv",
                           "verification_url_complete" => "http://www.example.com/tv?codigo=#{d['user_code']}")
      login = TvLogin.sole
      expect(login).to have_attributes(status: "pending", user_id: nil, device_name: "TV da sala")
      expect(login.expires_at).to be_within(5.seconds).of(10.minutes.from_now)
      expect(login.device_code_digest).to eq(Digest::SHA256.hexdigest(d["device_code"]))
      expect(login.user_code_digest).to eq(Digest::SHA256.hexdigest(d["user_code"].delete("-")))
      expect(TvLogin.where(device_code_digest: d["device_code"]).or(TvLogin.where(user_code_digest: [ d["user_code"], d["user_code"].delete("-") ]))).to be_empty
    end

    it "nome vazio vira TV; nome longo é cortado em 60; vencidos há mais de um dia somem" do
      old = TvLogin.start!("velha").first
      old.update_columns(expires_at: 2.days.ago) # rubocop:disable Rails/SkipsModelValidations
      start!("")
      expect(data["device_name"]).to eq("TV")
      start!("x" * 100)
      expect(data["device_name"].size).to eq(60)
      expect(TvLogin.exists?(old.id)).to be(false)
    end
  end

  describe "fluxo inteiro pelo app" do
    it "pendente, aprovado (tokens uma vez só), sessão em /me/sessions com o nome da TV e revogável" do
      d = start!
      poll(d["device_code"])
      expect(response).to have_http_status(:bad_request)
      expect(json.dig("error", "code")).to eq("authorization_pending")

      get "/api/v1/auth/tv/lookup", params: { user_code: d["user_code"].downcase.delete("-") }, headers: auth_headers(user)
      expect(data).to include("device_name" => "TV da sala")
      approve(d["user_code"].downcase)
      expect(response).to have_http_status(:ok)
      expect(data).to include("status" => "approved", "device_name" => "TV da sala")
      expect(TvLogin.sole).to have_attributes(user_id: user.id, status: "approved")

      post "/api/v1/auth/tv/poll", params: { device_code: d["device_code"], device_name: "outro nome" }
      expect(response).to have_http_status(:ok)
      expect(data).to include("token_type" => "Bearer")
      expect(data["user"]["id"]).to eq(user.id)
      expect(TvLogin.sole).to have_attributes(status: "used")
      access = data["access_token"]

      poll(d["device_code"])
      expect(response).to have_http_status(:gone)
      expect(json.dig("error", "code")).to eq("expired_token")

      get "/api/v1/me/sessions", headers: { "Authorization" => "Bearer #{access}" }
      tv = data.find { |s| s["device_name"] == "TV da sala" }
      expect(tv).to be_present
      expect(AuditEvent.where(user_id: user.id).count).to be >= 1

      delete "/api/v1/me/sessions/#{tv['id']}", headers: auth_headers(user)
      expect(response).to have_http_status(:no_content)
      get "/api/v1/me", headers: { "Authorization" => "Bearer #{access}" }
      expect(response).to have_http_status(:unauthorized)
    end

    it "dois polls ao mesmo tempo: o UPDATE condicional dá um token só" do
      d = start!
      approve(d["user_code"])
      login = TvLogin.sole
      expect(TvLogin.where(id: login.id, status: "approved", used_at: nil).update_all(status: "used", used_at: Time.current)).to eq(1) # rubocop:disable Rails/SkipsModelValidations
      expect { poll(d["device_code"]) }.not_to change(ApiToken, :count)
      expect(response).to have_http_status(:gone)
    end

    it "corrida entre a leitura e a troca: quem perde o UPDATE leva 410 sem token" do
      d = start!
      approve(d["user_code"])
      allow(TvLogin).to receive(:where).and_call_original
      allow(TvLogin).to receive(:where).with(hash_including(status: "approved", used_at: nil)).and_return(TvLogin.none)
      expect { poll(d["device_code"]) }.not_to change(ApiToken, :count)
      expect(response).to have_http_status(:gone)
    end

    it "recusado = 403 access_denied; vencido e desconhecido = 410" do
      d = start!
      approve(d["user_code"], "deny")
      expect(data["status"]).to eq("denied")
      poll(d["device_code"])
      expect(response).to have_http_status(:forbidden)
      expect(json.dig("error", "code")).to eq("access_denied")

      v = start!
      TvLogin.where(device_code_digest: TvLogin.digest(v["device_code"])).update_all(expires_at: 1.second.ago) # rubocop:disable Rails/SkipsModelValidations
      poll(v["device_code"])
      expect(response).to have_http_status(:gone)
      poll("nao-existe")
      expect(response).to have_http_status(:gone)
      poll("")
      expect(response).to have_http_status(:gone)
    end

    it "pessoa desativada entre o approve e o poll: 410 e nenhum token" do
      d = start!
      approve(d["user_code"])
      user.disable!
      expect { poll(d["device_code"]) }.not_to change(ApiToken.active, :count)
      expect(response).to have_http_status(:gone)
    end
  end

  describe "POST /auth/tv/approve" do
    it "sem login 401; com chave de integração 403" do
      d = start!
      approve(d["user_code"], headers: {})
      expect(response).to have_http_status(:unauthorized)
      key = within(tenant) { ServiceApiKey.issue(user, name: "k", scopes: %w[read command], site_ids: [ create(:site).id ]).last }
      approve(d["user_code"], headers: { "X-Api-Key" => key })
      expect(response).to have_http_status(:forbidden)
      get "/api/v1/auth/tv/lookup", params: { user_code: d["user_code"] }, headers: { "X-Api-Key" => key }
      expect(response).to have_http_status(:forbidden)
      expect(TvLogin.sole.status).to eq("pending")
    end

    it "inválido, vencido ou já decidido: o mesmo 422; lookup inválido também; decisão desconhecida 422" do
      d = start!
      approve("ZZZZ-ZZZZ")
      expect(response).to have_http_status(:unprocessable_content)
      message = json.dig("error", "message")
      approve(d["user_code"])
      approve(d["user_code"], "deny")
      expect(response).to have_http_status(:unprocessable_content)
      expect(json.dig("error", "message")).to eq(message)
      expect(TvLogin.sole.status).to eq("approved")

      v = start!
      TvLogin.where(user_code_digest: TvLogin.digest(v["user_code"].delete("-"))).update_all(expires_at: 1.second.ago) # rubocop:disable Rails/SkipsModelValidations
      approve(v["user_code"])
      expect(json.dig("error", "message")).to eq(message)
      approve(v["user_code"], "lookup")
      expect(response).to have_http_status(:unprocessable_content)
      get "/api/v1/auth/tv/lookup", params: { user_code: "ABC" }, headers: auth_headers(user)
      expect(json.dig("error", "code")).to eq("invalid_code")

      w = start!
      approve(w["user_code"], "lookup")
      expect(data).to include("device_name" => "TV da sala")
      approve(w["user_code"], "talvez")
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "grava só quem confirmou, mesmo com user_id no corpo" do
      other = create(:user)
      d = start!
      post "/api/v1/auth/tv/approve", params: { user_code: d["user_code"], decision: "approve", user_id: other.id }, headers: auth_headers(user)
      expect(TvLogin.sole.user_id).to eq(user.id)
    end
  end

  it "excluir a pessoa apaga os pedidos dela (has_many e FK cascade)" do
    d = start!
    approve(d["user_code"])
    expect { user.destroy! }.to change(TvLogin, :count).by(-1)
    login = TvLogin.start!("TV").first
    login.update_columns(user_id: create(:user).id) # rubocop:disable Rails/SkipsModelValidations
    expect { User.where(id: login.user_id).delete_all }.to change(TvLogin, :count).by(-1)
  end

  describe "Rack::Attack" do
    it "start: o 11º no minuto leva 429" do
      with_throttle do
        10.times { post "/api/v1/auth/tv/start" }
        expect(response).to have_http_status(:created)
        post "/api/v1/auth/tv/start"
        expect(response).to have_http_status(:too_many_requests)
        expect(response.body).to eq(Rack::Attack::RATE_LIMITED_BODY)
      end
    end

    it "poll: o 31º no minuto leva 429" do
      with_throttle do
        30.times { poll("x") }
        expect(response).to have_http_status(:gone)
        poll("x")
        expect(response).to have_http_status(:too_many_requests)
      end
    end

    it "approve, lookup e o POST de /tv somam 10 a cada 5 min" do
      with_throttle do
        headers = auth_headers(user)
        5.times { approve("ZZZZ-ZZZZ", headers: headers) }
        3.times { get "/api/v1/auth/tv/lookup", params: { user_code: "ZZZZZZZZ" }, headers: headers }
        2.times { post "/tv", params: { codigo: "ZZZZ-ZZZZ", decision: "approve" } }
        approve("ZZZZ-ZZZZ", headers: headers)
        expect(response).to have_http_status(:too_many_requests)
        travel 6.minutes do
          approve("ZZZZ-ZZZZ", headers: headers)
          expect(response).to have_http_status(:unprocessable_content)
        end
      end
    end
  end

  describe "tela /tv" do
    def sign_in(u = user) = post("/entrar", params: { email: u.email, password: "12345678" })

    it "sem login leva a /entrar e volta para /tv?codigo=" do
      user
      d = start!
      get "/tv", params: { codigo: d["user_code"] }
      expect(response).to redirect_to(%r{/entrar\?return_to=})
      post "/entrar", params: { email: user.email, password: "12345678", return_to: "/tv?codigo=#{d['user_code']}" }
      expect(response).to redirect_to("/tv?codigo=#{d['user_code']}")
    end

    it "GET mostra o nome da TV e os botões, mas não aprova nada; aprovar pelo POST" do
      d = start!
      sign_in
      get "/tv", params: { codigo: d["user_code"].downcase }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Entrar na TV TV da sala?", d["user_code"], "Recusar", 'method="post"', 'value="approve"')
      expect(TvLogin.sole.status).to eq("pending")

      post "/tv", params: { codigo: d["user_code"], decision: "approve" }
      expect(response).to redirect_to("/tv")
      follow_redirect!
      expect(response.body).to include("Pronto, a TV já entrou")
      expect(TvLogin.sole).to have_attributes(status: "approved", user_id: user.id)
      poll(d["device_code"])
      expect(response).to have_http_status(:ok)
    end

    it "recusar" do
      d = start!
      sign_in
      post "/tv", params: { codigo: d["user_code"], decision: "deny" }
      follow_redirect!
      expect(response.body).to include("Entrada recusada")
      expect(TvLogin.sole.status).to eq("denied")
    end

    it "sem código mostra o campo; código vencido ou errado dá o mesmo erro" do
      sign_in
      get "/tv"
      expect(response.body).to include("Código da TV", 'name="codigo"')
      d = start!
      TvLogin.update_all(expires_at: 1.second.ago) # rubocop:disable Rails/SkipsModelValidations
      get "/tv", params: { codigo: d["user_code"] }
      expect(response.body).to include(I18n.t("tv_logins.invalid"))
      post "/tv", params: { codigo: d["user_code"], decision: "approve" }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include(I18n.t("tv_logins.invalid"))
      get "/tv", params: { codigo: "ABCD-2345" }
      expect(response.body).to include(I18n.t("tv_logins.invalid"))
      expect(TvLogin.sole.status).to eq("pending")
    end

    it "modo cliente entra e aprova" do
      site = within(tenant) { create(:site) }
      resident = create(:user, tenant: tenant, role: "member")
      within(tenant) { SiteMembership.create!(site: site, user: resident, role: "resident") }
      expect(resident.reload.client_mode?).to be(true)
      d = start!
      sign_in(resident)
      get "/tv", params: { codigo: d["user_code"] }
      expect(response).to have_http_status(:ok)
      post "/tv", params: { codigo: d["user_code"], decision: "approve" }
      expect(TvLogin.sole.user_id).to eq(resident.id)
    end
  end
end
