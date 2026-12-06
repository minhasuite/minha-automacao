module Notifications
  module Monthly
    # "A casa fez sozinha": execuções concluídas de automação (fora simulação e sombra) e comandos das
    # automações confirmados pelo aparelho, com as automações que mais rodaram.
    class Done < Section
      describe key: "done", icon: "check-circle"

      def self.lines(_user, sites, range)
        ids = sites.map(&:id)
        runs = AutomationRun.where(site_id: ids, status: "done", dry_run: false, shadow: false, started_at: range)
        by_site = runs.group(:site_id).count
        top = runs.joins(:automation).group(:site_id, "automations.name").count
        commands = Command.where(site_id: ids, source: "automation", status: "confirmed", created_at: range).group(:site_id).count
        sites.flat_map do |site|
          r, c = by_site[site.id].to_i, commands[site.id].to_i
          next [] if r.zero? && c.zero?

          names = top.filter_map { |(sid, name), n| [ name, n ] if sid == site.id }
          line = I18n.t("notifications.monthly.done", count: r, commands: c)
          [ Monthly.site_line(site, line, sites),
            (Monthly.site_line(site, I18n.t("notifications.monthly.done_top", names: Monthly.names(names, 3)), sites) if names.any?) ].compact
        end
      end
    end
  end
end
