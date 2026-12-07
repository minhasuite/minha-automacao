# Uma chamada de IA da instalação (Lote 2): provedor, modelo, tokens, custo
# estimado e origem. Nunca guarda prompt nem resposta. Base do contador e do
# limite mensal (Ai::Budget) e da tela "Uso de IA".
class AiCall < ApplicationRecord
  acts_as_tenant :tenant

  SOURCES = { "automacao" => "Automação", "pergunta" => "Perguntar à casa", "teste" => "Teste de conexão", "voz" => "Assistente de voz",
              "painel" => "Montar painel", "historico" => "Perguntar sobre o histórico",
              "compor_automacao" => "Criar automação por frase", "resumo" => "Diagnóstico do resumo diário",
              "kit" => "Sugerir de-para do kit" }.freeze
  STATUSES = { "ok" => "Ok", "error" => "Erro", "blocked" => "Bloqueada (limite)", "skipped" => "Pulada (quadro igual)" }.freeze

  belongs_to :site, optional: true
  belongs_to :automation, optional: true

  validates :source, inclusion: { in: SOURCES.keys }
  validates :status, inclusion: { in: STATUSES.keys }

  scope :this_month, -> { where(created_at: Time.current.beginning_of_month..) }
  # Pulada (issues#134: "Pedir à IA" com quadro igual ao último enviado) não chamou o provedor: fica fora do gasto,
  # do limite e das contagens de uso, e só aparece no número "puladas" de Configurações → IA e na tabela de uso.
  NOT_CHARGED = %w[blocked skipped].freeze

  scope :charged, -> { where.not(status: NOT_CHARGED) }
  scope :made, -> { where.not(status: "skipped") }
  scope :skipped, -> { where(status: "skipped") }

  def tokens = input_tokens + output_tokens
  def self.source_text(source) = I18n.t("ai_settings.sources.#{source}", default: SOURCES.fetch(source, source).to_s)
  def source_label = AiCall.source_text(source)
  def status_label = I18n.t("ai_settings.statuses.#{status}", default: STATUSES.fetch(status, status).to_s)
end
