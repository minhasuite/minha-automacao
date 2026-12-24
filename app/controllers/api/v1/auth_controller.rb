module Api
  module V1
    # Cadastro, login (e-mail/senha e Google), refresh e logout. Signup, login,
    # google e refresh rodam SEM tenant.
    class AuthController < BaseController
      PUBLIC = %i[signup login providers google refresh password_forgot password_reset passkey_options passkey tv_start tv_poll].freeze
      FORGOT_PER_EMAIL_HOUR = 3
      skip_before_action :authenticate_request!, only: PUBLIC
      skip_before_action :set_tenant, only: PUBLIC

      # POST /auth/signup { name, email, password, device_name? } — cria uma instalação nova.
      def signup
        return signup_closed! unless Signup.open?

        user = nil
        ActiveRecord::Base.transaction do
          tenant = Tenant.create!(name: "Casa de #{params[:name].to_s.split.first || 'você'}")
          user = User.create!(tenant: tenant, name: params[:name], email: params[:email], password: params[:password].to_s)
        end
        issue(user, :created, method: "signup")
      end

      # POST /auth/login { email, password, otp?, device_name? } — com duas etapas
      # ligada, sem `otp` responde 401 mfa_required (o app pede o código e repete).
      def login
        user = User.find_by(email: params[:email].to_s.strip.downcase)
        if user&.password_digest.present? && user.authenticate(params[:password].to_s) && !user.disabled? # bcrypt antes: conta desativada leva o mesmo tempo
          return if mfa_refused?(user)

          issue(user, :created, method: "password")
        else
          BCrypt::Password.create("timing") unless user&.password_digest.present? # iguala o tempo de resposta
          SecurityWatch.failed_login!(email: params[:email], ip: request.remote_ip, via: "app")
          render_error(:invalid_credentials, "E-mail ou senha inválidos.", status: :unauthorized)
        end
      end

      # GET /auth/providers — o que este servidor aceita no login. O app usa o
      # `google_client_id` (client web) como serverClientId do google_sign_in:
      # cada instalação diz o seu; nulo = sem botão do Google.
      def providers
        render_data({ google_client_id: GoogleLogin.client_id })
      end

      # POST /auth/google { id_token, otp?, invite_token?, device_name? } — o
      # id_token do Google (GoogleLogin: assinatura, audiência, e-mail
      # verificado). Acha/vincula a conta pelo e-mail ou cria (no convite, se
      # vier; senão uma instalação nova). Duas etapas: como no login, sem
      # `otp` responde 401 mfa_required e o app repete com o código.
      def google
        return render_error(:google_unconfigured, "Login Google indisponível.", status: :service_unavailable) unless GoogleLogin.enabled?

        user = User.from_google!(params[:id_token], invite: Invite.find_valid(params[:invite_token]))
        return render_error(:account_disabled, "Esta conta está desativada.", status: :forbidden) if user.disabled?
        return if mfa_refused?(user)

        issue(user, :created, method: "google")
      rescue GoogleLogin::Error
        render_error(:invalid_token, "Token do Google inválido.", status: :unauthorized)
      rescue Signup::Closed
        signup_closed!
      end

      # POST /auth/refresh { refresh_token }
      def refresh
        presented = params[:refresh_token].to_s
        if (token = ApiToken.find_by_refresh(presented)) && !token.user.disabled?
          access, refresh = token.rotate!
          return render_tokens(token, access, refresh)
        end
        if (compromised = ApiToken.reused(presented))
          compromised.revoke!
          return render_error(:token_reuse_detected, "Sessão revogada por segurança. Entre de novo.", status: :unauthorized)
        end
        render_error(:invalid_token, "Refresh token inválido ou expirado.", status: :unauthorized)
      end

      # POST /auth/password/forgot { email } — sempre 200 (não revela se a
      # conta existe). Sem SMTP configurado o e-mail não sai: só log.
      def password_forgot
        email = params.require(:email).to_s.strip.downcase
        user = User.find_by(email: email)
        if user && !forgot_throttled?(email)
          if ApplicationMailer.deliverable?
            PasswordMailer.reset(user, user.generate_token_for(:password_recovery)).deliver_later
          else
            Rails.logger.warn("[auth] redefinição de senha pedida (user=#{user.id}), mas SMTP não está configurado: e-mail não enviado")
          end
        end
        render_data({ sent: true })
      end

      # POST /auth/password/reset { token, password } — troca a senha e
      # derruba todas as sessões.
      def password_reset
        user = User.find_by_token_for(:password_recovery, params.require(:token).to_s)
        return render_error(:invalid_token, "Link de redefinição inválido ou expirado.", status: :unprocessable_content) unless user

        User.transaction do
          user.update!(password: params.require(:password).to_s)
          user.api_tokens.active.update_all(revoked_at: Time.current) # rubocop:disable Rails/SkipsModelValidations
        end
        render_data({ reset: true })
      end

      # appweb2: entrar com passkey pelo Credential Manager do Android.
      # POST /auth/passkey/options → {challenge_id, options} (o JSON do WebAuthn, vale 2 min)
      # POST /auth/passkey {challenge_id, credential: {id, response: {clientDataJSON, authenticatorData, signature}}}
      def passkey_options
        id, challenge = Passkeys.store_challenge("api_passkey_login")
        render_data({ challenge_id: id, options: Passkeys.request_options(rp_id: request.host, challenge: challenge) })
      end

      def passkey
        challenge = Passkeys.take_challenge("api_passkey_login", params[:challenge_id]) or raise Passkeys::Error, "desafio vencido ou usado"
        key = Passkeys.authenticate!(Passkeys.from_credential(params[:credential]), challenge: challenge, origin: Passkeys.android_origins, rp_id: request.host)
        return render_error(:account_disabled, "Esta conta está desativada.", status: :forbidden) if key.user.disabled?

        issue(key.user, :created, method: "passkey")
      rescue Passkeys::Error
        render_error(:invalid_credentials, I18n.t("security.passkeys.failed"), status: :unauthorized)
      end

      # --- Entrar na TV sem digitar (minha-automacao-app#35; docs/app.md, "Entrar na TV") -------------------------
      # POST /auth/tv/start { device_name? } — público. A TV mostra o user_code e o QR do verification_url_complete.
      def tv_start
        login, device_code, user_code = TvLogin.start!(params[:device_name])
        url = "#{request.base_url}/tv"
        render_data({ device_code: device_code, user_code: user_code, verification_url: url,
                      verification_url_complete: "#{url}?codigo=#{user_code}", device_name: login.device_name,
                      expires_in: TvLogin::TTL.to_i, interval: TvLogin::INTERVAL }, status: :created)
      end

      # POST /auth/tv/poll { device_code } — público. Pendente 400, recusado 403, vencido/usado/desconhecido 410;
      # aprovado = o corpo do login, uma vez só.
      def tv_poll
        result, login = TvLogin.redeem!(params[:device_code].to_s)
        case result
        when :pending then render_error(:authorization_pending, "Esperando a confirmação no celular ou no computador.", status: :bad_request)
        when :denied then render_error(:access_denied, "A entrada nesta TV foi recusada.", status: :forbidden)
        when :approved then issue(login.user, :ok, method: "tv", device_name: login.device_name)
        else render_error(:expired_token, "O código venceu. Gere outro.", status: :gone)
        end
      end

      # GET /auth/tv/lookup?user_code= — autenticado: só o nome da TV e o vencimento de um código pendente.
      def tv_lookup
        login = TvLogin.find_pending(params[:user_code]) or return tv_code_invalid!

        render_data({ device_name: login.device_name, expires_at: login.expires_at })
      end

      # POST /auth/tv/approve { user_code, decision: approve|deny|lookup } — autenticado, só token do app (chave de
      # integração = 403: fora de key_actions). Grava quem confirmou; não pede a senha de novo (o SecurityWatch avisa).
      def tv_approve
        decision = params[:decision].to_s
        return tv_lookup if decision == "lookup"
        return render_error(:invalid_decision, "Decisão inválida: use approve ou deny.", status: :unprocessable_content) unless %w[approve deny].include?(decision)

        login = TvLogin.decide!(params[:user_code], current_user, approve: decision == "approve") or return tv_code_invalid!

        render_data({ status: login.status, device_name: login.device_name })
      end

      # DELETE /auth/logout
      def logout
        @current_api_token&.revoke!
        head :no_content
      end

      private

      # Desconhecido, vencido ou já decidido: a mesma resposta (não diz se o código existiu).
      def tv_code_invalid! = render_error(:invalid_code, I18n.t("tv_logins.invalid"), status: :unprocessable_content)

      def signup_closed! = render_error(:signup_closed, I18n.t("flash.signup_closed"), status: :forbidden)

      def forgot_throttled?(email)
        count = Rails.cache.increment("password_forgot/#{Digest::SHA256.hexdigest(email)}", 1, expires_in: 1.hour)
        count.to_i > FORGOT_PER_EMAIL_HOUR
      end

      def mfa_refused?(user)
        return false unless Mfa.required?(user)
        if params[:otp].blank?
          render_error(:mfa_required, "Informe o código de verificação.", status: :unauthorized)
          return true
        end
        # Trava por pessoa (Mfa::Attempts): o mesmo 429 do Rack::Attack, para o contrato do app não mudar.
        return mfa_locked! if Mfa::Attempts.locked?(user)
        return false if Mfa.verify(user, params[:otp])
        SecurityWatch.failed_login!(email: user.email, ip: request.remote_ip, via: "app")
        return mfa_locked! if Mfa::Attempts.failed!(user)

        render_error(:invalid_otp, "Código de verificação inválido.", status: :unauthorized)
        true
      end

      def mfa_locked!
        render json: Rack::Attack::RATE_LIMITED_BODY, status: :too_many_requests
        true
      end

      # Toda entrada pela API passa aqui (o refresh não: não é entrada nova). Aparelho ou rede novos avisam
      # (SecurityWatch::login!, pelo device_name do app).
      # `device_name`: o da TV no tv_poll (o do pedido, não o que vier no poll).
      def issue(user, status, method:, device_name: params[:device_name])
        token, access, refresh = ApiToken.issue(user, device_name: device_name)
        AuditEvent.login!(user, "app")
        SecurityWatch.login!(user, ip: request.remote_ip, user_agent: request.user_agent, via: "app", method: method, device: device_name)
        render_tokens(token, access, refresh, status: status)
      end

      def render_tokens(token, access, refresh, status: :ok)
        render_data({ access_token: access, refresh_token: refresh, token_type: "Bearer",
                      access_expires_at: token.access_expires_at, refresh_expires_at: token.refresh_expires_at,
                      user: UserSerializer.new(token.user).to_h }, status: status)
      end
    end
  end
end
