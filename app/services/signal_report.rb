# Rotina diária de aparelhos sem sinal (issues#115, docs/confiabilidade.md).
#
# A cada 10 min (`SignalReportJob`, bloco "confiabilidade" do recurring.yml),
# para cada instalação, no fuso dela (`Notifications.zone`):
#
# - a partir das 07:30, uma vez por dia, **tenta reparar** cada aparelho que
#   está sem sinal agora (`pending`): (1) reconectar (a mesma leitura do
#   reparo "Reconectar", só leitura); (2) usar o IP novo que a conta ou o
#   anúncio UDP trouxe (`Diagnostics::Fixes::ApplyIp`, com AuditEvent) e
#   reconectar de novo; (3) varrer a conta, no máximo uma vez por integração
#   por dia; (4) no fim, para os `tuya_local` com chave em que o IP novo deu
#   "none", uma sonda da sub-rede (`Tuya::Probe`, uma por instalação por dia,
#   todos numa varredura só) e, achou, troca o IP pelo ApplyIp (source probe);
#   no mesmo passo leva para a rede local os `tuya_cloud` com chave e anúncio
#   fresco (`Tuya::GoLocal`, com o ajuste ligado). Nunca manda comando a
#   aparelho. O que tentou fica em
#   `DeviceRepair` (por aparelho e dia, retenção de KEEP);
# - às 08:00 (ou quando o servidor voltar, depois do reparo) manda **um aviso**
#   a dono e administradores com quem segue sem sinal; sem pendência, nada.
#   Portão, fechadura e sirene vêm primeiro e no título.
#
# A página é a /saude-aparelhos/relatorio (web e app pelo AppScreen). Em
# instalação na sombra, nem reparo nem aviso. O estado do dia fica em
# `tenants.settings["signal_report"]`.
module SignalReport
  REPAIR_AT = "07:30".freeze
  REPORT_AT = "08:00".freeze
  # Sem sinal há menos que isso não entra (queda de segundos).
  QUIET = 1.hour
  # Último contato dentro disso = "novo"; antes, "antigo".
  FRESH = 24.hours
  KEEP = 30.days
  # Reparo que começou e não terminou (servidor reiniciou no meio): recomeça depois disso.
  STALE_RUN = 30.minutes
  SETTINGS_KEY = "signal_report".freeze
  TAG = "relatorio-sem-sinal".freeze
  URL = "/saude-aparelhos/relatorio".freeze
  # Crítico pelo nome (a regra da importação Tuya, `Tuya::Import::RISKY`, mais a fechadura).
  CRITICAL_NAME = Regexp.union(Tuya::Import::RISKY, /fechadura/i)
  CRITICAL_CLASSES = %w[gate garage_door lock siren].freeze
  # Drivers de aparelho a pilha/rádio atrás de coordenador: o que falta é pilha ou parear de novo.
  PAIRED_DRIVERS = %w[mqtt zha zwave ble matter].freeze

  # Um aparelho no relatório.
  Entry = Data.define(:device, :since, :local_at, :cloud_at, :cause, :need, :repair, :critical, :fresh) do
    def name = device.name
    def need_text = I18n.t("signal_report.need.#{need}")
  end

  # O relatório de um local: grupos já separados (crítico no topo; novo e antigo sem os críticos).
  SiteReport = Data.define(:site, :pending, :repaired) do
    def critical = pending.select(&:critical)
    def fresh = pending.select { |e| !e.critical && e.fresh }
    def old = pending.select { |e| !e.critical && !e.fresh }
    def empty? = pending.empty? && repaired.empty?
  end

  Report = Data.define(:sites, :day, :ran) do
    def pending = sites.flat_map(&:pending)
    def critical = sites.flat_map(&:critical)
    def repaired = sites.flat_map(&:repaired)
    def fresh_count = pending.count(&:fresh)
  end

  module_function

  # --- quem está sem sinal ---

  def candidates(site)
    site.devices.listed.where(disabled: false, removed_at: nil).where.not(driver: "virtual").includes(:area, :integration, :points).order(:name)
  end

  # Desde quando está sem sinal (último contato, ou o cadastro) ou nil. Mesma
  # regra do `Reliability.signal_lost` (offline/erro ou comandos falhando), sem
  # o limite de `dead_device_hours`: só QUIET.
  def lost_since(device, now = Time.current)
    return nil if device.virtual? || device.disabled || device.removed_at
    return nil unless Reliability::NO_SIGNAL.include?(device.status) || Reliability.failing?(device)

    since = contact(device) || device.created_at
    since <= now - QUIET ? since : nil
  end

  # Último contato que conta: no aparelho com IP, o local (o status é da rede
  # local; a nuvem ainda ver o portão não o tira do relatório, issues#114);
  # sem IP, o mais recente entre local, nuvem e comando confirmado.
  def contact(device) = device.local_address? ? device.last_seen_at : Reliability.last_contact(device)

  def pending(site, now = Time.current)
    candidates(site).filter_map { |d| (since = lost_since(d, now)) && [ d, since ] }
  end

  def critical?(device)
    return true if CRITICAL_NAME.match?(device.name)

    device.points.any? do |p|
      p.risk == "critical" || p.capability == "gate" || CRITICAL_CLASSES.include?(p.device_class.to_s) || CRITICAL_NAME.match?(p.name.to_s)
    end
  end

  # --- rotina ---

  def tick(now = Time.current)
    Tenant.find_each do |tenant|
      run(tenant, now)
    rescue StandardError => e
      Rails.error.report(e, handled: true)
    end
    DeviceRepair.unscoped.where(day: ...(now - KEEP).to_date).delete_all
  end

  def local(tenant, now) = now.in_time_zone(Notifications.zone(tenant))

  def run(tenant, now = Time.current)
    return if Shadow.global?(tenant)

    at = local(tenant, now)
    hm = at.strftime("%H:%M")
    return if hm < REPAIR_AT

    ActsAsTenant.with_tenant(tenant) do
      repair!(tenant, now) if repair_due?(tenant, at.to_date, now)
      report!(tenant, now) if hm >= REPORT_AT && state(tenant)["repaired_on"] == at.to_date.iso8601 && state(tenant)["reported_on"] != at.to_date.iso8601
    end
  end

  def state(tenant) = tenant.reload.settings.to_h[SETTINGS_KEY].to_h

  def store!(tenant)
    tenant.reload
    s = tenant.settings.to_h[SETTINGS_KEY].to_h.dup
    yield s
    tenant.update!(settings: tenant.settings.to_h.merge(SETTINGS_KEY => s))
  end

  def repair_due?(tenant, day, now)
    s = state(tenant)
    return false if s["repaired_on"] == day.iso8601

    return true if s["started_on"] != day.iso8601

    started = Time.zone.parse(s["started_at"].to_s)
    started.nil? || started < now - STALE_RUN
  end

  def ran_today?(tenant, now = Time.current) = state(tenant)["repaired_on"] == local(tenant, now).to_date.iso8601

  # Tenta reparar cada aparelho sem sinal (uma vez por aparelho por dia).
  def repair!(tenant, now = Time.current)
    return if Shadow.global?(tenant)

    day = local(tenant, now).to_date
    store!(tenant) { |s| s.update("started_on" => day.iso8601, "started_at" => now.iso8601) }
    scanned = state(tenant)["scanned"].to_h.select { |_id, d| d == day.iso8601 }
    to_probe = []
    Site.order(:name).each do |site|
      pending(site, now).each do |device, _since|
        rec = repair_device(device, day, scanned)
        to_probe << [ device, rec ] if probe?(device, rec)
      rescue StandardError => e
        Rails.error.report(e, handled: true)
      end
    end
    begin
      probe!(tenant, day, to_probe)
    rescue StandardError => e
      Rails.error.report(e, handled: true)
    end
    store!(tenant) do |s|
      s["repaired_on"] = day.iso8601
      s["scanned"] = scanned
    end
  end

  def repair_device(device, day, scanned)
    rec = DeviceRepair.find_or_create_by!(device: device, day: day) { |r| r.site = device.site }
    return rec if rec.steps.any?

    if reconnect(device, rec)
      return rec
    end

    from = device.address.to_h["host"]
    if (host = Diagnostics::Fixes::ApplyIp.apply!(device))
      rec.step!("apply_ip", "ok", "#{from} → #{host}")
      return rec if reconnect(device.reload, rec)
    else
      rec.step!("apply_ip", "none")
    end

    integration = device.integration
    if integration&.plugin
      if scanned.key?(integration.id)
        rec.step!("scan", "already")
      else
        ::Integrations.start_sync!(integration)
        scanned[integration.id] = day.iso8601
        rec.step!("scan", "requested")
      end
    end
    rec
  end

  # tuya_local com chave em que nem a conta nem o anúncio trouxeram IP novo hoje.
  def probe?(device, rec)
    device.tuya_local? && device.credential.present? && device.external_id.present? && !rec.recovered &&
      rec.step("apply_ip")&.dig("result") == "none" && rec.step("probe").nil?
  end

  # Passo "probe" (issues#416): uma sonda da sub-rede por instalação por dia, com todos os
  # aparelhos dela; achou = IP novo pelo ApplyIp (AuditEvent, source probe) e reconectar.
  # No mesmo passo, os tuya_cloud com chave e anúncio fresco vão para a rede local.
  def probe!(tenant, day, list)
    promote_announced(tenant)
    return if list.empty? || Tuya::Probe.subnet.blank? || state(tenant)["probed_on"] == day.iso8601

    store!(tenant) { |s| s["probed_on"] = day.iso8601 }
    found = Tuya::Probe.scan(list.map(&:first))
    list.each do |device, rec|
      hit = found[device]
      from = device.address.to_h["host"]
      host = hit && Diagnostics::Fixes::ApplyIp.apply!(device, host: hit[:host], version: hit[:version], source: "probe")
      if host
        rec.step!("probe", "ok", "#{from} → #{host}")
        reconnect(device.reload, rec)
      else
        rec.step!("probe", "none")
      end
    end
  end

  def promote_announced(tenant)
    return unless Tuya::GoLocal.auto?(tenant)

    Device.where(driver: "tuya_cloud", removed_at: nil, disabled: false).where(announced_at: Diagnostics::Fixes::ApplyIp::ANNOUNCE_FRESH.ago..).find_each do |d|
      Tuya::GoLocal.try_announce(d) if Tuya::GoLocal.eligible?(d)
    rescue StandardError => e
      Rails.error.report(e, handled: true)
    end
  end

  # Leitura com "Reconectar" (só leitura). true = voltou.
  def reconnect(device, rec)
    unless Polling.supported?(device)
      rec.step!("reconnect", "unsupported") if rec.step("reconnect").nil?
      return false
    end

    ok = PollDeviceJob.perform_now(device.id, reconnect: true) == true
    device.reload
    rec.update!(recovered: true) if ok
    rec.step!("reconnect", ok ? "ok" : "failed", (device.last_error.to_s.truncate(150) unless ok).presence)
    ok
  end

  # --- relatório ---

  def dedup_key(tenant, day) = "relatorio-sem-sinal:#{tenant.id}:#{day.iso8601}"

  # Aviso único do dia para dono e administradores (sem `user`). Sem pendência, nada.
  # O dia só fica marcado depois do envio: erro no meio deixa para o próximo tick
  # (o dedup_key impede aviso em dobro).
  def report!(tenant, now = Time.current)
    day = local(tenant, now).to_date
    sent = notify_report(tenant, day, now) unless Shadow.global?(tenant) || Notification.exists?(dedup_key: dedup_key(tenant, day))
    store!(tenant) { |s| s["reported_on"] = day.iso8601 }
    sent
  rescue Shadow::Blocked
    store!(tenant) { |s| s["reported_on"] = day.iso8601 }
    nil
  end

  def notify_report(tenant, day, now)
    I18n.with_locale(I18n.default_locale) do
      report = build(Site.order(:name).to_a, tenant: tenant, now: now)
      next nil if report.pending.empty?

      Notifier.notify!(kind: "sistema", title: title(report), body: body(report),
                       data: { "url" => URL, "tag" => TAG, "priority" => (report.critical.any? ? "high" : nil) }.compact,
                       dedup_key: dedup_key(tenant, day))
    end
  end

  def title(report)
    n = report.pending.size
    crit = report.critical
    return I18n.t("signal_report.push.title", count: n) if crit.empty?

    names = crit.first(2).map(&:name)
    rest = n - names.size
    key = rest.zero? ? "title_critical_only" : "title_critical"
    I18n.t("signal_report.push.#{key}", names: names.to_sentence(locale: I18n.locale), count: rest)
  end

  def body(report)
    I18n.t("signal_report.push.body", pending: report.pending.size, fresh: report.fresh_count, repaired: report.repaired.size)
  end

  # O relatório dos locais pedidos (a página filtra pelos que a pessoa cadastra).
  def build(sites, tenant:, now: Time.current)
    day = local(tenant, now).to_date
    repairs = DeviceRepair.where(day: day, site_id: sites.map(&:id)).includes(device: [ :area, :integration, :points ]).index_by(&:device_id)
    list = sites.map do |site|
      ctx = Diagnostics::Context.new(site, now: now)
      lost = pending(site, now)
      lost_ids = lost.to_set { |d, _| d.id }
      entries = lost.map { |d, since| entry(d, since, ctx, repairs[d.id], now) }
                    .sort_by { |e| [ e.critical ? 0 : 1, e.fresh ? 0 : 1, -e.since.to_i ] }
      back = repairs.values.select { |r| r.site_id == site.id && !lost_ids.include?(r.device_id) }
                    .filter_map { |r| (d = r.device) && d.removed_at.nil? && !d.disabled && entry(d, d.last_contact_at || r.updated_at, ctx, r, now) }
                    .sort_by(&:name)
      SiteReport.new(site: site, pending: entries, repaired: back)
    end
    Report.new(sites: list, day: day, ran: state(tenant)["repaired_on"] == day.iso8601)
  end

  def entry(device, since, ctx, repair, now)
    cause = cause(device, ctx)
    Entry.new(device: device, since: since, local_at: device.last_seen_at, cloud_at: (device.cloud_seen_at if device.local_address?),
              cause: cause, need: need(device, cause, ctx), repair: repair, critical: critical?(device), fresh: since > now - FRESH)
  end

  # Causa provável pela regra da Saúde dos aparelhos que se aplica.
  def cause(device, ctx)
    return "integration_down" if device.integration_id && ctx.down_integration_ids.include?(device.integration_id)
    return "hub_down" if ctx.hub_down?(device)
    return "ip_changed" if Diagnostics::Fixes::ApplyIp.new_host(device)

    "offline"
  end

  # O que precisa da pessoa: texto fixo por causa e driver (chave em signal_report.need.*).
  def need(device, cause, ctx)
    return cause unless cause == "offline"
    return "cloud" if ctx.cloud_sees?(device)
    return "pair" if device.battery_point_id || PAIRED_DRIVERS.include?(device.driver)
    return "lan" if device.local_address?

    "power"
  end
end
