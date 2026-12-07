require "rails_helper"

# Revisão de segurança, parte 4 (docs/seguranca.md): túnel e acesso remoto, e as correções que a parte 1 deixou
# para cá. Cada `describe` é um item (R1…R6) e serve de evidência; os marcados "achado" falhavam antes.
RSpec.describe "Segurança: túnel, acesso remoto e sessão (parte 4)" do
  let(:owner) { create(:user, email: "dono@ex.com") }
  let(:member) { create(:user, tenant: owner.tenant, role: "member", email: "membro@ex.com") }
  let(:memory) { ActiveSupport::Cache::MemoryStore.new }
  let(:session_key) { Rails.application.config.session_options[:key] }

  def sign_in(user = owner, password: "12345678", **opts) = post("/entrar", params: { email: user.email, password: password }, **opts)
  def totp_now(secret, at = Time.now) = Mfa::Totp.code(secret, at.to_i / Mfa::Totp::STEP)

  def with_totp!(user)
    secret = Mfa::Totp.new_secret
    user.update!(otp_secret: secret, otp_enabled_at: Time.current)
    secret
  end

  def copy_cookies = { session_key => cookies[session_key], "ma_remember" => cookies["ma_remember"] }

  def active_sessions(user) = ActsAsTenant.without_tenant { WebSession.where(user_id: user.id).active.count }
  def all_sessions(user) = ActsAsTenant.without_tenant { WebSession.where(user_id: user.id).count }

  def restore!(saved)
    reset!
    saved.each { |k, v| cookies[k] = v if v }
  end

  describe "R1 IP real do cliente (achado P1-07)" do
    around do |ex|
      previous = Rack::Attack.cache.store
      Rack::Attack.cache.store = memory
      ex.run
    ensure
      Rack::Attack.cache.store = previous
    end

    def api_login(ip, forwarded = nil)
      headers = forwarded ? { "X-Forwarded-For" => forwarded } : {}
      post "/api/v1/auth/login", params: { email: owner.email, password: "errada123" }, headers: headers, env: { "REMOTE_ADDR" => ip }
    end

    it "pela LAN (192.168.x), X-Forwarded-For não troca o IP do contador nem o zera (Rack::Attack)" do
      5.times { |i| api_login("192.168.1.50", "203.0.113.#{i + 1}") }
      expect(response).to have_http_status(:unauthorized)
      api_login("192.168.1.50", "198.51.100.99")
      expect(response).to have_http_status(:too_many_requests)
      expect(json.dig("error", "code")).to eq("rate_limited")
    end

    it "pela LAN, o rate_limit da web também conta o IP da conexão" do
      store = Web::SessionsController.cache_store
      allow(store).to receive(:increment) { |key, amount = 1, **opts| memory.increment(key, amount, **opts) }
      10.times { |i| sign_in(owner, password: "errada123", headers: { "X-Forwarded-For" => "203.0.113.#{i + 1}" }, env: { "REMOTE_ADDR" => "10.0.0.7" }) }
      sign_in(owner, headers: { "X-Forwarded-For" => "198.51.100.1" }, env: { "REMOTE_ADDR" => "10.0.0.7" })
      expect(flash[:alert]).to eq(I18n.t("flash.too_many"))
    end

    it "vindo de um proxy confiável (rede do Docker), conta o IP do cabeçalho, e dois clientes têm contadores separados" do
      5.times { api_login("172.18.0.5", "203.0.113.7") }
      api_login("172.18.0.5", "203.0.113.7")
      expect(response).to have_http_status(:too_many_requests)
      api_login("172.18.0.5", "203.0.113.8")
      expect(response).to have_http_status(:unauthorized)
      api_login("127.0.0.1", "198.51.100.4")
      expect(response).to have_http_status(:unauthorized)
    end

    it "o padrão é loopback + 172.16.0.0/12, e TRUSTED_PROXIES troca a lista" do
      proxies = Rails.application.config.action_dispatch.trusted_proxies
      expect(proxies.any? { |p| p.include?("172.31.255.1") }).to be(true)
      expect(proxies.any? { |p| p.include?("127.0.0.1") }).to be(true)
      expect(proxies.none? { |p| p.include?("192.168.1.1") || p.include?("10.1.2.3") }).to be(true)
      get "/entrar", headers: { "X-Forwarded-For" => "203.0.113.9" }, env: { "REMOTE_ADDR" => "10.0.0.7" }
      expect(request.remote_ip).to eq("10.0.0.7")
      get "/entrar", headers: { "X-Forwarded-For" => "203.0.113.9" }, env: { "REMOTE_ADDR" => "172.18.0.5" }
      expect(request.remote_ip).to eq("203.0.113.9")
    end

    it "TRUSTED_PROXIES vazio (como no .env.example) cai no padrão, e uma lista troca o padrão" do
      [ nil, "", "  " ].each do |value|
        proxies = TrustedProxyHeaders.parse(value)
        expect(proxies.any? { |p| p.include?("172.18.0.5") }).to be(true)
        expect(proxies.any? { |p| p.include?("127.0.0.1") }).to be(true)
      end
      proxies = TrustedProxyHeaders.parse("10.0.0.0/8, 192.168.0.0/16")
      expect(proxies.any? { |p| p.include?("10.1.2.3") }).to be(true)
      expect(proxies.none? { |p| p.include?("172.18.0.5") }).to be(true)
    end
  end

  describe "R2 sessão web no servidor (achados P1-01 e P1-02)" do
    it "cookie copiado antes do Sair volta ao login (sessão e ma_remember)" do
      sign_in
      saved = copy_cookies
      expect(saved.values).to all(be_present)
      delete "/sair"
      restore!(saved)
      get "/configuracoes/conta"
      expect(response).to redirect_to(%r{/entrar})
      restore!(saved.slice("ma_remember"))
      get "/configuracoes/conta"
      expect(response).to redirect_to(%r{/entrar})
    end

    it "Sair derruba só este navegador: o outro aparelho segue" do
      tablet = open_session
      tablet.post "/entrar", params: { email: owner.email, password: "12345678" }
      sign_in
      delete "/sair"
      tablet.get "/configuracoes/conta"
      expect(tablet.response).to have_http_status(:ok)
    end

    it "desativar e reativar não devolve o navegador antigo" do
      sign_in(member)
      saved = copy_cookies
      member.disable!
      member.update!(disabled_at: nil)
      restore!(saved)
      get "/configuracoes/conta"
      expect(response).to redirect_to(%r{/entrar})
      expect(active_sessions(member)).to eq(0)
    end

    it "trocar a senha revoga todas as sessões web; quem trocou entra de novo na hora" do
      other = open_session
      other.post "/entrar", params: { email: owner.email, password: "12345678" }
      sign_in
      patch "/configuracoes/conta", params: { account: { name: owner.name, email: owner.email, current_password: "12345678", password: "nova-senha-1" } }
      get "/configuracoes/conta"
      expect(response).to have_http_status(:ok)
      other.get "/configuracoes/conta"
      expect(other.response.location).to include("/entrar")
      expect(active_sessions(owner)).to eq(1)
    end

    # Login de antes da atualização: o sign_in! antigo gravava a sessão e o ma_remember sem o token.
    def legacy_login!(user)
      fp = user.password_digest.to_s.last(10)
      allow_any_instance_of(ApplicationController).to receive(:start_web_session!) do |ctrl, u| # rubocop:disable RSpec/AnyInstance
        ctrl.send(:reset_session)
        ctrl.session[:user_id] = u.id
        ctrl.session[:pwd] = fp
        ctrl.send(:cookies).encrypted[:ma_remember] = { value: { "u" => u.id, "p" => fp }, expires: 30.days, httponly: true }
      end
      sign_in(user)
      expect(all_sessions(user)).to eq(0)
      allow_any_instance_of(ApplicationController).to receive(:start_web_session!).and_call_original # rubocop:disable RSpec/AnyInstance
    end

    it "cookie antigo sem a marca entra uma vez e passa a ter registro (ninguém é deslogado na atualização)" do
      legacy_login!(owner)
      saved = copy_cookies
      expect { get "/configuracoes/conta" }.to change { all_sessions(owner) }.by(1)
      expect(response).to have_http_status(:ok)
      get "/configuracoes/conta"
      expect(response).to have_http_status(:ok)
      restore!(copy_cookies.slice("ma_remember")) # o lembrado foi regravado com o mesmo registro
      get "/configuracoes/conta"
      expect(response).to have_http_status(:ok)
      expect(all_sessions(owner)).to eq(1)

      restore!(saved.slice("ma_remember")) # o lembrado antigo, copiado antes: ainda na janela de transição
      expect { get "/configuracoes/conta" }.to change { all_sessions(owner) }.by(1)
      expect(response).to have_http_status(:ok)
      delete "/sair"
      expect(active_sessions(owner)).to eq(1)
    end

    it "fora da janela de transição, cookie sem a marca não entra" do
      legacy_login!(owner)
      within(owner.tenant) { WebSession.create!(user: owner, token_digest: "x", last_seen_at: 40.days.ago, created_at: 40.days.ago) }
      get "/configuracoes/conta"
      expect(response).to redirect_to(%r{/entrar})
    end

    it "o token do app e o AppScreen não mudam com o Sair da web" do
      headers = auth_headers(owner)
      sign_in
      delete "/sair"
      get "/api/v1/me", headers: headers
      expect(response).to have_http_status(:ok)
      get "/api/v1/screen", params: { path: "/configuracoes/conta" }, headers: headers
      expect(response).to have_http_status(:ok)
    end

    it "zerar os dados derruba os outros navegadores e mantém quem zerou; a exportação não leva o token" do
      other = open_session
      other.post "/entrar", params: { email: owner.email, password: "12345678" }
      sign_in
      post "/configuracoes/zerar", params: { confirm: "ZERAR" }
      get "/configuracoes/conta"
      expect(response).to have_http_status(:ok)
      other.get "/configuracoes/conta"
      expect(other.response.location).to include("/entrar")
      exported = Accounts::ExportData.call(owner.tenant, owner)[:web_sessions]
      expect(exported).not_to be_empty
      expect(exported.first.keys).not_to include("token_digest")
    end
  end

  describe "R3 código do 2FA com limite por pessoa (achado P1-03)" do
    let!(:secret) { with_totp!(member) }
    let!(:owner_ref) { owner }

    before { allow(Rails).to receive(:cache).and_return(memory) }

    def api_otp(code, ip) = post("/api/v1/auth/login", params: { email: member.email, password: "12345678", otp: code }, env: { "REMOTE_ADDR" => ip })

    def web_code(code, ip)
      sign_in(member, env: { "REMOTE_ADDR" => ip })
      post "/entrar/codigo", params: { code: code }, env: { "REMOTE_ADDR" => ip }
    end

    it "erros de IPs diferentes (web e API) somam; a trava recusa o código certo com o 429 do Rack::Attack e avisa" do
      5.times { |i| api_otp("000000", "203.0.113.#{i + 1}") }
      4.times { |i| web_code("000000", "198.51.100.#{i + 1}") }
      expect(response).to have_http_status(:unprocessable_content)
      api_otp("000000", "192.0.2.10")
      expect(response).to have_http_status(:too_many_requests)
      expect(response.body).to eq(Rack::Attack::RATE_LIMITED_BODY)

      api_otp(totp_now(secret), "192.0.2.11")
      expect(response).to have_http_status(:too_many_requests)
      web_code(totp_now(secret), "192.0.2.12")
      expect(response).to have_http_status(:too_many_requests)
      expect(response.body).to include(CGI.escapeHTML(I18n.t("security.login.locked")))

      api_otp("abcde-fghij", "192.0.2.13")
      expect(response).to have_http_status(:too_many_requests)

      # issues#147: o vigia também avisa as tentativas erradas (tag seguranca:failed_logins); aqui só a trava.
      notes = within(owner.tenant) { Notification.where(kind: "sistema").where("coalesce(data->>'tag', '') NOT LIKE 'seguranca:%'").pluck(:user_id) }
      expect(notes).to contain_exactly(member.id, owner.id)
    end

    it "a senha continua liberada (pede o código, como sempre), e o fim da trava devolve o código" do
      10.times { |i| api_otp("000000", "203.0.113.#{i + 1}") }
      post "/api/v1/auth/login", params: { email: member.email, password: "12345678" }
      expect(response).to have_http_status(:unauthorized)
      expect(json.dig("error", "code")).to eq("mfa_required")
      sign_in(member)
      expect(response).to redirect_to("/entrar/codigo")

      travel_to(16.minutes.from_now) do
        api_otp(totp_now(secret), "203.0.113.50")
        expect(response).to have_http_status(:created)
      end
    end

    it "o código de recuperação errado também conta" do
      Mfa::RecoveryCodes.generate!(member)
      10.times { |i| api_otp("aaaa-bbbb-#{i}", "203.0.113.#{i + 1}") }
      expect(Mfa::Attempts.locked?(member)).to be(true)
    end
  end

  describe "R4 passkey: desafio no servidor e de uso único (achados P1-05 e P1-06)" do
    let(:key) { OpenSSL::PKey::EC.generate("prime256v1") }
    let(:rp) { "www.example.com" }
    let!(:passkey) { owner.passkeys.create!(name: "Teste", credential_id: "cred-seg4", public_key: Passkeys.b64(key.public_to_der), sign_count: 0) }

    before { allow(Rails).to receive(:cache).and_return(memory) }

    def assertion(challenge, origin: "http://#{rp}")
      cd = { type: "webauthn.get", challenge: challenge, origin: origin }.to_json
      ad = Digest::SHA256.digest(rp) + [ 0x05 ].pack("C") + [ 0 ].pack("N") # contador 0: passkey sincronizada
      { id: "cred-seg4", clientDataJSON: Passkeys.b64(cd), authenticatorData: Passkeys.b64(ad), signature: Passkeys.b64(key.sign("SHA256", ad + Digest::SHA256.digest(cd))) }
    end

    it "web: o cookie leva só o id; o mesmo par cookie + resposta não entra duas vezes" do
      get "/entrar/passkey"
      challenge = response.parsed_body["challenge"]
      saved = copy_cookies
      expect(cookies[session_key].to_s).not_to include(challenge)
      signed = assertion(challenge)
      post "/entrar/passkey", as: :json, params: signed
      expect(response.parsed_body["redirect"]).to eq("/")
      restore!(saved)
      post "/entrar/passkey", as: :json, params: signed
      expect(response).to have_http_status(:unauthorized)
    end

    it "web: desafio vencido é recusado" do
      get "/entrar/passkey"
      signed = assertion(response.parsed_body["challenge"])
      travel_to(3.minutes.from_now) do
        post "/entrar/passkey", as: :json, params: signed
        expect(response).to have_http_status(:unauthorized)
      end
    end

    describe "API" do
      before { allow(Passkeys).to receive(:android_origins).and_return([ "http://#{rp}" ]) }

      def api_passkey(id, signed) = post("/api/v1/auth/passkey", params: { challenge_id: id, credential: { id: signed[:id], response: signed.except(:id) } }, as: :json)

      it "dois pedidos com a mesma resposta: o segundo é recusado, mesmo se os dois leram o desafio antes de apagar" do
        post "/api/v1/auth/passkey/options"
        id = data["challenge_id"]
        signed = assertion(data.dig("options", "challenge"))
        allow(memory).to receive(:delete).and_return(true) # corrida: o segundo lê antes do primeiro apagar
        api_passkey(id, signed)
        expect(response).to have_http_status(:created)
        api_passkey(id, signed)
        expect(response).to have_http_status(:unauthorized)
      end

      it "desafio vencido é recusado" do
        post "/api/v1/auth/passkey/options"
        id = data["challenge_id"]
        signed = assertion(data.dig("options", "challenge"))
        travel_to(3.minutes.from_now) do
          api_passkey(id, signed)
          expect(response).to have_http_status(:unauthorized)
        end
      end
    end
  end

  describe "R5 ponte do app só para os hosts da instalação (achado P1-09)" do
    before { allow(Rails).to receive(:cache).and_return(memory) }

    def bridge(to)
      reset!
      get "/entrar/ponte", params: { t: AppScreen.bridge_token(owner, to) }
    end

    it "host de fora cai no início; o do pedido, o APP_HOST e o do acesso remoto passam; caminho relativo continua" do
      bridge("https://atacante.example.net/entrar")
      expect(response).to redirect_to("http://www.example.com/")
      bridge("//atacante.example.net/x")
      expect(response).to redirect_to("http://www.example.com/")
      bridge("/\\atacante.example.net/x")
      expect(response).to redirect_to("http://www.example.com/")
      bridge("javascript:alert(1)")
      expect(response).to redirect_to("http://www.example.com/")

      bridge("http://www.example.com/configuracoes")
      expect(response).to redirect_to("http://www.example.com/configuracoes")
      bridge("/configuracoes/seguranca")
      expect(response).to redirect_to("/configuracoes/seguranca")

      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("APP_HOST").and_return("192.168.68.199")
      bridge("http://192.168.68.199/configuracoes")
      expect(response).to redirect_to("http://192.168.68.199/configuracoes")

      RemoteAccess.save!(owner.tenant, "provider" => "cloudflare", "url" => "https://casa.example.org")
      bridge("https://casa.example.org/oauth/autorizar?x=1")
      expect(response).to redirect_to("https://casa.example.org/oauth/autorizar?x=1")
    end
  end

  describe "R7 cabeçalhos atrás do túnel" do
    it "por https (túnel) sai HSTS mesmo com FORCE_SSL=false; por http na LAN, não; os de quadro e tipo sempre" do
      get "/entrar", headers: { "X-Forwarded-Proto" => "https" }, env: { "REMOTE_ADDR" => "172.18.0.5" }
      expect(response.headers["Strict-Transport-Security"]).to include("max-age=31536000")
      expect(response.headers["X-Frame-Options"]).to eq("SAMEORIGIN")
      expect(response.headers["X-Content-Type-Options"]).to eq("nosniff")
      get "/entrar", env: { "REMOTE_ADDR" => "192.168.1.50" }
      expect(response.headers["Strict-Transport-Security"]).to be_nil
    end
  end

  describe "R6 acesso remoto: só o dono liga e desliga; o token não volta à tela" do
    it "membro e administrador não mudam; o dono liga, e o token não aparece na tela nem no log" do
      admin = create(:user, tenant: owner.tenant, role: "admin", email: "admin@ex.com")
      token = "tok-#{SecureRandom.hex(20)}"
      allow(Apps::Supervisor).to receive_messages(configured?: true, request: { "data" => { "running" => true } })

      sign_in(member)
      patch "/configuracoes/acesso-remoto", params: { provider: "cloudflare", remote: { token: token } }
      expect(response).to have_http_status(:not_found)
      delete "/sair"
      sign_in(admin)
      patch "/configuracoes/acesso-remoto", params: { provider: "cloudflare", remote: { token: token } }
      expect(RemoteAccess.settings(owner.tenant.reload)["enabled"]).not_to be(true)
      delete "/sair"

      logged = StringIO.new
      spy = ActiveSupport::Logger.new(logged)
      Rails.logger.broadcast_to(spy)
      sign_in(owner)
      patch "/configuracoes/acesso-remoto", params: { provider: "cloudflare", remote: { token: token, url: "https://casa.example.org" } }
      expect(RemoteAccess.settings(owner.tenant.reload)).to include("enabled" => true, "url" => "https://casa.example.org")
      expect(RemoteAccess.settings(owner.tenant)["secret"]).not_to include(token)
      get "/configuracoes/acesso-remoto"
      expect(response.body).not_to include(token)
      expect(logged.string).not_to include(token)
    ensure
      Rails.logger.stop_broadcasting_to(spy) if spy
    end
  end
end
