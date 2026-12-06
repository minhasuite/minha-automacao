module Notifications
  module Monthly
    # "320 kWh · R$ 245,10 (+12% sobre o mês anterior)" por local, pelo mesmo cálculo da tela Energia
    # (`EnergyUse.report` com o `now` no fim do mês). Local sem medidor não aparece.
    class Energy < Section
      describe key: "energy", icon: "lightning-bolt"

      def self.lines(_user, sites, range)
        now = Monthly.last_instant(range)
        sites.filter_map do |site|
          r = EnergyUse.report(site, period: "month", now: now)
          next if r["rows"].empty?

          text = Monthly.kwh(r["total_kwh"])
          text += " · #{Monthly.money(r['total_cost'])}" if r["priced"]
          pct = r["delta_pct"]
          text += " #{I18n.t('notifications.monthly.energy_delta', pct: "#{'+' if pct.positive?}#{pct}%")}" if pct
          Monthly.site_line(site, text, sites)
        end
      end
    end
  end
end
