module Notifications
  # Relatório mensal da casa (docs/push.md, "Relatório mensal"): energia, alertas, o que a casa fez
  # sozinha, falhas e o que se resolveu no mês, na tela `/notificacoes/resumo-mensal?mes=AAAA-MM`
  # (imprimir / salvar PDF pelo navegador) e num push no dia 1 para quem ligou (`prefs["monthly"]`).
  # As partes são plugins no molde do resumo diário (`Digest::Section`: `describe key:, icon:` +
  # `lines(user, sites, range)`), montadas pelo mesmo `Digest.build` com o intervalo do mês.
  # Parte nova = classe em `app/services/notifications/monthly/` + nome em `SECTIONS`.
  # Consultas só por contagem e agrupamento (o servidor da casa é fraco): nada de carregar o mês.
  module Monthly
    SECTIONS = %w[Energy Alerts Done Failures Resolved].freeze
    # Dias do mês em que o push ainda sai (servidor desligado no dia 1); depois, aquele mês não vai.
    SEND_DAYS = 1..3
    TOP = 4

    # Base das partes do mês: textos em `notifications.monthly`.
    class Section < Digest::Section
      def self.scope = "notifications.monthly"
    end

    module_function

    def sections = SECTIONS.map { |name| const_get(name) }

    def zone(tenant) = Notifications.zone(tenant)

    # 1º dia do mês pedido (`"AAAA-MM"`); sem valor, inválido ou no futuro, o mês anterior fechado.
    def month_for(tenant, param, now = Time.current)
      current = now.in_time_zone(zone(tenant)).to_date.beginning_of_month
      month = Date.strptime(param.to_s, "%Y-%m") if param.to_s.match?(/\A\d{4}-(0[1-9]|1[0-2])\z/)
      month && month <= current ? month : current.prev_month
    end

    def current?(tenant, month, now = Time.current) = month == now.in_time_zone(zone(tenant)).to_date.beginning_of_month

    # Início ao fim do mês no fuso da instalação; o mês corrente vai até agora.
    def range(tenant, month, now = Time.current)
      from = zone(tenant).local(month.year, month.month, 1)
      current?(tenant, month, now) ? from..now : from...(from + 1.month)
    end

    def build(user, month, now = Time.current) = Digest.build(user, now, range: range(user.tenant, month, now), sections: sections)

    # "Casa: …" quando a pessoa vê mais de um local.
    def site_line(site, text, sites) = sites.size > 1 ? "#{site.name}: #{text}" : text

    # "Vazamento (3), Portão" a partir de {nome → vezes}, os `n` mais frequentes.
    def names(counts, n = TOP) = counts.sort_by { |name, c| [ -c, name.to_s ] }.first(n).map { |name, c| c > 1 ? "#{name} (#{c})" : name }.join(", ")

    def kwh(v) = "#{ActiveSupport::NumberHelper.number_to_rounded(v.to_f, precision: v.to_f < 10 ? 2 : 1, strip_insignificant_zeros: true, delimiter: '.', separator: ',')} kWh"
    def money(v) = ActiveSupport::NumberHelper.number_to_currency(v.to_f, unit: "R$", format: "%u %n", separator: ",", delimiter: ".")

    def month_name(month) = I18n.t("notifications.monthly.month", name: I18n.t("date.month_names")[month.month], year: month.year)

    # Último instante do intervalo (energia de um mês fechado: o fim do mês, não agora).
    def last_instant(range) = range.exclude_end? ? range.end - 1.second : range.end

    # RunSchedulesJob, a cada minuto: quem ligou o relatório e está nos dias 1 a 3 depois da hora.
    def tick(now = Time.current)
      users = ActsAsTenant.without_tenant do
        User.where(disabled_at: nil).where("users.dashboard_prefs->'notifications'->'monthly'->>'enabled' = 'true'").to_a
      end
      users.each do |user|
        ActsAsTenant.with_tenant(user.tenant) { deliver(user, now) if due?(user, now) }
      rescue StandardError => e
        Rails.error.report(e, handled: true)
      end
    end

    def due?(user, now)
      at = Notifications.user_prefs(user).dig("monthly", "at").to_s
      return false unless Notifications::TIME.match?(at)

      local = now.in_time_zone(zone(user.tenant))
      SEND_DAYS.cover?(local.day) && local.strftime("%H:%M") >= at &&
        !Notification.exists?(dedup_key: dedup_key(user, local.to_date.prev_month))
    end

    def dedup_key(user, month) = "monthly:#{user.id}:#{month.strftime('%Y-%m')}"

    # O push do mês anterior: até 3 números (energia, alertas abertos, falhas) e a tela do mês.
    def deliver(user, now = Time.current)
      I18n.with_locale(user.dashboard_prefs.to_h["locale"].presence_in(I18n.available_locales.map(&:to_s)) || I18n.default_locale) do
        month = now.in_time_zone(zone(user.tenant)).to_date.beginning_of_month.prev_month
        ym = month.strftime("%Y-%m")
        Notifier.notify!(kind: "resumo_mensal", user: user, title: I18n.t("notifications.monthly.push_title", month: month_name(month)),
                         body: body(user, month, now), dedup_key: dedup_key(user, month),
                         data: { "url" => "/notificacoes/resumo-mensal?mes=#{ym}", "tag" => "resumo-mensal" })
      end
    rescue Shadow::Blocked
      nil
    end

    def body(user, month, now = Time.current)
      range = range(user.tenant, month, now)
      sites = Digest.sites_for(user)
      ids = sites.map(&:id)
      parts = [ energy_total(sites, range) ]
      parts << I18n.t("notifications.monthly.push_alerts", count: Alert.where(site_id: ids, opened_at: range).count)
      failed = Command.where(site_id: ids, status: "failed", created_at: range).count +
               AutomationRun.where(site_id: ids, status: "failed", dry_run: false, shadow: false, started_at: range).count
      parts << I18n.t("notifications.monthly.push_failures", count: failed)
      parts.compact.join(" · ")
    end

    # Custo somado dos locais com tarifa (ou kWh sem tarifa); nil sem medidor.
    def energy_total(sites, range)
      reports = sites.map { |s| EnergyUse.report(s, period: "month", now: last_instant(range)) }.select { |r| r["rows"].any? }
      return nil if reports.empty?

      priced = reports.select { |r| r["priced"] }
      return I18n.t("notifications.monthly.push_energy", value: money(priced.sum { |r| r["total_cost"].to_f })) if priced.any?

      I18n.t("notifications.monthly.push_energy", value: kwh(reports.sum { |r| r["total_kwh"].to_f }))
    end
  end
end
