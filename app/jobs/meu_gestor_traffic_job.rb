# Envio das entradas por hora ao Meu Gestor (minhasuite/issues#325), posto na fila pelo
# Integrations::MeuGestorTrafficPlugin.tick aos 3 min de cada hora. Local ou instalação em sombra não manda nada (nem
# registra: seria uma ShadowAction por hora). Sucesso grava last_ok_at (Integration#ok!); falha (401/403/422, 5xx, sem
# rede) grava last_error e o status "Com erro" (Integration#error!), que a Saúde já mostra; sem push a cada falha e sem
# nova tentativa aqui: a próxima hora manda de novo desde o último envio que deu certo (até 7 dias).
class MeuGestorTrafficJob < ApplicationJob
  queue_as :default
  limits_concurrency key: ->(id) { "meu_gestor_traffic:#{id}" }, duration: 15.minutes if respond_to?(:limits_concurrency)

  def perform(integration_id)
    integration = ActsAsTenant.without_tenant { Integration.find_by(id: integration_id) } or return
    ActsAsTenant.with_tenant(integration.tenant) do
      plugin = Integrations::MeuGestorTrafficPlugin
      return unless integration.driver == plugin.driver && plugin.ready?(integration)
      return if Shadow.site?(integration.site)

      plugin.deliver!(integration)
      integration.ok!
    rescue Integrations::Error => e
      integration.error!(e)
    end
  end
end
