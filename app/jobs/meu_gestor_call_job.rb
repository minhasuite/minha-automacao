# Chamado no Meu Gestor pelo alerta (minhasuite/issues#319; Integrations::MeuGestorPlugin). À parte do aviso do
# alerta: Gestor fora do ar nunca atrasa nem cala o push. Local ou instalação em sombra não envia (Shadow.block!).
# Repete só o que o Transient diz que é seguro (conexão que nem abriu, 429/502/503/504; 5 s, 30 s, 2 min); recusa
# 4xx não repete e marca a integração "Com erro" (sem o corpo da resposta nem a chave). Evento de um chamado que o
# Gestor não conhece (404) só não repete.
class MeuGestorCallJob < ApplicationJob
  EVENTS = %w[open ack resolved].freeze

  # Enfileira se a regra pede o chamado e o local tem o Meu Gestor conectado. Nunca derruba o alerta.
  def self.enqueue_for(alert, event)
    Rails.error.handle(context: { alert_id: alert.id }) do
      next unless alert.alert_rule&.maintenance_call && Integrations::MeuGestorPlugin.connected(alert.site)

      perform_later(alert.id, event)
    end
  end

  def perform(alert_id, event, attempt = 1)
    return unless EVENTS.include?(event)

    alert = ActsAsTenant.without_tenant { Alert.find_by(id: alert_id) } or return
    ActsAsTenant.with_tenant(alert.tenant) do
      integration = Integrations::MeuGestorPlugin.connected(alert.site)
      next unless integration

      Shadow.for_site(alert.site) do
        Shadow.block!("Meu Gestor: chamado do alerta #{alert.alert_rule.name}")
        Integrations::MeuGestorPlugin.deliver!(integration, alert, event)
      end
      integration.ok!
    rescue Shadow::Blocked
      nil
    rescue Integrations::MeuGestorPlugin::HttpError => e
      integration.error!(e) unless e.status == 404 && event != "open"
    rescue StandardError => e
      raise unless integration && (e.is_a?(Integrations::Error) || Transient.retryable?(e))

      wait = Transient.retryable?(e) && Transient.wait(attempt, e)
      next integration.error!(e) unless wait

      self.class.set(wait: wait.seconds).perform_later(alert_id, event, attempt + 1)
    end
  end
end
