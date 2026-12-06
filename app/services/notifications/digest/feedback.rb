module Notifications
  module Digest
    # "Avalie os alertas de ontem: 3 sem avaliação" (docs/push.md, "Avaliar
    # alertas"): avisos da pessoa com "Pedir avaliação" ainda sem resposta.
    # A parte leva à central filtrada ("A avaliar").
    class Feedback < Section
      describe key: "feedback", icon: "badge-check", url: "/notificacoes?evaluation=pending"

      def self.lines(user, _sites, range)
        n = Notification.for_user(user).active.evaluation_pending.where(created_at: range).count
        n.positive? ? [ I18n.t("notifications.digest.feedback", count: n) ] : []
      end
    end
  end
end
