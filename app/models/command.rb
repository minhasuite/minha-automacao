# Comando rastreável (ESQUEMA-V1 §4.4, G8): quem pediu, de onde, para qual
# ponto e o que aconteceu. pending → sent → confirmed | failed | expired;
# `skipped` = automação não mandou para aparelho sem sinal (docs/confiabilidade.md).
# Falha passageira volta a `pending` e tenta de novo (`attempts`, Transient).
# Lote (`batch_id`): um anúncio em várias Echo da mesma conta; o líder
# (batch_id = id) executa e os outros acompanham o status dele.
class Command < ApplicationRecord
  acts_as_tenant :tenant

  STATUSES = LocalizedLabel.for("labels.command_statuses", %w[pending sent confirmed failed expired skipped])
  SOURCES = LocalizedLabel.for("labels.command_sources", %w[web api automation alexa voice push bridge google guest eva])
  # De onde veio o comando de origem interna (`origin_kind` + `origin_id`, issues#125): cena (id da
  # cena), agenda (id da agenda), desligar automático (id do ponto), helper (id do ponto do helper) e
  # automação (id da automação; fica quando a execução é apagada e o automation_run_id vira nulo).
  ORIGIN_KINDS = %w[scene schedule auto_off helper automation].freeze
  # Comando que não saiu nesse tempo não sai mais (portão abrindo 5 min depois).
  TTL = 1.minute
  # Comando de automação que o Zigbee não confirmou ("ligar/desligar" das 23:30 com a rede fora por 2 min,
  # 17/11/2026) ainda pode chegar dentro desta janela (ExecuteCommandJob, `retry_no_reply`).
  AUTOMATION_TTL = 10.minutes

  # Comandos que não fazem mal chegar duas vezes (o "alternar" faz: desfaria o primeiro).
  IDEMPOTENT = %w[on off set select].freeze

  # Prazo do comando: o de quem está olhando a tela (TTL) ou, para ligar/desligar/definir de automação, o
  # AUTOMATION_TTL (o horário das 23:30 ainda vale se a rede voltar às 23:32).
  def deadline = created_at + (source == "automation" && IDEMPOTENT.include?(command) ? AUTOMATION_TTL : TTL)
  RETENTION_DAYS = 365

  belongs_to :site
  belongs_to :point
  belongs_to :user, optional: true

  validates :status, inclusion: { in: STATUSES.keys }
  validates :source, inclusion: { in: SOURCES.keys }
  validates :origin_kind, inclusion: { in: ORIGIN_KINDS }, allow_nil: true

  scope :recent, -> { order(created_at: :desc) }

  # Os outros comandos do lote que este (líder) executa.
  def followers = batch_id == id ? ::Command.where(batch_id: id).where.not(id: id) : ::Command.none

  def status_label = STATUSES.fetch(status, status)
  def source_label = SOURCES.fetch(source, source)
end
