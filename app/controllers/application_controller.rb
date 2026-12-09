# Base do WEB (Hotwire, sessão em cookie). A API herda de ActionController::API
# (Api::V1::BaseController) e não passa por aqui.
class ApplicationController < ActionController::Base
  include MeuLogInstrumented
  include Pagy::Backend
  include SiteAuthorization
  include KioskMode
  include Localized
  include ClientModeGate

  # O :modern do Rails pede Safari 17.2; o iPhone com iOS 16.4–17.1 (push e app na Tela de Início já
  # funcionam) levava 406. Mesmo piso do resto: CSS da gem (:has, color-mix, @layer, dvh) roda no 16.4.
  # Antes caía num public/406-unsupported-browser.html que não existe (erro 500): agora uma tela nos 3 idiomas.
  allow_browser versions: { safari: 16.4, chrome: 120, firefox: 121, opera: 106, ie: false },
                block: -> { render "web/pwa/unsupported_browser", layout: false, status: :not_acceptable }
  set_current_tenant_through_filter

  # appweb: pedido interno do app (AppScreen.dispatch, nunca vem de fora:
  # chave do env, não cabeçalho) entra com o usuário do token, sem CSRF.
  skip_forgery_protection if: -> { request.env.key?(AppScreen::ENV_KEY) }
  # Cookie da sessão com Secure quando o pedido chega por https (túnel, demo). Por http na rede da casa
  # (FORCE_SSL=false) segue sem, senão o navegador não guarda e o login quebra (docs/seguranca.md, S3).
  before_action { request.session_options[:secure] = true if request.ssl? }
  # HSTS pelo túnel quando o Rails não força https (servidor da casa: FORCE_SSL=false para a LAN em http). Com
  # FORCE_SSL ligado (demonstração, central), o próprio force_ssl manda. Por http o navegador ignora (parte 4).
  after_action { response.set_header("Strict-Transport-Security", "max-age=31536000") if request.ssl? && !Rails.application.config.force_ssl }
  before_action :require_login!
  before_action :set_tenant
  before_action :client_mode_gate! # issues#126: modo cliente só abre a lista de liberação (ClientMode)
  before_action { Current.theme_key = cookies[:ma_theme].presence || current_user&.dashboard_prefs&.dig("theme") }

  helper_method :current_user, :can?, :reveal_sensitive?

  rescue_from SiteMembership::Forbidden do |e|
    back_with_alert(e.message)
  end

  rescue_from ActiveRecord::RecordNotFound do
    render "web/shared/not_found", status: :not_found, layout: current_user ? "application" : "auth"
  end

  rescue_from ActiveRecord::RecordInvalid do |e|
    back_with_alert(e.record.errors.full_messages.to_sentence)
  end

  private

  def meulog_usuario = current_user

  # Sessão: id da pessoa + pedaço do digest da senha + o token da sessão web no servidor (WebSession). Sair,
  # desativar, reativar e trocar a senha revogam o registro, e o cookie copiado deixa de entrar.
  def current_user
    return @current_user if defined?(@current_user)
    return @current_user = User.where(disabled_at: nil).find_by(id: request.env[AppScreen::ENV_KEY]) if request.env.key?(AppScreen::ENV_KEY)

    user = User.find_by(id: session[:user_id])
    if user && !user.disabled? && session[:pwd] == user.password_digest.to_s.last(10) && (token = web_session_token(user, session[:sid]))
      session[:sid] = token unless session[:sid] == token
      return @current_user = user
    end

    @current_user = remembered_user
  end

  # Token da sessão web ativa da pessoa, ou nil. Sem token (cookie de antes do WebSession), entra uma vez e
  # ganha um registro novo, na janela de WebSession.legacy_open? (a atualização não desloga ninguém).
  def web_session_token(user, token)
    return token if token.present? && WebSession.find_active(user, token)
    return nil if token.present? || !WebSession.legacy_open?

    WebSession.start!(user).tap { |fresh| remember!(user, fresh) if cookies.encrypted[REMEMBER].is_a?(Hash) }
  end

  # Lembrar o aparelho (pwa-ios, docs/pwa.md): o app da Tela de Início do iPhone tem cookies próprios e o
  # iOS fecha o processo a toda hora, o que apagava a sessão (cookie de sessão) e pedia a senha a cada
  # abertura. Ao entrar grava um cookie cifrado de REMEMBER_DAYS (pessoa, pedaço do digest da senha e o token
  # da mesma sessão web do servidor: Sair, desativar e trocar a senha derrubam), httponly, SameSite=Lax e
  # Secure quando o pedido é https; sem sessão, ele refaz a sessão. Escrito só ao entrar, ao refazer e ao sair
  # (não a cada pedido, para um pedido em voo não desfazer o "Sair").
  REMEMBER = :ma_remember
  REMEMBER_DAYS = 30

  def remembered_user
    data = cookies.encrypted[REMEMBER]
    return nil unless data.is_a?(Hash)

    user = User.find_by(id: data["u"])
    return nil unless user && !user.disabled? && data["p"] == user.password_digest.to_s.last(10)

    token = data["s"].presence
    return nil if token ? !WebSession.find_active(user, token) : !WebSession.legacy_open?

    token ||= WebSession.start!(user)
    session[:user_id] = user.id
    session[:pwd] = data["p"]
    session[:sid] = token
    remember!(user, token)
    news_after_login! # a PWA do iPhone quase sempre entra por aqui
    user
  end

  def remember!(user, token)
    cookies.encrypted[REMEMBER] = { value: { "u" => user.id, "p" => user.password_digest.to_s.last(10), "s" => token }, expires: REMEMBER_DAYS.days, httponly: true, same_site: :lax, secure: request.ssl? }
  end

  def forget!
    cookies.delete(REMEMBER)
  end

  # Toda entrada na web passa aqui. `method`: como entrou (SecurityWatch::login!: aparelho ou rede novos avisam);
  # `watch: false` só para quem já estava dentro (trocar a senha refaz a sessão e não é entrada nova).
  def sign_in!(user, method: "password", watch: true)
    start_web_session!(user)
    Current.user = user
    AuditEvent.login!(user, "web")
    SecurityWatch.login!(user, ip: request.remote_ip, user_agent: request.user_agent, via: "web", method: method) if watch
  end

  # Novidades depois de entrar (NewsHelper, issues#166): liga só nos pontos de entrada de quem entrou de fato (senha,
  # Google, segunda etapa, passkey e a volta pelo cookie), nunca dentro do sign_in! (criar conta, convite, ponte do
  # app e primeira configuração não mostram o modal).
  def news_after_login! = session[:news_after_login] = true

  # Sessão nova deste navegador (sessão em cookie refeita contra fixação + registro no servidor + lembrado).
  def start_web_session!(user)
    reset_session
    token = WebSession.start!(user)
    session[:user_id] = user.id
    session[:pwd] = user.password_digest.to_s.last(10)
    session[:sid] = token
    remember!(user, token)
  end

  # Sair: revoga só a sessão deste navegador (o tablet da parede e os outros aparelhos seguem).
  def sign_out!
    data = cookies.encrypted[REMEMBER]
    WebSession.revoke!(session[:sid])
    WebSession.revoke!(data["s"]) if data.is_a?(Hash)
    reset_session
    forget!
  end

  def require_login!
    return Current.user = current_user if current_user
    # Instalação nova, sem ninguém: a primeira configuração cria o dono.
    return redirect_to(onboarding_path) if Onboarding.fresh_install?

    redirect_to login_path(return_to: request.fullpath.presence_in([ request.fullpath ]))
  end

  def set_tenant
    set_current_tenant(current_user.tenant) if current_user
  end

  def require_owner!
    redirect_to root_path, alert: t("flash.owner_only") unless current_user.owner?
  end

  # Erro de formulário: volta para a página anterior com o aviso.
  def back_with_alert(message)
    redirect_back fallback_location: root_path, alert: message
  end

  # Erro de comando numa resposta 200 de quadro (issues#127): o a11y_live_controller lê o cabeçalho e anuncia o erro
  # na região assertive. Cabeçalho só aceita ASCII: a mensagem vai codificada como URL.
  def command_error_header(error)
    response.set_header("X-Command-Error", ERB::Util.url_encode(error.to_s)) if error.present?
  end

  # Linhas numeradas de formulário (`nome[0][campo]`, `nome[1][campo]`…) com os campos permitidos de cada uma
  # (itens do cartão, regras de estilo, limites do "dado velho"): {"0" => {...}, ...}.
  def form_rows(key, fields, from: params)
    rows = from[key]
    return {} unless rows.is_a?(ActionController::Parameters)

    rows.keys.select { |k| k.to_s.match?(/\A\d{1,2}\z/) }.to_h { |k| [ k, rows[k].is_a?(ActionController::Parameters) ? rows[k].permit(*fields).to_h : {} ] }
  end
end
