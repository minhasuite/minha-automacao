module Notifications
  module Digest
    # "Portão: 18 avisos" (issues#120): para quem mandou os informativos só para o resumo
    # (`prefs["informative"] = "digest"`), o que ficou fora do push nas últimas 24 h, agrupado pela
    # origem (`Notification#mute_key`, senão o título) com a contagem (avisos juntados contam cada um).
    # Até MAX linhas, a última "e mais N".
    class Informative < Section
      describe key: "informative", icon: "volume-off"
      MAX = 10
      LIMIT = 5000

      def self.lines(user, _sites, range)
        return [] unless Notifications.user_prefs(user)["informative"] == "digest"

        list = Notification.for_user(user).where(created_at: range, kind: Notifications::DIGEST_KINDS)
                           .where("COALESCE(notifications.data->>'priority', 'normal') NOT IN ('high', 'critical')")
                           .order(created_at: :desc).limit(LIMIT).to_a
        groups = list.group_by { |n| n.mute_key || "title:#{n.title}" }
                     .map { |_, ns| [ ns.first, ns.sum(&:count) ] }.sort_by { |n, c| [ -c, n.title ] }
        lines = groups.first(MAX).map { |n, c| I18n.t("notifications.digest.informative", name: n.mute_key ? n.mute_label : n.title, count: c) }
        rest = groups.drop(MAX).sum(&:last)
        rest.positive? ? lines << I18n.t("notifications.digest.informative_more", count: rest) : lines
      end
    end
  end
end
