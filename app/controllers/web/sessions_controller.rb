module Web
  # Entrar, criar conta e sair (web). Mesmas regras do AuthController da API.
  class SessionsController < ApplicationController
    skip_before_action :require_login!
    layout "auth"
    rate_limit to: 10, within: 1.minute, only: %i[create signup google verify_mfa passkey], with: -> { redirect_to login_path, alert: t("flash.too_many") }
    MFA_WINDOW = 5.minutes

    def new
      return redirect_to(onboarding_path) if Onboarding.fresh_install?

      redirect_to root_path if current_user
    end

    def create
      user = User.find_by(email: params[:email].to_s.strip.downcase)
      if user&.password_digest.present? && user.authenticate(params[:password].to_s) && !user.disabled? # bcrypt antes: conta desativada leva o mesmo tempo
        finish_login(user)
      else
        BCrypt::Password.create("timing") unless user&.password_digest.present? # iguala o tempo (não revela a conta)
        SecurityWatch.failed_login!(email: params[:email], ip: request.remote_ip, via: "web")
        flash.now[:alert] = t("flash.bad_login")
        render :new, status: :unprocessable_content
      end
    end

    # POST /entrar/google { credential, invite?, return_to? } — o botão do Google
    # (GIS) entrega o id_token aqui pelo formulário da tela, com o token CSRF do
    # Rails. `invite`: o token do convite (a conta nasce na instalação dele).
    # Duas etapas ligada → pede o código, como no login por senha.
    def google
      return redirect_to(login_path, alert: t("flash.google_off")) unless GoogleLogin.enabled?

      user = User.from_google!(params[:credential], invite: Invite.find_valid(params[:invite]))
      return redirect_to(login_path, alert: t("flash.google_disabled")) if user.disabled?

      finish_login(user, method: "google")
    rescue GoogleLogin::Error
      redirect_to login_path, alert: t("flash.google_failed")
    rescue Signup::Closed
      redirect_to login_path, alert: t("flash.signup_closed")
    rescue ActiveRecord::RecordInvalid => e
      redirect_to login_path, alert: e.record.errors.full_messages.to_sentence
    end

    # ondaA2 A16: segunda etapa (código do app autenticador ou de recuperação).
    def mfa
      redirect_to login_path unless pending_mfa_user
    end

    def verify_mfa
      user = pending_mfa_user or return redirect_to(login_path, alert: t("security.login.expired"))
      # Trava por pessoa (Mfa::Attempts), além do rate_limit por IP: só o passo do código.
      return mfa_locked! if Mfa::Attempts.locked?(user)

      unless Mfa.verify(user, params[:code])
        SecurityWatch.failed_login!(email: user.email, ip: request.remote_ip, via: "web")
        return mfa_locked! if Mfa::Attempts.failed!(user)

        flash.now[:alert] = t("security.totp.bad_code")
        return render(:mfa, status: :unprocessable_content)
      end

      to = session[:mfa]["to"]
      sign_in!(user, method: session[:mfa]["m"].presence || "password")
      news_after_login!
      redirect_to to || root_path
    end

    # Entrar com passkey: sem senha e sem código (a passkey já é posse + biometria/PIN). O desafio fica no
    # servidor (Passkeys.store_challenge); na sessão em cookie vai só o id, e ele vale uma vez.
    def passkey_options
      id, challenge = Passkeys.store_challenge("web_passkey_login")
      session[:passkey_login] = id
      render json: Passkeys.request_options(rp_id: request.host, challenge: challenge)
    end

    def passkey
      challenge = Passkeys.take_challenge("web_passkey_login", session.delete(:passkey_login)) or raise Passkeys::Error, "desafio vencido ou usado"
      key = Passkeys.authenticate!(params, challenge: challenge, origin: request.base_url, rp_id: request.host)
      return render(json: { error: t("flash.google_disabled") }, status: :forbidden) if key.user.disabled?

      sign_in!(key.user, method: "passkey")
      news_after_login!
      render json: { redirect: safe_return_to || root_path }
    rescue Passkeys::Error
      render json: { error: t("security.passkeys.failed") }, status: :unauthorized
    end

    def new_signup
      redirect_to login_path, alert: t("flash.signup_closed") unless Signup.open?
    end

    # appweb: link de uso único do app (AppScreen.bridge_token) → sessão web e o destino.
    def bridge
      data = AppScreen.redeem(params[:t]) or return redirect_to(login_path, alert: t("appweb.bridge_expired"))
      user = User.find_by(id: data["u"])
      return redirect_to(login_path, alert: t("appweb.bridge_expired")) if user.nil? || user.disabled?

      sign_in!(user, method: "bridge")
      redirect_to bridge_target(data["to"].to_s, user), allow_other_host: true
    end

    def signup
      return redirect_to(login_path, alert: t("flash.signup_closed")) unless Signup.open?

      user = nil
      ActiveRecord::Base.transaction do
        tenant = Tenant.create!(name: t("onboarding.account.tenant_name", name: params[:name].to_s.split.first || "-"))
        user = User.create!(tenant: tenant, name: params[:name], email: params[:email], password: params[:password].to_s)
      end
      sign_in!(user, method: "signup")
      redirect_to root_path, notice: t("flash.welcome")
    rescue ActiveRecord::RecordInvalid => e
      flash.now[:alert] = e.record.errors.full_messages.to_sentence
      render :new_signup, status: :unprocessable_content
    end

    def destroy
      sign_out!
      redirect_to login_path, notice: t("flash.bye")
    end

    private

    def finish_login(user, method: "password")
      unless Mfa.required?(user)
        sign_in!(user, method: method)
        news_after_login!
        return redirect_to(safe_return_to || root_path)
      end

      reset_session
      forget!
      session[:mfa] = { "id" => user.id, "at" => Time.current.to_i, "to" => safe_return_to, "m" => method }
      redirect_to login_mfa_path
    end

    def pending_mfa_user
      m = session[:mfa]
      return nil unless m.is_a?(Hash) && m["at"].to_i > MFA_WINDOW.ago.to_i

      User.find_by(id: m["id"])&.then { |u| u unless u.disabled? }
    end

    def mfa_locked!
      flash.now[:alert] = t("security.login.locked")
      render :mfa, status: :too_many_requests
    end

    # Destino da ponte do app (P1-09): caminho relativo (sem `//`) ou URL absoluta só no host deste pedido, no
    # APP_HOST ou no host do acesso remoto da instalação; o resto cai no início.
    def bridge_target(to, user)
      return to if to.start_with?("/") && !to.start_with?("//") && !to.start_with?("/\\")
      return root_path unless to.match?(%r{\Ahttps?://}i)

      host = URI.parse(to).host.to_s.downcase
      host.present? && bridge_hosts(user).include?(host) ? to : root_path
    rescue URI::InvalidURIError
      root_path
    end

    def bridge_hosts(user)
      remote = RemoteAccess.settings(user.tenant)["url"].to_s
      [ request.host, ENV["APP_HOST"], (URI.parse(remote).host if remote.present?) ].compact.map { |h| h.to_s.downcase }.compact_blank
    rescue URI::InvalidURIError
      [ request.host, ENV["APP_HOST"] ].compact.map { |h| h.to_s.downcase }.compact_blank
    end

    def safe_return_to
      path = params[:return_to].to_s
      path if path.start_with?("/") && !path.start_with?("//")
    end
  end
end
