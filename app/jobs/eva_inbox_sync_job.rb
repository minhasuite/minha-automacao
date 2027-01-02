# Reenvio dos itens abertos à Caixa da Minha Eva (minhasuite/issues#328; EvaInbox): ao ligar (troca do código, com o
# id da integração) e uma vez por dia (config/recurring.yml, sem argumento: todas as Evas ligadas de todas as
# instalações). Antes, o reenvio da instalação à Eva (EvaPlugin.sync_installation!). Manda até 50 dos mais novos, só os que o dono do vínculo vê; mantém vivo na Eva o que segue aberto
# (ela apaga o aberto parado) e recupera a abertura perdida com a casa sem internet. Cada item vai pelo EvaInboxJob.
class EvaInboxSyncJob < ApplicationJob
  queue_as :default

  def perform(integration_id = nil)
    integrations = ActsAsTenant.without_tenant do
      scope = Integration.where(driver: Integrations::EvaPlugin.driver)
      (integration_id ? scope.where(id: integration_id) : scope).to_a
    end
    integrations.each { |integration| resync(integration) }
  end

  private

  def resync(integration)
    return unless EvaInbox.connected?(integration)

    ActsAsTenant.with_tenant(integration.tenant) do
      owner = EvaInbox.owner(integration) or next
      # Antes dos itens: a Eva confere a instalação, o endereço e a chave de leitura (minhasuite/issues#323).
      Integrations::EvaPlugin.sync_installation!(integration, owner)
      EvaInbox.open_items(owner).each { |type, record, _| EvaInboxJob.perform_later(integration.id, type, record.id, false) }
    end
  end
end
