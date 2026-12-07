module Notifications
  # Resumo diário opcional (docs/push.md, "Resumo diário"): na hora que a
  # pessoa escolheu (`prefs["digest"]`, fuso do primeiro local), um push só
  # com o que aconteceu nas últimas 24 h e a tela `/notificacoes/resumo`.
  # Cada parte é um plugin em `SECTIONS` (`describe key:, label:, icon:` +
  # `lines(user, sites, range)` → textos; `url:` opcional = a parte leva a
  # uma tela); parte nova = classe + nome aqui, nada muda na tela, no push
  # nem no app. "Avalie os alertas" vem primeiro: é a que pede ação e
  # precisa caber no texto do push; "Só no resumo" (os informativos fora do push, issues#120) logo depois. "Diagnóstico" (IA, issues#137) vem por último: só lê o que o
  # DigestDiagnosisJob guardou e não pode tirar fatos do corpo do push.
  #
  # O relatório mensal (`Notifications::Monthly`) usa o mesmo `build` com o
  # intervalo do mês e as partes dele (`range:`, `sections:`).
  module Digest
    SECTIONS = %w[Feedback Informative Openings Alerts Failures Battery Unstable Notices Diagnosis].freeze
    PERIOD = 24.hours

    # Base dos plugins de parte.
    class Section
      class << self
        attr_reader :key, :icon, :url

        def describe(key:, icon:, url: nil) = (@key, @icon, @url = key, icon, url)
        def scope = "notifications.digest"
        def label = I18n.t("#{scope}.sections.#{key}")
      end
    end

    module_function

    def sections = SECTIONS.map { |name| const_get(name) }

    # Locais que a pessoa vê.
    def sites_for(user) = Site.order(:name).select { |s| s.role_for(user) }

    # [{key, label, icon, lines, url?}] das partes com algo a dizer. Sem `range:`, as últimas 24 h
    # até `now`; `sections:` troca as partes (o relatório mensal passa as dele); `sites:` troca os locais
    # (o e-mail mensal da casa passa todos, sem usuário).
    def build(user, now = Time.current, range: nil, sections: self.sections, sites: nil)
      range ||= (now - PERIOD)..now
      sites ||= sites_for(user)
      sections.filter_map do |s|
        lines = Array(s.lines(user, sites, range)).compact_blank
        { "key" => s.key, "label" => s.label, "icon" => s.icon, "lines" => lines, "url" => s.url }.compact if lines.any?
      end
    end

    # RunSchedulesJob, a cada minuto: quem tem o resumo ligado e já passou da hora hoje.
    def tick(now = Time.current)
      users = ActsAsTenant.without_tenant do
        User.where(disabled_at: nil).where("users.dashboard_prefs->'notifications'->'digest'->>'enabled' = 'true'").to_a
      end
      users.each do |user|
        ActsAsTenant.with_tenant(user.tenant) { deliver(user, now) if due?(user, now) }
      rescue StandardError => e
        Rails.error.report(e, handled: true)
      end
    end

    def due?(user, now)
      at = Notifications.user_prefs(user).dig("digest", "at").to_s
      return false unless Notifications::TIME.match?(at)

      local = now.in_time_zone(Notifications.zone(user.tenant))
      local.strftime("%H:%M") >= at && !Notification.exists?(dedup_key: dedup_key(user, local.to_date))
    end

    def dedup_key(user, date) = "digest:#{user.id}:#{date.iso8601}"

    def deliver(user, now = Time.current)
      I18n.with_locale(user.dashboard_prefs.to_h["locale"].presence_in(I18n.available_locales.map(&:to_s)) || I18n.default_locale) do
        parts = build(user, now)
        body = parts.any? ? parts.flat_map { |p| p["lines"] }.first(6).join(" · ") : I18n.t("notifications.digest.quiet_day")
        date = now.in_time_zone(Notifications.zone(user.tenant)).to_date
        Notifier.notify!(kind: "resumo_diario", user: user, title: I18n.t("notifications.digest.title"), body: body.truncate(1000),
                         data: { "url" => "/notificacoes/resumo", "tag" => "resumo-diario" }, dedup_key: dedup_key(user, date))
      end
    rescue Shadow::Blocked
      nil
    end
  end
end
