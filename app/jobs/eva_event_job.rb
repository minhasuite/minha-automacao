# Aviso no canal "Minha Eva" (minhasuite/issues#322): o `EvaPlugin.send_message` só põe este job na fila com os ids
# da integração e do aviso (o conteúdo nunca vai nos argumentos nem no log); aqui sai o POST /api/v1/eventos.
# Eva fora (rede, 429, 5xx): nova tentativa em 5 s, 30 s e 2 min (Transient::WAITS); a chave `ma:<id do aviso>`
# deixa a Eva ignorar o repetido. 401/403 marca a integração com erro de credencial e não repete.
class EvaEventJob < ApplicationJob
  queue_as :default

  retry_on Integrations::EvaPlugin::Unavailable, wait: ->(executions) { Transient::WAITS[executions - 1] || Transient::WAITS.last },
                                                 attempts: Transient::WAITS.size + 1 do |job, error|
    integration = ActsAsTenant.without_tenant { Integration.find_by(id: job.arguments.first) }
    integration&.error!(Integrations::EvaPlugin.text(:gave_up))
    Rails.logger.warn("[eva] aviso #{job.arguments.second} desistiu: #{error.message}")
  end

  def perform(integration_id, notification_id)
    integration = ActsAsTenant.without_tenant { Integration.find_by(id: integration_id) } or return
    return unless integration.plugin == Integrations::EvaPlugin

    ActsAsTenant.with_tenant(integration.tenant) do
      notification = Notification.find_by(id: notification_id) or return
      Integrations::EvaPlugin.deliver!(integration, notification)
    end
  end
end
