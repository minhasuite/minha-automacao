# Pessoa da instalação (o tenant da suíte; na tela não há "empresa"). NÃO é tenant-scoped (a autenticação roda antes de
# existir tenant): filtre por tenant à mão — `tenant.users`, nunca User.all.
#
# Papéis: owner (dono, tudo), admin (administra a empresa, menos plano e
# exclusão), member (usa). Papéis por local virão em `site_memberships`.
class User < ApplicationRecord
  has_secure_password validations: false

  belongs_to :tenant
  has_many :api_tokens, dependent: :delete_all
  has_many :service_api_keys, dependent: :delete_all
  has_many :device_tokens, dependent: :delete_all
  has_many :push_subscriptions, dependent: :delete_all
  has_many :passkeys, dependent: :delete_all
  has_many :tv_logins, dependent: :delete_all # entrar na TV (minha-automacao-app#35); o FK também apaga
  encrypts :otp_secret

  # Sessões web (WebSession) caem ao desativar, ao reativar e ao trocar ou redefinir a senha (docs/seguranca.md,
  # parte 4). O FK apaga as da pessoa removida. Quem troca a própria senha na web entra de novo na hora
  # (Web::SettingsController#update_account chama o sign_in! depois).
  after_update :revoke_web_sessions!, if: -> { saved_change_to_disabled_at? || saved_change_to_password_digest? }

  ROLES = %w[owner admin member].freeze
  ROLE_LABELS = LocalizedLabel.for("labels.user_roles", ROLES)

  normalizes :email, with: ->(e) { e.to_s.strip.downcase }
  normalizes :name, with: ->(n) { n.to_s.squish }

  validates :name, presence: true
  validates :email, presence: true, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :email, uniqueness: { case_sensitive: false }
  validates :role, inclusion: { in: ROLES }
  validates :password, length: { minimum: 8, maximum: 72 }, allow_nil: true
  validate :has_some_credential

  generates_token_for :password_recovery, expires_in: 30.minutes do
    password_digest.to_s.last(10)
  end

  # Login Google (web e API; GoogleLogin confere o id_token). Acha a conta pelo
  # Google vinculado ou pelo e-mail verificado (e vincula); senão cria: no
  # convite, na instalação dele; sem convite, uma instalação nova (como criar
  # conta). E-mail de uma conta já vinculada a OUTRO Google é recusado.
  def self.from_google!(id_token, invite: nil)
    payload = GoogleLogin.verify!(id_token)
    sub = payload["sub"].to_s
    email = payload["email"].to_s.downcase
    user = find_by(google_uid: sub) || find_by(email: email)
    if user
      raise GoogleLogin::Error, "e-mail vinculado a outra conta Google" if user.google_uid.present? && user.google_uid != sub

      user.update!(google_uid: sub) if user.google_uid.blank?
      return user
    end

    name = payload["name"].presence || email.split("@").first
    if invite
      begin
        return invite.accept!(name: name, email: email, google_uid: sub)
      rescue Invite::AlreadyUsed
        raise GoogleLogin::Error, I18n.t("invites.invalid_hint")
      end
    end

    Signup.ensure_open!
    transaction do
      tenant = Tenant.create!(name: I18n.t("onboarding.account.tenant_name", name: name.split.first))
      create!(tenant: tenant, name: name, email: email, google_uid: sub)
    end
  end

  # Configurações → Segurança: vincula o Google do token a esta conta.
  def link_google!(id_token)
    sub = GoogleLogin.verify!(id_token)["sub"].to_s
    raise GoogleLogin::Error, "Google vinculado a outra conta" if User.where.not(id: id).exists?(google_uid: sub)

    update!(google_uid: sub)
  end

  # Desvincular só com outro jeito de entrar (senha ou passkey). → true/false
  def unlink_google!
    return false unless password_digest.present? || passkeys.exists?

    update!(google_uid: nil)
  end

  # Trocou a senha: os tokens do app caem (menos o do aparelho que trocou, `except`). Alexa, Google Home e
  # MCP são vínculos de integração e seguem; redefinir pelo e-mail (AuthController) derruba todos.
  def revoke_app_tokens!(except: nil)
    api_tokens.active.app.where.not(id: except&.id).update_all(revoked_at: Time.current) # rubocop:disable Rails/SkipsModelValidations
  end

  # Desativada: não entra (web, API, chave de integração) até ser reativada.
  def disabled? = disabled_at.present?

  # Também derruba as conexões abertas do /cable (o app e a web reconectam e são recusados).
  def disable!
    transaction do
      update!(disabled_at: Time.current)
      api_tokens.active.update_all(revoked_at: Time.current) # rubocop:disable Rails/SkipsModelValidations
    end
    ActionCable.server.remote_connections.where(current_user: self).disconnect(reconnect: false)
  end

  def revoke_web_sessions! = WebSession.revoke_all!(self)

  def owner? = role == "owner"
  def admin? = role.in?(%w[owner admin])

  # Só Leitor em todos os locais em que tem papel: vê painéis, nada de cadastro nem configurações.
  def reader?
    return false if admin?

    roles = ActsAsTenant.with_tenant(tenant) { SiteMembership.where(user_id: id).active.pluck(:role) }
    roles.any? && roles.all?("viewer") && !support_active?
  end

  # Acesso técnico temporário ativo em algum local (issues#133): conta como técnico (sai do modo cliente e do Leitor).
  def support_active? = ActsAsTenant.with_tenant(tenant) { SupportAccess.active.exists?(user_id: id) }

  # Papéis por local abaixo de técnico: o modo cliente (casca enxuta, só painéis, câmeras e conta).
  CLIENT_ROLES = SiteMembership::ROLES.take(SiteMembership::ROLES.index("technician")).freeze

  # Modo cliente (issues#126): quem não é técnico nem dono em nenhum local. Dono e administrador da instalação
  # nunca; sem papel nenhum, também não (segue como antes). O Leitor (`reader?`) é um caso dele. Guardado por pedido.
  def client_mode?
    return false if admin?
    return @client_mode if defined?(@client_mode)

    roles = ActsAsTenant.with_tenant(tenant) { SiteMembership.where(user_id: id).active.pluck(:role) }
    @client_mode = roles.any? && roles.all? { |r| CLIENT_ROLES.include?(r) } && !support_active?
  end
  def role_label = ROLE_LABELS.fetch(role, role)

  # mobile-ajustes: painéis que o dono liberou para a pessoa no local (`site_memberships.dashboard_ids`;
  # nil = todos). Dono e administradores abrem todos. Guardado por pedido (a pessoa é carregada a cada um).
  def dashboard_ids_for(site_id)
    return if admin?

    @dashboard_ids_for ||= {}
    return @dashboard_ids_for[site_id] if @dashboard_ids_for.key?(site_id)

    # Com acesso técnico ativo no local (issues#133), todos os painéis, como técnico.
    @dashboard_ids_for[site_id] = ActsAsTenant.with_tenant(tenant) do
      SupportAccess.active_in?(self, site_id) ? nil : SiteMembership.active.where(user_id: id, site_id: site_id).pick(:dashboard_ids)
    end
  end

  def dashboard_allowed?(dashboard) = dashboard_ids_for(dashboard.site_id)&.include?(dashboard.id) != false

  def reload(*)
    @dashboard_ids_for = nil
    remove_instance_variable(:@client_mode) if defined?(@client_mode)
    super
  end

  private

  def has_some_credential
    errors.add(:password, :blank) if password_digest.blank? && google_uid.blank?
  end
end
