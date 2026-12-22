# Leitura do horário da loja no Meu Gestor (minhasuite/issues#329), posta na fila pelo
# Integrations::MeuGestorHoursPlugin.tick aos 7 e aos 37 min de cada hora. Só lê (nada sai da instalação além do
# pedido), então vale também em sombra. Sucesso grava last_ok_at; falha (401/403/404, 5xx, sem rede) grava last_error
# (Integration#error!), que a tela e a Saúde mostram, e o ponto segue pelo horário guardado até o fim da janela lida.
class MeuGestorHoursJob < ApplicationJob
  queue_as :default
  limits_concurrency key: ->(id) { "meu_gestor_hours:#{id}" }, duration: 15.minutes if respond_to?(:limits_concurrency)

  def perform(integration_id)
    integration = ActsAsTenant.without_tenant { Integration.find_by(id: integration_id) } or return
    ActsAsTenant.with_tenant(integration.tenant) do
      plugin = Integrations::MeuGestorHoursPlugin
      return unless integration.driver == plugin.driver && plugin.ready?(integration)

      plugin.read!(integration)
    rescue Integrations::Error
      nil # o read! já gravou o erro e aplicou o horário guardado
    end
  end
end
