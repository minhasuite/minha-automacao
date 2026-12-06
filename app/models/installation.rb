# Instalação de um cliente acompanhada pela central do integrador (Integrator, só com INTEGRATOR_HUB=1).
# O token (mostrado uma vez, ao criar) vai no INTEGRATOR_TOKEN do servidor do cliente; aqui só o digest.
# `last_report` = o último resumo (Integrator::Report); `alerts` = os avisos ativos ({chave → desde}), para avisar
# uma vez e avisar de novo no "voltou"; `max_version` = freio: o cliente não atualiza além dela.
# issues#141: `wave` (Piloto/Todos; a versão liberada por onda em `Integrator::Waves`) e
# `technical_alerts_to_integrator` (os avisos técnicos do servidor do cliente vão só para o integrador).
class Installation < ApplicationRecord
  acts_as_tenant :tenant

  STATUSES = %w[waiting ok warn error offline].freeze
  VERSION_FORMAT = /\Av\d+\.\d+\.\d+(-beta\.\d+)?\z/
  # Chaves de `alerts` que guardam estado e não são aviso: o fim da última queda contada e o início da diferença
  # de versão (o aviso "versão atrás" só sai depois de `Integrator::Watch::VERSION_GRACE`).
  META_ALERTS = %w[last_outage_to version_behind_since].freeze
  SAMPLE_KEEP = 30.days

  has_many :samples, class_name: "InstallationSample", dependent: nil # cascade no banco

  validates :name, presence: true, length: { maximum: 80 }, uniqueness: { scope: :tenant_id }
  validates :status, inclusion: { in: STATUSES }
  validates :max_version, format: { with: VERSION_FORMAT }, allow_blank: true
  validates :wave, inclusion: { in: Integrator::Waves::ALL }

  normalizes :name, with: ->(v) { v.to_s.squish }
  normalizes :max_version, with: ->(v) { v.to_s.strip.presence }

  # → [instalação, token em claro] (o token só existe nesta resposta).
  def self.create_with_token!(**attrs)
    token = "ma_inst_#{SecureRandom.urlsafe_base64(32)}"
    [ create!(**attrs, token_digest: digest(token)), token ]
  end

  def self.digest(token) = OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, "installation:#{token}")

  # Pelo token do resumo (sem empresa atual: a API do resumo não tem sessão).
  def self.find_by_token(token)
    return if token.blank?

    ActsAsTenant.without_tenant { find_by(token_digest: digest(token)) }
  end

  def report = last_report.to_h
  def server = report["server"].to_h
  def backup = report["backup"].to_h
  def house = report["house"].to_h
  def health = report["health"].to_h

  # Os avisos ativos ({chave → desde}), sem as chaves de estado.
  def active_alerts = alerts.to_h.except(*META_ALERTS)

  # A versão que a central libera para esta instalação: a menor entre a da onda e o freio dela; nil = sem limite.
  def released_version = Integrator::Waves.lowest(Integrator::Waves.version(tenant, wave), max_version)

  def technical_alerts = technical_alerts_to_integrator? ? "integrator" : "owner"

  # Grava o resumo que chegou (e uma amostra para os gráficos).
  def receive!(payload, now: Time.current)
    update!(last_report: payload, last_seen_at: now, version_tag: payload.dig("version", "tag"))
    s = payload["server"].to_h
    InstallationSample.insert_all!([ { installation_id: id, at: now, temp: s["temp"], cpu: s["cpu"], memory: s["memory"],
                                       disk_used: s.dig("disk", "used"), online: s["online"] } ])
  end
end
