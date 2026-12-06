module Notifications
  module Monthly
    # Comandos com falha (por ponto) e execuções de automação com falha (por automação) no mês, os 4 nomes que
    # mais falharam.
    class Failures < Section
      describe key: "failures", icon: "x-circle"

      def self.lines(_user, sites, range)
        ids = sites.map(&:id)
        commands = Command.where(site_id: ids, status: "failed", created_at: range).joins(:point).group(:site_id, "points.name").count
        runs = AutomationRun.where(site_id: ids, status: "failed", dry_run: false, shadow: false, started_at: range)
                            .joins(:automation).group(:site_id, "automations.name").count
        sites.flat_map do |site|
          [ line(site, sites, commands, "failures_commands"), line(site, sites, runs, "failures_runs") ].compact
        end
      end

      def self.line(site, sites, counts, key)
        mine = counts.filter_map { |(sid, name), n| [ name, n ] if sid == site.id }
        return nil if mine.empty?

        Monthly.site_line(site, I18n.t("notifications.monthly.#{key}", count: mine.sum(&:last), names: Monthly.names(mine)), sites)
      end
    end
  end
end
