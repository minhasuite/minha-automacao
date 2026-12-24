module Push
  # O que um aviso leva ao aparelho de uma pessoa: título, corpo, ícone,
  # imagem (URL assinada e com validade), tag, prioridade, validade, fixo,
  # grupo, botões, progresso (0–100: notificação contínua que se atualiza
  # no lugar pela tag) e o que abrir ao tocar. `to_h(capabilities)` corta o que o
  # transporte não suporta (Notifier::FEATURES). Com botões, leva o token de
  # resposta dessa pessoa (Notification#action_token): a resposta pelo service
  # worker vale uma vez e só para ela. O crítico leva o token mesmo sem botões: tocar no corpo (ou
  # fechar, na PWA) chama `POST /push/resposta` com `ma-read` e marca o aviso como lido (issues#120).
  class Message
    ICON = "/icon-192.png".freeze
    BADGE = "/badge-96.png".freeze

    attr_reader :notification, :user

    # `repeat` = número da repetição do crítico (Notifications::Repeat): o reenvio
    # não reabre a câmera da TV (Push::Tv).
    def initialize(notification, user, repeat: nil)
      @notification = notification
      @user = user
      @repeat = repeat
    end

    def repeat? = !@repeat.nil?

    def data = notification.data
    def priority = data["priority"].presence_in(PRIORITIES.keys) || "normal"
    def critical? = priority == "critical"
    def ttl = data["ttl"].to_i.positive? ? data["ttl"].to_i : DEFAULT_TTL
    def urgency = priority == "normal" ? "normal" : "high"

    # Crítico nunca se junta a outro: sem tag própria, ganha uma única.
    def tag = data["tag"].presence || (critical? ? "critico-#{notification.id}" : nil)

    def locale = user.dashboard_prefs.to_h["locale"].presence_in(I18n.available_locales.map(&:to_s)) || I18n.locale

    # Botões do aviso no push: Correto e Falso alarme primeiro (o Chrome mostra
    # só 2; docs/push.md, "Avaliar alertas"), depois os próprios, até 3.
    def buttons = (I18n.with_locale(locale) { notification.evaluation_actions } + notification.actions).first(Notification::MAX_ACTIONS)

    # "Silenciar 1 h" (docs/push.md, "Menos ruído"): só com espaço (o Chrome
    # mostra 2 botões, contando os da avaliação), algo a silenciar e fora do crítico.
    def mute_button
      return [] if critical? || notification.mute_key.nil? || buttons.size >= 2

      hours = Notifications.user_prefs(user)["mute_hours"].to_i.clamp(1, 168)
      title = I18n.with_locale(locale) { I18n.t("notifications.mute.push_button", count: hours) }
      [ { "id" => Notification::MUTE_ACTION, "title" => title } ]
    end

    def to_h(capabilities = Notifier::FEATURES)
      can = ->(feature) { capabilities.include?(feature) }
      buttons = (self.buttons + mute_button) if can.(:buttons)
      { "title" => notification.title, "body" => notification.body.to_s, "icon" => ICON, "badge" => BADGE,
        "image" => (notification.image_url if can.(:image)),
        "tag" => (tag if can.(:tag)), "renotify" => (true if can.(:tag) && tag && !notification.data["merged"]),
        "requireInteraction" => ((can.(:priority) && critical?) || (can.(:sticky) && data["sticky"] == true) || nil),
        "actions" => buttons&.map { |a| { "action" => a["id"], "title" => a["title"] } }.presence,
        "data" => { "id" => notification.id, "url" => (can.(:link) && notification.open_url) || "/notificacoes",
                    "priority" => (priority if can.(:priority)), "group" => (data["group"].presence if can.(:group)), "count" => (notification.count if notification.count > 1),
                    "progress" => (data["progress"] if can.(:progress)),
                    "command" => data["command"].presence, # appweb D2: só o app lê
                    # Crítico leva o token mesmo sem botões: o toque no corpo marca lido (`ma-read`) e para a repetição.
                    "token" => (notification.action_token(user) if buttons.present? || critical?) }.compact }.compact
    end
  end
end
