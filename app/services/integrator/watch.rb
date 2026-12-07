module Integrator
  # Avisos da central sobre as instalações (só INTEGRATOR_HUB=1). Cada regra olha o último resumo (e quando ele
  # chegou); problema novo = um aviso ao integrador; problema que sumiu = "voltou". Os ativos ficam em
  # `installations.alerts` ({chave → desde}). Regra nova = linha em RULES (aberto/fechado). Queda de rede ou
  # desligamento que a instalação conta no resumo vira um aviso só (não é estado), pela `last_outage`.
  # issues#141: backup conferido fora de casa (`offsite_missing`, `offsite_error`, `backup_late` só pela cópia fora
  # de casa) e `version_behind` (atrás da versão liberada para a onda há mais de VERSION_GRACE; o início fica em
  # `alerts["version_behind_since"]`, sem aviso antes disso). Resumo antigo sem `offsite_configured` = desconhecido.
  # issues#144: `channel` (Cliente fora do estável ou Piloto fora do beta, depois de CHANNEL_GRACE; o início fica
  # em `alerts["channel_off_since"]`, para a troca de grupo não avisar e "voltar" no resumo seguinte) e as falhas
  # da beta no piloto: `queue` e `health` abertos depois do início da beta viram falha dela (`BETA_FAILURES`).
  # issues#161: `secrets_expired` (segredo vencido no cofre; atenção, fora de ERRORS); a verificação "secrets" da
  # Saúde fica fora da `health` (`HEALTH_SKIP`) para o mesmo vencido não avisar duas vezes.
  module Watch
    OFFLINE_AFTER = 15.minutes
    HOT_C = 90
    DISK_PCT = 85
    BACKUP_LATE = 36.hours
    QUEUE_LATE = 5
    VERSION_GRACE = 7.days
    CHANNEL_GRACE = 15.minutes
    # Avisos que contam como falha da beta no piloto (queda, calor, disco, internet e backup não contam).
    BETA_FAILURES = %w[queue health].freeze
    ERRORS = %w[hot no_internet restore_failed queue health offsite_missing offsite_error].freeze

    # chave → ->(instalação, agora) → texto do problema ou nil.
    RULES = {
      "offline" => ->(i, now) { I18n.t("integrator.alerts.offline", since: I18n.l(i.last_seen_at, format: :short)) if i.last_seen_at && i.last_seen_at < now - OFFLINE_AFTER },
      "hot" => ->(i, _) { (t = i.server["temp"]) && t >= HOT_C ? I18n.t("integrator.alerts.hot", temp: t) : nil },
      "disk" => ->(i, _) { (d = i.server.dig("disk", "used")) && d >= DISK_PCT ? I18n.t("integrator.alerts.disk", used: d) : nil },
      "no_internet" => ->(i, _) { I18n.t("integrator.alerts.no_internet") if i.server["online"] == false },
      "offsite_missing" => ->(i, _) { I18n.t("integrator.alerts.offsite_missing") if i.backup["offsite_configured"] == false },
      "offsite_error" => ->(i, _) { I18n.t("integrator.alerts.offsite_error") if i.backup["offsite_error"] == true },
      "backup_late" => ->(i, now) { Watch.backup_late(i, now) },
      "restore_failed" => ->(i, _) { I18n.t("integrator.alerts.restore_failed") if i.backup["restore_ok"] == false },
      "queue" => ->(i, _) { (q = i.server["queue_late"].to_i) >= QUEUE_LATE ? I18n.t("integrator.alerts.queue", n: q) : nil },
      "health" => ->(i, _) { Watch.health_errors(i) },
      "version_behind" => ->(i, now) { Watch.version_behind(i, now) },
      "channel" => ->(i, now) { Watch.channel_off(i, now) },
      # issues#147: alertas do vigia de acesso incomum nas últimas 24 h (resumo antigo, sem o campo, vale 0). Atenção.
      "security" => ->(i, _) { (n = i.house["security_24h"].to_i).positive? ? I18n.t("integrator.alerts.security", count: n) : nil },
      # issues#161: segredo vencido no cofre da instalação (bloco `secrets` do resumo). Atenção; "a vencer" só na tela.
      "secrets_expired" => ->(i, _) { Watch.secrets_expired(i) }
    }.freeze
    # Verificação da Saúde do cofre (Health::Checks::Secrets): quem avisa do vencido é a `secrets_expired`, então a
    # regra `health` não a conta (senão o mesmo vencido daria dois avisos).
    HEALTH_SKIP = %w[secrets].freeze

    module_function

    # Só a cópia fora de casa conta (o dump local não esconde o atraso). Sem cópia configurada é `offsite_missing`;
    # configurada e sem nenhuma cópia = atrasada; desconhecida (resumo antigo) só com `offsite_at`.
    def backup_late(i, now)
      configured = i.backup["offsite_configured"]
      return nil if configured == false

      at = parse_time(i.backup["offsite_at"])
      return (I18n.t("integrator.alerts.backup_never") if configured == true) if at.nil?

      I18n.t("integrator.alerts.backup_late", at: I18n.l(at, format: :short)) if at < now - BACKUP_LATE
    end

    # Data vinda do resumo (dado do cliente): texto malformado vale como ausente, sem derrubar a central.
    def parse_time(value)
      value.presence && Time.zone.parse(value.to_s)
    rescue ArgumentError
      nil
    end

    # A versão à frente da instalação (a liberada para ela; sem freio, a maior da frota da empresa) ou nil.
    def ahead(i)
      return nil unless Updates.version(i.version_tag) # sem versão ou tag fora do padrão (latest, sha-*): não compara

      target = Waves.target(i, Installation.where(tenant_id: i.tenant_id).pluck(:version_tag))
      target if target.present? && Updates.newer?(target, i.version_tag)
    end

    # O aviso só sai depois de VERSION_GRACE da diferença (o início é gravado no `evaluate!`).
    def version_behind(i, now)
      since = i.alerts.to_h["version_behind_since"].presence or return nil
      return nil if Time.zone.parse(since) > now - VERSION_GRACE

      (target = ahead(i)) && I18n.t("integrator.alerts.version_behind", version: i.version_tag, target: target)
    end

    # O canal que a instalação contou é outro que o do grupo? nil = igual ou não contou (resumo antigo, sem canal).
    def channel_mismatch?(i)
      got = i.reported_channel
      got.present? && got != i.channel
    end

    def channel_off(i, now)
      return nil unless channel_mismatch?(i)

      since = parse_time(i.alerts.to_h["channel_off_since"]) or return nil
      return nil if since > now - CHANNEL_GRACE

      I18n.t("integrator.alerts.channel", group: I18n.t("integrator.groups.#{i.wave}"), channel: I18n.t("integrator.channels.#{i.reported_channel}", default: i.reported_channel),
                                          expected: I18n.t("integrator.channels.#{i.channel}"))
    end

    # Avisos de BETA_FAILURES abertos depois do início da beta neste piloto viram falha dela (um aberto antes não
    # conta: travaria todas as betas). → o `beta_runs` novo.
    def beta_runs_after(i, alerts)
      since = i.pilot? && i.beta_since
      return i.beta_runs.to_h unless since

      BETA_FAILURES.reduce(i.beta_runs.to_h) do |runs, k|
        at = parse_time(alerts[k])
        at && at >= since ? i.beta_failure(runs, i.version_tag, k, alerts[k]) : runs
      end
    end

    # Quantos vencidos e de que tipos (os vencidos da lista do resumo, sem repetir).
    def secrets_expired(i)
      n = i.secrets&.dig("expired").to_i
      return nil unless n.positive?

      kinds = i.secrets_pending.select { |p| p["state"] == "expired" }.map { |p| Installation.secret_kind_label(p["kind"]) }.uniq
      I18n.t("integrator.alerts.secrets_expired", count: n, kinds: kinds.join(", ").presence || "—")
    end

    def health_errors(i)
      bad = i.health.except(*HEALTH_SKIP).select { |_k, v| v.to_h["status"] == "error" }.keys
      I18n.t("integrator.alerts.health", checks: bad.map { |k| I18n.t("integrator.checks.#{k}", default: k) }.join(", ")) if bad.any?
    end

    # Problemas de agora: {chave → texto}.
    def problems(i, now = Time.current)
      return {} if i.last_seen_at.nil?

      RULES.filter_map { |key, rule| (msg = rule.call(i, now)) && [ key, msg ] }.to_h
    end

    def status_for(problems)
      return "offline" if problems.key?("offline")
      return "error" if problems.keys.intersect?(ERRORS)

      problems.any? ? "warn" : "ok"
    end

    # Avalia uma instalação: avisa o que começou, o que voltou e a queda que ela contou. → os problemas.
    def evaluate!(i, now: Time.current)
      now_problems = problems(i, now)
      before = i.alerts.to_h
      (now_problems.keys - before.keys).each { |k| notify(i, I18n.t("integrator.notify.problem", name: i.name, problem: now_problems[k]), "#{i.id}:#{k}") }
      (before.keys - now_problems.keys - Installation::META_ALERTS).each do |k|
        notify(i, I18n.t("integrator.notify.back", name: i.name, problem: I18n.t("integrator.labels.#{k}", default: k)), "#{i.id}:#{k}")
      end
      outage = i.server["last_outage"]
      if outage.is_a?(Hash) && outage["to"].present? && outage["to"] != before["last_outage_to"] && before.key?("last_outage_to")
        notify(i, I18n.t("integrator.notify.outage.#{outage['kind'] == 'off' ? 'off' : 'network'}", name: i.name,
                                                                                                    duration: ServerVitals.duration(outage["seconds"])), "#{i.id}:outage")
      end
      alerts = now_problems.keys.to_h { |k| [ k, before[k] || now.iso8601 ] }
      alerts["last_outage_to"] = outage.is_a?(Hash) ? outage["to"].to_s : before["last_outage_to"].to_s
      alerts["version_behind_since"] = before["version_behind_since"].presence || now.iso8601 if i.last_seen_at && ahead(i)
      alerts["channel_off_since"] = before["channel_off_since"].presence || now.iso8601 if i.last_seen_at && channel_mismatch?(i)
      i.update!(alerts: alerts, status: i.last_seen_at ? status_for(now_problems) : "waiting", beta_runs: beta_runs_after(i, alerts))
      now_problems
    end

    def notify(i, title, tag)
      ActsAsTenant.with_tenant(i.tenant) do
        Notifier.notify!(kind: "sistema", title: title, data: { "url" => "/integrador/#{i.id}", "tag" => "integrador:#{tag}" })
      rescue Shadow::Blocked
        nil
      end
    end

    # O minuto da central: todas as instalações (sem sinal só aparece aqui) e, de hora em hora, a limpeza das
    # amostras velhas e das betas com mais de 90 dias.
    def tick(now = Time.current)
      return unless Integrator.hub?

      all = ActsAsTenant.without_tenant { Installation.includes(:tenant).to_a }
      all.each { |i| ActsAsTenant.with_tenant(i.tenant) { evaluate!(i, now: now) } }
      return unless now.min.zero?

      InstallationSample.prune!(now)
      all.each { |i| i.prune_beta_runs!(now) }
    end
  end
end
