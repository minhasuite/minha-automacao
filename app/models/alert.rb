# Alerta aberto por uma AlertRule (ESQUEMA-V1 §4.5): a central com "ciente".
# `level` = etapas já avisadas. "Ciente" para o escalonamento (o alerta fica
# aberto até a condição sumir; regra sem auto_resolve fecha no ciente).
class Alert < ApplicationRecord
  acts_as_tenant :tenant

  belongs_to :site
  belongs_to :alert_rule
  belongs_to :point
  belongs_to :acked_by, class_name: "User", optional: true

  # Gatilho "alerta" das automações (F6).
  after_create_commit { Automations.safely { Automations::Triggers.alert(self, "open") } }
  after_update_commit do
    Automations.safely { Automations::Triggers.alert(self, "ack") } if saved_change_to_acked_at? && acked_at
    Automations.safely { Automations::Triggers.alert(self, "resolve") } if saved_change_to_resolved_at? && resolved_at
  end

  # Chamado no Meu Gestor (issues#319), só com a opção na regra e a integração conectada no local. Ciente que
  # também fecha (regra sem auto_resolve) manda só o ciente; encerrado sem ciente no mesmo update manda "resolved".
  # Fechado pelo próprio Gestor (issues#327, closed_source = "meu_gestor"): não devolve evento (sem eco).
  after_create_commit { MeuGestorCallJob.enqueue_for(self, "open") }
  after_update_commit do
    if saved_change_to_closed_source? && closed_by_gestor?
      nil
    elsif saved_change_to_acked_at? && acked_at
      MeuGestorCallJob.enqueue_for(self, "ack")
    elsif saved_change_to_resolved_at? && resolved_at
      MeuGestorCallJob.enqueue_for(self, "resolved")
    end
  end

  # Caixa da Minha Eva (issues#328, EvaInbox): aberto vira item; ciente ou resolvido sai de lá.
  after_create_commit { EvaInbox.enqueue(self) }
  after_update_commit { EvaInbox.enqueue(self) if saved_change_to_acked_at? || saved_change_to_resolved_at? }

  # Nível do aviso pela gravidade: crítico fura o horário de silêncio; a tag
  # faz a etapa seguinte substituir a anterior no aparelho.
  PRIORITY = { "info" => "normal", "warning" => "high", "critical" => "critical" }.freeze

  scope :active, -> { where(resolved_at: nil) }
  scope :recent, -> { order(opened_at: :desc) }

  def acked? = acked_at.present?
  def resolved? = resolved_at.present?

  # Agenda a etapa `level` (na hora se a espera for zero).
  def schedule_step
    steps = alert_rule.escalation
    wait = level < steps.size ? steps[level]["wait_s"] : alert_rule.repeat_s
    return unless wait
    return step!(level) if wait.zero?

    AlertStepJob.set(wait: wait.seconds).perform_later(id, level)
  end

  # Avisa a etapa `n` e agenda a próxima. Job repetido ou atrasado não avisa
  # duas vezes (só age se `n` for a próxima etapa).
  def step!(n)
    return if resolved? || acked? || n != level

    steps = alert_rule.escalation
    step = steps[n] || steps.last
    Shadow.for_site(site) { notify_step!(step, n) }
    update!(level: n + 1)
    schedule_step
  end

  def notify_step!(step, n)
    minutes = ((Time.current - (point.changed_at || opened_at)) / 60).floor
    Notifier.deliver!(step["channels"], kind: "alerta", title: alert_rule.name,
                                        body: alert_rule.body_for(minutes),
                                        data: { alert_id: id, point_id: point_id, site_id: site_id, severity: alert_rule.severity,
                                                priority: PRIORITY.fetch(alert_rule.severity, "high"), tag: "alerta:#{id}" },
                                        dedup_key: "alert:#{id}:#{n}")
  rescue Shadow::Blocked
    nil
  end

  def ack!(user)
    update!(acked_by: user, acked_at: Time.current, resolved_at: (Time.current unless alert_rule.auto_resolve))
  end

  def resolve! = update!(resolved_at: Time.current)

  # Fechamento que veio do Meu Gestor (chamado concluído ou cancelado, MeuGestorLookupJob). Sem ciente: grava o
  # ciente junto (sem quem, que foi lá); com ciente no MA, mantém quem deu e só fecha. Fecha mesmo com auto_resolve.
  # Só se continuar aberto na hora (sem pisar num ciente ou fechamento feito aqui durante a consulta).
  GESTOR = "meu_gestor".freeze
  OUTCOMES = %w[done cancelled].freeze

  def close_from_gestor!(outcome:, by: nil)
    return false unless OUTCOMES.include?(outcome)

    with_lock do
      next false if resolved?

      now = Time.current
      update!(resolved_at: now, acked_at: acked_at || now, closed_source: GESTOR, closed_outcome: outcome,
              closed_by_name: by.to_s.squish.first(120).presence)
      true
    end
  end

  def closed_by_gestor? = closed_source == GESTOR

  # Ciente dado de verdade no MA (o que veio do Gestor grava acked_at no mesmo instante do resolved_at).
  def acked_here? = acked? && !(closed_by_gestor? && acked_at == resolved_at)
end
