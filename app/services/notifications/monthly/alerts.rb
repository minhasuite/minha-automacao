module Notifications
  module Monthly
    # "5 alertas abertos e 4 fechados" e "Mais frequentes: Vazamento (3), Portão (2)" por local.
    class Alerts < Section
      describe key: "alerts", icon: "exclamation-circle"

      def self.lines(_user, sites, range)
        ids = sites.map(&:id)
        opened = Alert.where(site_id: ids, opened_at: range).group(:site_id).count
        closed = Alert.where(site_id: ids, resolved_at: range).group(:site_id).count
        top = Alert.where(site_id: ids, opened_at: range).joins(:alert_rule).group(:site_id, "alert_rules.name").count
        sites.flat_map do |site|
          o, c = opened[site.id].to_i, closed[site.id].to_i
          next [] if o.zero? && c.zero?

          rules = top.filter_map { |(sid, name), n| [ name, n ] if sid == site.id }
          [ Monthly.site_line(site, I18n.t("notifications.monthly.alerts", count: o, closed: c), sites),
            (Monthly.site_line(site, I18n.t("notifications.monthly.alerts_top", names: Monthly.names(rules, 3)), sites) if rules.any?) ].compact
        end
      end
    end
  end
end
