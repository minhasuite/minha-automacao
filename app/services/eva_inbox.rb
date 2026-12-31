# Caixa da Minha Eva (minhasuite/issues#328; contrato em minha-eva docs/INTEGRACAO.md §7.4). A Eva não alcança a casa,
# então a instalação ligada (Integrations::EvaPlugin) manda o que pede ação e avisa quando foi resolvido:
#
# - alerta aberto (sem ciente e sem resolução) → item `alerta:<id>`;
# - aviso com botões ainda sem resposta ou avaliação pendente (`pending_actions`), não arquivado → item `aviso:<id>`.
#
# O gancho fica no model (Alert, Notification), então web, app, API e push dão o mesmo efeito. `enqueue` só põe o
# EvaInboxJob na fila com ids (um por Eva ligada); o job lê o estado na hora e manda `abrir` ou `resolver`, então a
# fila atrasada nunca reabre o que já foi resolvido. Só vai o que o dono do vínculo vê (Notification.for_user e papel
# no local do alerta). Campos: chave, título (até 200), tipo, criado_em e link; nada de corpo, dado, ponto, aparelho
# nem imagem. O EvaInboxSyncJob reenvia os abertos ao ligar e uma vez por dia (até 50, dos mais novos).
module EvaInbox
  PATH = "/api/v1/caixa/itens".freeze
  TITLE_MAX = 200
  RESYNC_MAX = 50
  OPEN_TIMEOUT = 3
  READ_TIMEOUT = 5
  LINKS = { "alerta" => "/alertas", "aviso" => "/notificacoes" }.freeze

  # Eva fora (rede, 429, 5xx): o job tenta de novo com espera crescente.
  class Unavailable < StandardError; end

  module_function

  def type_of(record) = record.is_a?(Alert) ? "alerta" : "aviso"
  def key(type, id) = "#{type}:#{id}"

  # As Evas ligadas da instalação (chave guardada e sem erro de credencial).
  def integrations(tenant)
    ActsAsTenant.with_tenant(tenant) { Integration.where(driver: Integrations::EvaPlugin.driver).to_a.select { |i| connected?(i) } }
  end

  def connected?(integration) = integration.secrets["chave"].present? && !integration.auth_error?

  # Aviso que pode virar item: tem (ou teve) botões próprios ou avaliação pedida.
  def candidate?(notification) = notification.actions.any? || notification.evaluate?

  # Põe o envio na fila, um job por Eva ligada. `reopen`: o item volta (desarquivado) e vai com a hora de agora.
  # Nunca derruba quem chamou.
  def enqueue(record, reopen: false)
    Rails.error.handle(context: { eva_inbox: type_of(record), id: record.id }) do
      integrations(record.tenant).each { |i| EvaInboxJob.perform_later(i.id, type_of(record), record.id, reopen) }
    end
  end

  def owner(integration) = User.find_by(id: integration.settings["user_id"], disabled_at: nil)

  def visible?(record, owner)
    case record
    when Alert then record.site.role_for(owner).present?
    when Notification then Notification.for_user(owner).exists?(id: record.id)
    else false
    end
  end

  def open?(record)
    case record
    when Alert then !record.acked? && !record.resolved?
    when Notification then record.archived_at.nil? && record.pending_actions.any?
    else false
    end
  end

  def site_of(record) = record.is_a?(Alert) ? record.site : Site.find_by(id: record.data.to_h["site_id"])

  # Corpo do item (só os campos do contrato).
  def item(record, action, reopen: false)
    type = type_of(record)
    body = { chave: key(type, record.id), acao: action, criado_em: created_at(record, reopen).iso8601 }
    return body if action == "resolver"

    body.merge(titulo: title(record), tipo: type, link: Integrations::EvaPlugin.absolute_link(LINKS[type], record.tenant)).compact
  end

  def title(record)
    text = record.is_a?(Alert) ? record.alert_rule&.name : record.title
    text.to_s.squish.presence&.truncate(TITLE_MAX) || type_of(record)
  end

  # Desarquivado volta com a hora da mudança (a Eva só reabre o resolvido com criado_em mais novo).
  def created_at(record, reopen)
    return record.opened_at || record.created_at if record.is_a?(Alert)

    reopen ? record.updated_at : record.created_at
  end

  # POST na Eva. → status HTTP. Levanta Unavailable (rede, 429, 5xx); 401/403 marca a credencial e não repete.
  def deliver!(integration, body)
    chave = integration.secrets["chave"].to_s
    res = SafeHttp.request("POST", "#{Integrations::EvaPlugin.base_url}#{PATH}",
                           headers: { "Content-Type" => "application/json", "Accept" => "application/json", "X-Api-Key" => chave },
                           body: body.to_json, timeout: READ_TIMEOUT, open_timeout: OPEN_TIMEOUT)
    case res.status
    when 200..299 then nil
    when 401, 403 then integration.error!(Integrations.auth(Integrations::Error.new(Integrations::EvaPlugin.text(:revoked))))
    when 429, 500..599 then raise Unavailable, "HTTP #{res.status}"
    else Rails.logger.warn("[eva] caixa #{body[:chave]} recusado: HTTP #{res.status}")
    end
    res.status
  rescue SafeHttp::Error => e
    raise Unavailable, e.message.truncate(120)
  end

  # Os abertos que o dono vê, dos mais novos, até `limit`: [[tipo, registro, hora]].
  def open_items(owner, limit: RESYNC_MAX)
    alerts = Alert.where(acked_at: nil, resolved_at: nil).includes(:site).order(opened_at: :desc).limit(limit * 4)
                  .select { |a| visible?(a, owner) }.first(limit).map { |a| [ "alerta", a, a.opened_at || a.created_at ] }
    notes = Notification.active.for_user(owner).where(responded_at: nil).where("jsonb_exists(notifications.data, 'actions')")
                        .or(Notification.active.for_user(owner).evaluation_pending).order(created_at: :desc).limit(limit * 4)
                        .select { |n| open?(n) }.first(limit).map { |n| [ "aviso", n, n.created_at ] }
    (alerts + notes).sort_by { |(_, _, at)| -at.to_f }.first(limit)
  end
end
