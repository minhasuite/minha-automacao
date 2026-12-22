# A volta do Meu Gestor (minhasuite/issues#327): a cada 5 min, por local com a integração conectada, pergunta ao
# Gestor a situação dos chamados dos alertas ativos cuja regra abre chamado (POST /maintenance_calls/lookup, refs no
# corpo, lotes de 100). Chamado concluído ou cancelado dá ciente e fecha o alerta (Alert#close_from_gestor!), sem
# devolver evento ao Gestor; aberto não muda nada. O MA roda na casa e não recebe chamada de fora, por isso é pull.
#
# Sem alerta elegível não chama o Gestor. Local ou instalação em sombra não consulta (nem registra: seria uma
# ShadowAction a cada 5 min). Falha passageira (fora do ar, conexão, 429, 5xx) não marca erro nem reenfileira:
# tenta no próximo ciclo. 401/403/404 marcam a integração "Com erro" com a mensagem do status (sem o corpo nem a
# chave); sucesso volta para ok. Um local com erro não impede os outros.
class MeuGestorLookupJob < ApplicationJob
  queue_as :default
  limits_concurrency key: "meu_gestor_lookup", duration: 10.minutes if respond_to?(:limits_concurrency)

  BATCH = 100
  REFUSED = [ 401, 403, 404 ].freeze

  def perform
    tenants = ActsAsTenant.without_tenant do
      Alert.active.joins(:alert_rule).where(alert_rules: { maintenance_call: true }).distinct.pluck(:tenant_id)
    end
    Tenant.where(id: tenants).find_each do |tenant|
      ActsAsTenant.with_tenant(tenant) do
        Site.where(id: Alert.active.select(:site_id)).find_each { |site| check_site(site) }
      end
    end
  end

  def check_site(site)
    return if Shadow.site?(site)

    integration = Integrations::MeuGestorPlugin.connected(site) or return
    alerts = Alert.active.where(site_id: site.id).joins(:alert_rule).where(alert_rules: { maintenance_call: true }).to_a
    return if alerts.empty?

    plugin = Integrations::MeuGestorPlugin
    by_ref = alerts.index_by { plugin.ref(integration, _1) }
    by_ref.keys.each_slice(BATCH) do |refs|
      plugin.lookup!(integration, refs).each do |call|
        alert = by_ref[call["ref"]]
        next unless alert && call["closed"]

        alert.close_from_gestor!(outcome: call["outcome"].to_s, by: call["closed_by"])
      end
    end
    integration.ok!
  rescue Integrations::MeuGestorPlugin::HttpError => e
    integration.error!(e) if REFUSED.include?(e.status)
  rescue Integrations::Error
    nil # fora do ar, 429/5xx ou conexão (o SafeHttp embrulha toda falha de rede): o próximo ciclo tenta de novo
  rescue StandardError => e
    Rails.error.report(e, handled: true, context: { site_id: site.id }) # bug nosso: vai ao meulog e segue para o próximo local
  end
end
