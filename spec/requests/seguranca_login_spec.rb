require "rails_helper"

# Revisão de segurança, parte 1 (docs/seguranca.md): rodada de login e sessão. Cada `it` é um item do
# checklist (L1…L12) e serve de evidência. Os marcados "achado" falhavam antes da correção.
RSpec.describe "Segurança: login e sessão" do
  let(:owner) { create(:user, email: "dono@ex.com") }
  let(:memory) { ActiveSupport::Cache::MemoryStore.new }

  def sign_in(user = owner, password: "12345678") = post("/entrar", params: { email: user.email, password: password })
  def set_cookies = Array(response.headers["set-cookie"]).join("\n").split("\n")
  def cookie_line(name) = set_cookies.find { |c| c.start_with?("#{name}=") }
  def session_cookie_line = set_cookies.find { |c| c.match?(/\A_[a-z_]+_session=/) }
  def totp_now(secret) = Mfa::Totp.code(secret, Time.now.to_i / Mfa::Totp::STEP)

  def with_totp!(user)
    secret = Mfa::Totp.new_secret
    user.update!(otp_secret: secret, otp_enabled_at: Time.current)
    secret
  end

  describe "L1 enumeração de e-mail" do
    before { owner }

    it "web: e-mail inexistente, senha errada e conta desativada respondem igual (e o inexistente também paga o bcrypt)" do
      disabled = create(:user, tenant: owner.tenant, role: "member").tap(&:disable!)
      bodies = [ [ "ninguem@ex.com", "12345678" ], [ owner.email, "errada123" ], [ disabled.email, "12345678" ] ].map do |email, password|
        post "/entrar", params: { email: email, password: password }
        expect(response).to have_http_status(:unprocessable_content)
        response.body.gsub(/value="[^"]*"/, "")
      end
      expect(bodies.uniq.size).to eq(1)

      allow(BCrypt::Password).to receive(:create).and_call_original
      post "/entrar", params: { email: "ninguem@ex.com", password: "12345678" }
      expect(BCrypt::Password).to have_received(:create).once # achado L1 (baixo): sem isso, o tempo de resposta denunciava a conta
    end

    it "conta desativada também paga o bcrypt da senha (web e API), sem atalho de tempo" do
      disabled = create(:user, tenant: owner.tenant, role: "member").tap(&:disable!)
      checked = []
      allow_any_instance_of(User).to receive(:authenticate).and_wrap_original { |m, *a| checked << m.receiver.id; m.call(*a) } # rubocop:disable RSpec/AnyInstance
      post "/entrar", params: { email: disabled.email, password: "12345678" }
      expect(response).to have_http_status(:unprocessable_content)
      post "/api/v1/auth/login", params: { email: disabled.email, password: "12345678" }
      expect(response).to have_http_status(:unauthorized)
      expect(checked).to eq([ disabled.id, disabled.id ])
    end

    it "API: e-mail inexistente, senha errada e conta desativada dão o mesmo 401" do
      disabled = create(:user, tenant: owner.tenant, role: "member").tap(&:disable!)
      errors = [ [ "ninguem@ex.com", "12345678" ], [ owner.email, "errada123" ], [ disabled.email, "12345678" ] ].map do |email, password|
        post "/api/v1/auth/login", params: { email: email, password: password }
        expect(response).to have_http_status(:unauthorized)
        json["error"]
      end
      expect(errors.uniq.size).to eq(1)
    end

    it "esqueci a senha (web e API) responde igual para conta que existe e que não existe" do
      [ owner.email, "ninguem@ex.com" ].each do |email|
        post "/esqueci-a-senha", params: { email: email }
        expect(response).to redirect_to("/entrar")
        post "/api/v1/auth/password/forgot", params: { email: email }
        expect(json).to eq("data" => { "sent" => true })
      end
    end
  end

  describe "L2 força bruta" do
    it "web: o 11º login no minuto, do mesmo IP, é barrado" do
      store = Web::SessionsController.cache_store
      allow(store).to receive(:increment) { |key, amount = 1, **opts| memory.increment(key, amount, **opts) }
      10.times { post "/entrar", params: { email: owner.email, password: "errada123" } }
      expect(response).to have_http_status(:unprocessable_content)
      post "/entrar", params: { email: owner.email, password: "12345678" }
      expect(response).to redirect_to("/entrar")
      expect(flash[:alert]).to eq(I18n.t("flash.too_many"))
    end

    it "API: o 6º login no minuto, do mesmo IP, leva 429 (Rack::Attack)" do
      freeze_time # janela fixa de 1 min: sem isso, os 6 pedidos podem cair em dois minutos e o contador zera
      previous = Rack::Attack.cache.store
      Rack::Attack.cache.store = memory
      5.times { post "/api/v1/auth/login", params: { email: owner.email, password: "errada123" } }
      expect(response).to have_http_status(:unauthorized)
      post "/api/v1/auth/login", params: { email: owner.email, password: "12345678" }
      expect(response).to have_http_status(:too_many_requests)
      expect(json.dig("error", "code")).to eq("rate_limited")
    ensure
      Rack::Attack.cache.store = previous
    end
  end

  describe "L3 cadastro aberto (achado S1, crítico)" do
    before { owner }

    it "com a instalação já em uso, ninguém de fora cria outra instalação pela web" do
      get "/entrar"
      expect(response.body).not_to include("/criar-conta")
      get "/criar-conta"
      expect(response).to redirect_to("/entrar")
      expect { post "/criar-conta", params: { name: "Intrusa", email: "intrusa@ex.com", password: "12345678" } }.not_to change(Tenant, :count)
      expect(response).to redirect_to("/entrar")
      expect(flash[:alert]).to eq(I18n.t("flash.signup_closed"))
    end

    it "nem pela API" do
      expect { post "/api/v1/auth/signup", params: { name: "Intrusa", email: "intrusa@ex.com", password: "12345678" } }.not_to change(User, :count)
      expect(response).to have_http_status(:forbidden)
      expect(json.dig("error", "code")).to eq("signup_closed")
    end

    it "nem entrando com um Google sem conta e sem convite (web e API)" do
      google_login_on!
      expect { post "/entrar/google", params: { credential: google_id_token(email: "intrusa@ex.com") } }.not_to change(Tenant, :count)
      expect(response).to redirect_to("/entrar")
      expect(flash[:alert]).to eq(I18n.t("flash.signup_closed"))
      expect { post "/api/v1/auth/google", params: { id_token: google_id_token(email: "intrusa@ex.com") } }.not_to change(User, :count)
      expect(response).to have_http_status(:forbidden)
      expect(json.dig("error", "code")).to eq("signup_closed")
    end

    it "com convite válido o Google ainda cria a conta, na instalação do convite" do
      google_login_on!
      _invite, token = within(owner.tenant) { Invite.generate!(created_by: owner) }
      expect { post "/api/v1/auth/google", params: { id_token: google_id_token(email: "convidada@ex.com"), invite_token: token } }.not_to change(Tenant, :count)
      expect(response).to have_http_status(:created)
      expect(User.find_by(email: "convidada@ex.com").tenant).to eq(owner.tenant)
    end

    it "OPEN_SIGNUP=true reabre o cadastro (demonstração)" do
      open_signup!
      expect { post "/api/v1/auth/signup", params: { name: "Visita", email: "visita@ex.com", password: "12345678" } }.to change(Tenant, :count).by(1)
      expect(response).to have_http_status(:created)
    end
  end

  describe "L4 duas etapas não se contornam" do
    let!(:secret) { with_totp!(owner) }

    it "senha certa sem código não cria sessão (web) nem token (API)" do
      sign_in
      expect(response).to redirect_to("/entrar/codigo")
      get "/"
      expect(response).to redirect_to(%r{/entrar})
      expect { post "/api/v1/auth/login", params: { email: owner.email, password: "12345678" } }.not_to change(ApiToken, :count)
      expect(json.dig("error", "code")).to eq("mfa_required")
    end

    it "o Google também pede o código (web e API)" do
      google_login_on!
      post "/entrar/google", params: { credential: google_id_token(email: owner.email) }
      expect(response).to redirect_to("/entrar/codigo")
      get "/"
      expect(response).to redirect_to(%r{/entrar})
      expect { post "/api/v1/auth/google", params: { id_token: google_id_token(email: owner.email) } }.not_to change(ApiToken, :count)
      expect(json.dig("error", "code")).to eq("mfa_required")
    end

    it "o código pendente vence em 5 minutos e o refresh não vale como login" do
      sign_in
      travel 6.minutes do
        post "/entrar/codigo", params: { code: totp_now(secret) }
        expect(response).to redirect_to("/entrar")
      end
      post "/api/v1/auth/refresh", params: { refresh_token: "qualquer" }
      expect(response).to have_http_status(:unauthorized)
    end

    it "convite com o e-mail de quem tem duas etapas não entra na conta dela" do
      _invite, token = within(owner.tenant) { Invite.generate!(created_by: owner) }
      post "/convite/#{token}", params: { name: "Outra", email: owner.email, password: "12345678" }
      expect(response).to have_http_status(:unprocessable_content)
      get "/"
      expect(response).to redirect_to(%r{/entrar})
    end
  end

  describe "L5 passkey: desafio de uso único" do
    let(:key) { OpenSSL::PKey::EC.generate("prime256v1") }
    let(:rp) { "www.example.com" }
    let!(:passkey) { owner.passkeys.create!(name: "Teste", credential_id: "cred-seg", public_key: Passkeys.b64(key.public_to_der), sign_count: 0) }

    def assertion(challenge, origin: "http://#{rp}")
      cd = { type: "webauthn.get", challenge: challenge, origin: origin }.to_json
      ad = Digest::SHA256.digest(rp) + [ 0x05 ].pack("C") + [ 0 ].pack("N") # contador 0: passkey sincronizada
      { id: "cred-seg", clientDataJSON: Passkeys.b64(cd), authenticatorData: Passkeys.b64(ad), signature: Passkeys.b64(key.sign("SHA256", ad + Digest::SHA256.digest(cd))) }
    end

    it "web: a mesma resposta não entra duas vezes" do
      allow(Rails).to receive(:cache).and_return(memory)
      get "/entrar/passkey"
      signed = assertion(response.parsed_body["challenge"])
      post "/entrar/passkey", as: :json, params: signed
      expect(response.parsed_body["redirect"]).to eq("/")
      delete "/sair"
      post "/entrar/passkey", as: :json, params: signed
      expect(response).to have_http_status(:unauthorized)
    end

    it "API: o challenge_id não vale duas vezes" do
      allow(Rails).to receive(:cache).and_return(memory)
      allow(Passkeys).to receive(:android_origins).and_return([ "http://#{rp}" ])
      post "/api/v1/auth/passkey/options"
      id = data["challenge_id"]
      signed = assertion(data.dig("options", "challenge"))
      post "/api/v1/auth/passkey", params: { challenge_id: id, credential: { id: signed[:id], response: signed.except(:id) } }, as: :json
      expect(response).to have_http_status(:created)
      post "/api/v1/auth/passkey", params: { challenge_id: id, credential: { id: signed[:id], response: signed.except(:id) } }, as: :json
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "L6 desativar a pessoa derruba tudo" do
    it "sessão web, cookie lembrado, tokens do app e chave de integração" do
      member = create(:user, tenant: owner.tenant, role: "member")
      sign_in(member)
      expect(cookie_line("ma_remember")).to be_present
      headers = auth_headers(member)
      _token, _access, refresh = ApiToken.issue(member)
      site = within(owner.tenant) { create(:site) }
      _key, plain = ServiceApiKey.issue(member, name: "Teste", scopes: %w[read], site_ids: [ site.id ])

      member.disable!
      get "/"
      expect(response).to redirect_to(%r{/entrar})
      get "/api/v1/me", headers: headers
      expect(response).to have_http_status(:unauthorized)
      post "/api/v1/auth/refresh", params: { refresh_token: refresh }
      expect(response).to have_http_status(:unauthorized)
      get "/api/v1/sites", headers: { "X-Api-Key" => plain }
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "L7 trocar a senha derruba as outras sessões (achado S2, alto)" do
    it "pela web: os tokens do app caem; a sessão de quem trocou continua" do
      headers = auth_headers(owner)
      _token, _access, refresh = ApiToken.issue(owner)
      sign_in
      patch "/configuracoes/conta", params: { account: { name: owner.name, email: owner.email, current_password: "12345678", password: "nova-senha-1" } }
      expect(response).to redirect_to("/configuracoes/conta")
      get "/configuracoes/conta"
      expect(response).to have_http_status(:ok)
      get "/api/v1/me", headers: headers
      expect(response).to have_http_status(:unauthorized)
      post "/api/v1/auth/refresh", params: { refresh_token: refresh }
      expect(response).to have_http_status(:unauthorized)
    end

    it "pelo app: os outros tokens caem e o do aparelho que trocou continua" do
      other = auth_headers(owner)
      mine = auth_headers(owner)
      patch "/api/v1/me", params: { current_password: "12345678", password: "nova-senha-1" }, headers: mine
      expect(response).to have_http_status(:ok)
      get "/api/v1/me", headers: mine
      expect(response).to have_http_status(:ok)
      get "/api/v1/me", headers: other
      expect(response).to have_http_status(:unauthorized)
    end

    it "a sessão web de outro navegador e o cookie lembrado caem" do
      sign_in
      remembered = cookies["ma_remember"]
      owner.update!(password: "nova-senha-1")
      get "/"
      expect(response).to redirect_to(%r{/entrar})
      reset!
      cookies["ma_remember"] = remembered
      get "/"
      expect(response).to redirect_to(%r{/entrar})
    end

    it "redefinir pelo e-mail revoga os tokens e o link não vale de novo" do
      headers = auth_headers(owner)
      token = owner.generate_token_for(:password_recovery)
      post "/api/v1/auth/password/reset", params: { token: token, password: "nova-senha-1" }
      expect(response).to have_http_status(:ok)
      get "/api/v1/me", headers: headers
      expect(response).to have_http_status(:unauthorized)
      post "/api/v1/auth/password/reset", params: { token: token, password: "outra-senha-2" }
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "L8 convite" do
    let!(:token) { within(owner.tenant) { Invite.generate!(created_by: owner).last } }

    it "vale uma vez só" do
      post "/convite/#{token}", params: { name: "Ana", email: "ana@ex.com", password: "12345678" }
      expect(response).to redirect_to("/")
      delete "/sair"
      post "/convite/#{token}", params: { name: "Bia", email: "bia@ex.com", password: "12345678" }
      expect(response).to have_http_status(:not_found)
      expect(User.find_by(email: "bia@ex.com")).to be_nil
    end

    it "vence em 7 dias" do
      travel 7.days + 1.minute do
        get "/convite/#{token}"
        expect(response).to have_http_status(:not_found)
        post "/convite/#{token}", params: { name: "Ana", email: "ana@ex.com", password: "12345678" }
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  describe "L9 flags dos cookies (achado S3, médio)" do
    it "por http na rede de casa: HttpOnly e SameSite=Lax, sem Secure (o login continua funcionando)" do
      sign_in
      expect(response).to redirect_to("/")
      line = cookie_line("ma_remember")
      expect(line).to match(/httponly/i).and match(/samesite=lax/i)
      expect(line).not_to match(/;\s*secure/i)
      get "/configuracoes/conta"
      expect(response).to have_http_status(:ok)
    end

    it "por https (túnel): ma_remember e a sessão saem com Secure" do
      https!
      sign_in
      expect(cookie_line("ma_remember")).to match(/;\s*secure/i)
      expect(session_cookie_line).to match(/;\s*secure/i).and match(/httponly/i)
    end
  end

  describe "L10 CSRF nas telas de Segurança" do
    around do |ex|
      ActionController::Base.allow_forgery_protection = true
      ex.run
    ensure
      ActionController::Base.allow_forgery_protection = false
    end

    it "sem o token do formulário, nada muda" do
      ActionController::Base.allow_forgery_protection = false
      sign_in
      ActionController::Base.allow_forgery_protection = true
      with_totp!(owner)
      [ [ :post, "/configuracoes/seguranca/totp" ], [ :delete, "/configuracoes/seguranca/totp" ], [ :post, "/configuracoes/seguranca/recuperacao" ],
        [ :post, "/configuracoes/seguranca/passkeys" ], [ :post, "/configuracoes/seguranca/google" ], [ :delete, "/configuracoes/seguranca/google" ] ].each do |verb, path|
        send(verb, path, params: { code: "000000" })
        expect(response).to have_http_status(:unprocessable_content), "#{verb} #{path} → #{response.status}"
      end
      expect(owner.reload.otp_enabled_at).to be_present
    end
  end
end
