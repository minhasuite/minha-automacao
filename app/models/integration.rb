# Conta de um serviço externo usada por vários aparelhos (F8/F8c). Guarda as
# credenciais cifradas, o estado da última conversa com o serviço e a última
# lista de aparelhos da conta (`inventory`, cifrado: leva local_key/token).
# A varredura e a adoção ficam em `Integrations`.
class Integration < ApplicationRecord
  include Auditable

  acts_as_tenant :tenant

  # Rótulos em integrations.statuses.<status> (config/locales/integrations.*.yml).
  STATUSES = %w[pending ok error syncing].freeze
  SYNC_S = 6 * 3600 # varredura da conta: padrão 6 h

  belongs_to :site
  has_many :devices, dependent: nil # o banco solta (on_delete nullify)

  encrypts :credentials
  include SecretRotation
  secret_attribute :credentials
  encrypts :inventory

  # Minha Eva (minhasuite/issues#323): a chave de leitura que a instalação deu à Eva morre com a integração.
  after_destroy { Integrations::EvaPlugin.revoke_key(self) if driver == "eva" }

  validates :name, presence: true
  validates :driver, inclusion: { in: ->(_) { Integrations.drivers } }
  validates :status, inclusion: { in: STATUSES }

  validates :poll_s, numericality: { only_integer: true, greater_than_or_equal_to: 0 }, allow_nil: true

  # Formulário em minutos (vazio ou 0 = não lê).
  def poll_min = poll_s && (poll_s / 60.0).round(2).to_s.delete_suffix(".0")
  def poll_min=(value)
    self.poll_s = value.blank? ? nil : (value.to_s.tr(",", ".").to_f * 60).round
  end

  audited_attributes :name, :driver

  # Tipo (nome, ícone, assistente, varredura) vem do plugin registrado.
  def plugin = Integrations.for_driver(driver)
  def driver_label = plugin&.title || driver
  def status_label = STATUSES.include?(status) ? I18n.t(status, scope: "integrations.statuses") : status
  def icon_name = plugin&.icon || "link"
  def account = settings["account"].presence

  # `ok!`/`error!` e o "Ignorar" do aviso de aparelho novo (issues#122) mexem
  # só na chave deles em `settings`, direto no banco: a varredura roda com uma
  # cópia antiga e regravar `settings` inteiro apagaria o que o botão gravou.
  def ok!
    update_columns(status: "ok", last_error: nil, last_ok_at: Time.current)
    patch_settings!("settings = settings - 'auth_error'")
  end

  # Recebe a exceção (ou só o texto). Credencial (Integrations::AuthError) liga `auth_error?`.
  def error!(error)
    update_columns(status: "error", last_error: (error.try(:message) || error).to_s.truncate(255))
    patch_settings!("settings = jsonb_set(settings, '{auth_error}', ?::jsonb)", error.is_a?(Integrations::AuthError).to_json)
  end

  def auth_error? = settings["auth_error"] == true

  # Grava só as chaves dadas em `settings` (no banco, sem regravar o resto; ver ok!/error!).
  def merge_settings!(values) = patch_settings!("settings = settings || ?::jsonb", values.deep_stringify_keys.to_json)

  # Aparelhos da conta que a pessoa mandou ignorar (ids do inventário): saem
  # dos pendentes e do aviso, e continuam na tela de encontrados com o selo.
  def ignored_ids = Array(settings["ignored"]).map(&:to_s)

  def ignore!(ids)
    ids = Array(ids).map(&:to_s).compact_blank
    return if ids.empty?

    patch_settings!("settings = jsonb_set(settings, '{ignored}', (SELECT COALESCE(jsonb_agg(DISTINCT v), '[]'::jsonb) " \
                    "FROM jsonb_array_elements_text(COALESCE(settings->'ignored', '[]'::jsonb) || ?::jsonb) AS t(v)))", ids.to_json)
  end

  def unignore!(ids)
    ids = Array(ids).map(&:to_s).compact_blank
    return if ids.empty?

    # Sem pré-filtro em memória: a cópia pode estar velha diante de um ignore! concorrente.
    patch_settings!("settings = jsonb_set(settings, '{ignored}', (settings->'ignored') - ARRAY[?]::text[])", ids,
                    where: "settings ? 'ignored'")
  end

  # Credenciais em JSON ({} se vazias ou ilegíveis).
  def secrets
    JSON.parse(credentials.presence || "{}")
  rescue JSON::ParserError
    {}
  end

  def merge_secrets!(values) = update!(credentials: secrets.merge(values.stringify_keys).to_json)

  # Aparelhos da última varredura ([] se nunca varreu).
  def found
    Array(JSON.parse(inventory.presence || "[]"))
  rescue JSON::ParserError
    []
  end

  private

  # UPDATE só da expressão dada e relê `settings` (sem marcar mudança no objeto).
  def patch_settings!(sql, *binds, where: nil)
    self.class.where(id: id).where(where).update_all([ sql, *binds ]) # rubocop:disable Rails/SkipsModelValidations
    self[:settings] = self.class.where(id: id).pick(:settings)
    clear_attribute_changes(%w[settings])
  end
end
