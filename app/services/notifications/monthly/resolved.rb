module Notifications
  module Monthly
    # O que se resolveu: alertas fechados no mês e pontos que tiveram comando com falha no mês e cujo último
    # comando do mês foi confirmado ("voltaram a funcionar").
    class Resolved < Section
      describe key: "resolved", icon: "shield-check"

      def self.lines(_user, sites, range)
        ids = sites.map(&:id)
        closed = Alert.where(site_id: ids, resolved_at: range).group(:site_id).count
        fixed = fixed_points(ids, range)
        sites.flat_map do |site|
          names = fixed.filter_map { |sid, name| name if sid == site.id }
          [ (Monthly.site_line(site, I18n.t("notifications.monthly.resolved_alerts", count: closed[site.id]), sites) if closed[site.id].to_i.positive?),
            (Monthly.site_line(site, I18n.t("notifications.monthly.resolved_points", count: names.size, names: names.sort.first(TOP).join(", ")), sites) if names.any?) ].compact
        end
      end

      # [[site_id, nome do ponto], …]: último comando do mês de cada ponto que falhou, pelo DISTINCT ON no banco.
      def self.fixed_points(site_ids, range)
        failed = Command.where(site_id: site_ids, status: "failed", created_at: range).select(:point_id).distinct
        last = Command.where(point_id: failed, created_at: range).select("DISTINCT ON (commands.point_id) commands.point_id, commands.status")
                      .order(:point_id, created_at: :desc, id: :desc)
        ok = last.to_a.select { |c| c.status == "confirmed" }.map(&:point_id) # uma linha por ponto que falhou
        ok.empty? ? [] : Point.where(id: ok).order(:name).pluck(:site_id, :name)
      end
    end
  end
end
