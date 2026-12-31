# Opções das telas de notificação (docs/push.md, "Menos ruído").
module NotificationsHelper
  # Informativo, Importante e Crítico (nomes curtos no select, que não quebra linha).
  def notification_level_choices = Notifications::LEVELS.map { |l| [ t("notifications.level.#{l}"), l ] }

  # Ajuda do campo Nível: uma linha de quando usar cada nível e o que o crítico faz (formulário da regra de aviso).
  def notification_level_help = (Notifications::LEVELS.map { |l| "#{t("notifications.level.uses.#{l}")}." } << t("notifications.level.hint")).join(" ")

  # Repetição do aviso crítico (preferências da central): intervalo e quantas vezes (0 = não repete).
  def critical_repeat_choices = Notifications::REPEAT_CHOICES.map { |s| [ t("notifications.settings.critical_every", count: s / 60), s ] }

  def critical_repeat_max_choices
    (0..Notifications::REPEAT_MAX).map { |n| [ n.zero? ? t("notifications.settings.critical_repeat_off") : t("notifications.settings.critical_times", count: n), n ] }
  end

  def informative_choices = Notifications::INFORMATIVE.map { |v| [ t("notifications.settings.informative_#{v}"), v ] }

  def notification_merge_choices(include_default: false)
    list = Notifications::MERGE_CHOICES.map { |s| [ s.zero? ? t("notifications.merge.off") : t("notifications.merge.window", count: s / 60), s ] }
    include_default ? [ [ t("notifications.merge.default"), "" ] ] + list : list
  end

  def mute_hours_choices = Notifications::MUTE_HOURS.map { |h| [ t("notifications.mute.hours", count: h), h ] }

  # Nível do aviso → nível da central do pacote (v1.9.2): "normal" fica sem.
  CENTER_LEVELS = { "high" => :warning, "critical" => :critical }.freeze

  # Âncora do aviso na central (o id que o Ss::NotificationCenterComponent põe em cada item, com id: "notificacoes").
  def notification_anchor(notification) = "notificacoes-item-#{notification.id}"

  # Um aviso da central (Ss::NotificationCenterComponent): o tipo dá o ícone (e o tom, sem nível), o nível dá o tom e o
  # selo; embaixo, a foto, os botões de resposta (ou quem respondeu), o "Ciente" do alerta aberto, o abrir e o silenciar.
  # `points` (Notification.action_points da página) evita uma consulta por aviso nos botões de comando.
  def notification_center_item(n, alerts = {}, points = nil)
    ico, tone = ApplicationHelper::NOTIFICATION_KINDS.fetch(n.kind, [ "bell", "is-muted" ])
    level = CENTER_LEVELS[n.level]
    { id: n.id, title: with_money(n.title), text: notification_center_text(n), at: n.created_at, unread: n.read_at.nil?,
      icon: icon(ico, ""), tone: (tone.delete_prefix("is-").to_sym unless level), level: level,
      href: read_notification_path(n), method: :patch,
      # O Lida do arrastar (componentes_ui v1.110.0, issues#373): só no gesto; com o mouse, abrir o aviso já marca como lido.
      read_href: read_notification_path(n), read_swipe_only: true,
      archive_href: archive_notification_path(n), archive_method: :post,
      unarchive_href: unarchive_notification_path(n), unarchive_method: :post,
      image: n.image_url, image_alt: t("automations.notifications.image"),
      actions: notification_center_actions(n, alerts[n.data.to_h["alert_id"]], points),
      mute: (notification_center_mute(n) if n.mute_key) }
  end

  # "Avaliado: Falso alarme, por Fulano" (docs/push.md, "Avaliar alertas").
  def notification_evaluation_text(n) = t("notifications.evaluation.done", result: n.evaluation_label, user: n.evaluation["user"])

  # Correto / Falso alarme no sino (Ss::NotificationListComponent actions:), enquanto pendente; volta para a mesma tela.
  def notification_bell_actions(n)
    n.evaluation_actions.map { |a| { label: a["title"], href: respond_notification_path(n), method: :patch, params: { action_id: a["id"], back: 1 } } }
  end

  private

  def notification_evaluation_badge(n)
    ok = n.evaluation["result"] == "ok"
    tag.span(safe_join([ icon(ok ? "check" : "x", "size-3.5"), notification_evaluation_text(n) ]), class: "ss-badge #{ok ? 'ss-badge-success' : 'ss-badge-warn'}")
  end

  def notification_center_text(n)
    extra = [
      (tag.span(t("notifications.merge.count", count: n.count), class: "ss-badge") if n.count > 1),
      (tag.span(safe_join([ icon("check", "size-3.5"), t("automations.notifications.answered", title: n.response_title, user: n.response["user"]) ]), class: "ss-badge ss-badge-success") if !n.actionable? && n.response),
      (notification_evaluation_badge(n) if n.evaluation)
    ].compact
    parts = [ (with_money(n.body) if n.body.present?), (tag.span(safe_join(extra, " "), class: "flex flex-wrap gap-1.5 mt-1.5") if extra.any?) ].compact
    safe_join(parts) if parts.any?
  end

  # minha-automacao-app#40: sem os botões de comando que a pessoa não pode tocar (Notification#action_allowed?, a
  # mesma regra da API) e, no de ponto sensível/crítico, a confirmação do Ss::ConfirmDialogComponent.
  def notification_center_actions(n, alert, points = nil)
    @notification_roles ||= {}
    list = n.pending_actions.select { |a| n.action_allowed?(a, current_user, points:, roles: @notification_roles) }.map do |a|
      c = n.action_confirm(a, points:)
      { label: a["title"], href: respond_notification_path(n), params: { action_id: a["id"], **@filters.to_h },
        confirm: c[:confirm], confirm_title: c[:confirm_title] }.compact
    end
    if alert && !alert.resolved? && !alert.acked? && SiteMembership.allowed?(alert.site.role_for(current_user), :command, risk: "sensitive")
      list << { label: t("automations.alerts.ack"), href: ack_alert_path(alert, back: "notificacoes"), method: :post, icon: icon("check", "") }
    end
    list << { label: t("automations.notifications.open"), href: n.open_url, method: :get, icon: icon("external-link", "") } if n.open_url
    list
  end

  def notification_center_mute(n)
    { label: t("notifications.mute.button"),
      options: Notifications::MUTE_HOURS.map { |h| { label: t("notifications.mute.for", count: h), href: mute_notification_path(n, hours: h) } } }
  end
end
