# Cofre de segredos por instalação (issues#146; docs/segredos.md): inventário de todos os segredos (servidor/.env,
# aparelho, integração, IA, ação HTTP, webhook), com idade e situação, e a troca guiada dos que têm teste de leitura.
# Cada origem é uma classe em `Secrets::Sources` registrada em `SOURCES` (`entries(tenant, now)` → `Entry`); o
# inventário lê o segredo de onde ele já está e nunca copia nem devolve o valor (no máximo os 4 últimos caracteres,
# e nada abaixo de 12). Só o Dono vê (mesma regra da Fila: `QueueMonitor.visible_to?`).
module Secrets
  SOURCES = %w[Devices Integrations AiAccounts HttpActions Webhooks ServerEnv].freeze
  # Ordem = gravidade na tela (pior primeiro).
  STATUSES = %w[factory empty expired undated expiring ok unused].freeze
  TONES = { "factory" => :danger, "empty" => :warn, "expired" => :warn, "undated" => :warn, "expiring" => :info,
            "ok" => :success, "unused" => :neutral }.freeze
  DEFAULT_MAX_AGE_DAYS = 365
  EXPIRING_DAYS = 30
  MAX_AGE_RANGE = (30..3650)
  TAIL_MIN = 12
  FILTERED = "[filtrado]".freeze
  # Usuário/senha de fábrica conhecidos de DVR e câmera (comparados em memória, nunca no log).
  FACTORY_DEFAULTS = [ %w[admin admin], %w[admin 12345], %w[admin 123456], %w[admin 1234], %w[admin 888888],
                       %w[admin password], %w[root root], %w[root 12345], %w[user user] ].freeze

  # Uma linha do inventário. `key` = "<origem>-<id>"; `action` = { label:, url: } ou nil; `guided` = tem troca guiada.
  # `kind` = o tipo fixo do segredo ("<origem>" ou "<origem>:<driver/plugin/provedor/variável>", ex.: "ai:anthropic",
  # "device:tuya_local", "server:DB_PASSWORD"), nunca o rótulo livre: é o que vai no resumo do integrador (issues#161).
  # `auto` = variável do servidor com "Trocar agora" pelo supervisor (issues#160).
  Entry = Data.define(:key, :name, :source, :owner, :rotated_at, :age_from, :status, :tail, :action, :guided, :no_expiry, :kind, :auto) do
    def initialize(key:, name:, source:, status:, owner: nil, rotated_at: nil, age_from: nil, tail: nil, action: nil, guided: false, no_expiry: false, kind: nil, auto: false)
      raise ArgumentError, "situação inválida: #{status}" unless STATUSES.include?(status)

      super(key:, name:, source:, status:, owner:, rotated_at:, age_from:, tail:, action:, guided:, no_expiry:, kind: kind.presence || source, auto:)
    end

    def age_days(now = Time.current) = age_from && ((now - age_from) / 1.day).floor

    def problem? = %w[factory empty expired undated].include?(status)

    # Formato da API (sem valor nem final do valor).
    def as_api(now = Time.current)
      { key: key, name: name, source: source, source_label: Secrets.source_label(source), owner: owner,
        age_days: age_days(now), rotated_at: rotated_at&.iso8601,
        status: status, status_label: Secrets.status_label(status), guided: guided, no_expiry: no_expiry, auto: auto }
    end
  end

  module_function

  def visible_to?(user) = QueueMonitor.visible_to?(user)

  def sources = SOURCES.map { |name| Sources.const_get(name) }

  def inventory(tenant, now: Time.current)
    ActsAsTenant.with_tenant(tenant) { sources.flat_map { |s| s.entries(tenant, now) } }
                .sort_by { |e| [ STATUSES.index(e.status), e.source == "server" ? 1 : 0, e.name.to_s.downcase ] }
  end

  def find(tenant, key, now: Time.current) = inventory(tenant, now: now).find { |e| e.key == key.to_s }

  def settings(tenant) = tenant.settings["secrets"].is_a?(Hash) ? tenant.settings["secrets"] : {}

  def max_age_days(tenant)
    days = settings(tenant)["max_age_days"].to_i
    MAX_AGE_RANGE.cover?(days) ? days : DEFAULT_MAX_AGE_DAYS
  end

  def save_max_age!(tenant, days)
    days = days.to_i
    raise ArgumentError, I18n.t("secrets.errors.max_age", min: MAX_AGE_RANGE.min, max: MAX_AGE_RANGE.max) unless MAX_AGE_RANGE.cover?(days)

    patch!(tenant, "max_age_days" => days)
  end

  # "Troquei" do Dono para uma variável do servidor (data informada; nunca no futuro).
  def mark_server!(tenant, name, date, user: nil)
    raise ArgumentError, I18n.t("secrets.errors.unknown") unless Sources::ServerEnv.names.include?(name.to_s)

    date = Date.iso8601(date.to_s) rescue raise(ArgumentError, I18n.t("secrets.errors.date"))
    raise ArgumentError, I18n.t("secrets.errors.date") if date > Time.zone.today

    record_server_date!(tenant, name, date)
    audit!(tenant, user, "secret.marked", "env-#{name}")
  end

  # Data da troca de uma variável do servidor: a do "Troquei" e a da troca automática (Secrets::ServerRotation).
  def record_server_date!(tenant, name, date)
    patch!(tenant, "server" => (settings(tenant)["server"] || {}).merge(name.to_s => date.iso8601))
  end

  def patch!(tenant, changes)
    tenant.update!(settings: tenant.settings.merge("secrets" => settings(tenant).merge(changes)))
  end

  # Situação pela idade e pelo prazo (sem valor: quem chama já sabe se está presente e se é de fábrica).
  def status_for(tenant, present:, age_from:, now:, used: true, factory: false, no_expiry: false)
    return "unused" unless used
    return "empty" unless present
    return "factory" if factory
    return "ok" if no_expiry
    return "undated" if age_from.nil?

    left = max_age_days(tenant) - ((now - age_from) / 1.day)
    return "expired" if left.negative?

    left <= EXPIRING_DAYS ? "expiring" : "ok"
  end

  def factory?(username, password)
    pair = [ username.to_s.strip.downcase, password.to_s ]
    FACTORY_DEFAULTS.any? { |u, p| ActiveSupport::SecurityUtils.secure_compare("#{u}\0#{p}", pair.join("\0")) }
  end

  # Final do valor para reconhecer qual é (só com 12 caracteres ou mais).
  def tail(value)
    v = value.to_s
    v.length >= TAIL_MIN ? v[-4..] : nil
  end

  # Mensagem de erro de driver/provedor sem o valor (o novo e o antigo) antes de ir para tela ou log.
  def sanitize(message, *values, limit: 300)
    text = message.to_s.dup
    values.flatten.compact.map(&:to_s).select { |v| v.length >= 4 }.uniq.sort_by { -_1.length }.each do |v|
      text = text.gsub(v, FILTERED)
      text = text.gsub(ERB::Util.url_encode(v), FILTERED)
    end
    text.truncate(limit)
  end

  # Trilha sem valor: quem fez e qual segredo (a chave do inventário).
  def audit!(tenant, user, action, key, record: nil)
    AuditEvent.create!(tenant_id: tenant.id, user_id: user&.id, action: action, auditable_type: record ? record.class.name : "Tenant",
                       auditable_id: record ? record.id : tenant.id, details: { "secret" => key.to_s })
  end

  def source_label(source) = I18n.t("secrets.sources.#{source}")
  def status_label(status) = I18n.t("secrets.statuses.#{status}")
  def routes = Rails.application.routes.url_helpers
end
