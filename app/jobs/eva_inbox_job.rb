# Item da Caixa da Minha Eva (minhasuite/issues#328; EvaInbox). Recebe só ids: lê o alerta ou o aviso na hora e manda
# `abrir` (aberto e visível para o dono do vínculo) ou `resolver` (todo o resto que ele vê; registro apagado também).
# Sem Eva ligada, com a credencial recusada, aviso que o dono não vê ou local/instalação em sombra: não chama nada.
# Eva fora (rede, 429, 5xx): nova tentativa com espera crescente por até ~24 h; o reenvio diário (EvaInboxSyncJob)
# cobre o que se perder. 401/403: marca a credencial e não repete. Título nunca vai para argumento, log ou erro.
class EvaInboxJob < ApplicationJob
  queue_as :default

  # 30 s, 2 min, 10 min, 30 min, 1 h, 2 h, 4 h, 8 h, 8 h (≈ 23,7 h no total).
  WAITS = [ 30, 120, 600, 1800, 3600, 7200, 14_400, 28_800, 28_800 ].freeze
  MODELS = { "alerta" => "Alert", "aviso" => "Notification" }.freeze

  retry_on EvaInbox::Unavailable, wait: ->(executions) { WAITS[executions - 1] || WAITS.last }, attempts: WAITS.size + 1 do |job, error|
    Rails.logger.warn("[eva] caixa #{job.arguments.second}:#{job.arguments.third} desistiu: #{error.message}")
  end

  def perform(integration_id, type, record_id, reopen = false)
    model = MODELS[type] or return
    integration = ActsAsTenant.without_tenant { Integration.find_by(id: integration_id) } or return
    return unless integration.plugin == Integrations::EvaPlugin && EvaInbox.connected?(integration)

    ActsAsTenant.with_tenant(integration.tenant) do
      owner = EvaInbox.owner(integration) or next
      record = model.constantize.find_by(id: record_id)
      next send_removed(integration, type, record_id) unless record
      next unless EvaInbox.visible?(record, owner)
      next if shadowed?(integration.tenant, EvaInbox.site_of(record))

      action = EvaInbox.open?(record) ? "abrir" : "resolver"
      EvaInbox.deliver!(integration, EvaInbox.item(record, action, reopen: reopen && action == "abrir"))
    end
  end

  private

  # Registro apagado: sai da Caixa.
  def send_removed(integration, type, id)
    return if shadowed?(integration.tenant, nil)

    EvaInbox.deliver!(integration, { chave: EvaInbox.key(type, id), acao: "resolver" })
  end

  # Modo sombra: nada sai para fora (Shadow.block! registra o que teria saído).
  def shadowed?(tenant, site)
    return Shadow.global?(tenant) unless site

    Shadow.for_site(site) { Shadow.block!("Minha Eva: item da Caixa") }
    false
  rescue Shadow::Blocked
    true
  end
end
