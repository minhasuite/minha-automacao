module Health
  # Verificações que vêm com o produto. Nenhuma é da casa: leem integrações,
  # aparelhos, fila, backup, disco e sombra de qualquer instalação.
  module Checks
    # Contas de serviço (Alexa, Tuya, Xiaomi...): status, último ok e erro.
    class Integrations < Check
      describe key: "integrations", label: "Integrações", icon: "link"
      texts "pt-BR" => { empty: "Nenhuma integração", reconfigure: "Reconfigurar", synced: "%{name}: varredura pedida." },
            en: { label: "Integrations", empty: "No integrations", reconfigure: "Reconfigure", synced: "%{name}: scan requested." },
            es: { label: "Integraciones", empty: "Ninguna integración", reconfigure: "Reconfigurar", synced: "%{name}: escaneo solicitado." }

      def self.items(tenant)
        list = Integration.includes(:site).order(:name).to_a
        return [ item(key: "none", status: "ok", title: text(:empty)) ] if list.empty?

        list.map do |i|
          status = { "error" => "error", "pending" => "warn" }.fetch(i.status, "ok")
          fix = { label: text(:reconfigure), url: Rails.application.routes.url_helpers.connect_integration_path(i) } if status != "ok" && i.plugin&.reconfigurable?
          item(key: i.id, status: status, title: "#{i.name} (#{i.site.name})", at: i.last_ok_at, fix: fix,
               detail: [ i.status_label, (text(:last_ok, at: I18n.l(i.last_ok_at, format: :short)) if i.last_ok_at), i.last_error ].compact.join(" · "))
        end
      end

      # Um clique: varrer de novo a conta (o mesmo "Sincronizar agora" da lista).
      def self.repair(_tenant, key)
        integration = Integration.find_by(id: key) or return nil
        ::Integrations.start_sync!(integration)
        text(:synced, name: integration.name)
      end
    end

    # Aparelhos sem sinal ou parados e pontos sem leitura, por local.
    class Devices < Check
      describe key: "devices", label: "Aparelhos e pontos", icon: "chip"
      texts "pt-BR" => { offline: "%{site}: aparelhos sem sinal", all_ok: "Todos respondendo", stale: "%{site}: aparelhos sem atualizar",
                         fresh: "Leituras em dia", points: "%{site}: pontos sem sinal", unavailable: "%{n} ponto(s) indisponível(is)", more: " e mais %{n}", see: "Ver aparelhos" },
            en: { label: "Devices and points", offline: "%{site}: devices offline", all_ok: "All responding", stale: "%{site}: devices not updating",
                  fresh: "Readings up to date", points: "%{site}: points offline", unavailable: "%{n} point(s) unavailable", more: " and %{n} more", see: "See devices" },
            es: { label: "Dispositivos y puntos", offline: "%{site}: dispositivos sin señal", all_ok: "Todos responden", stale: "%{site}: dispositivos sin actualizar",
                  fresh: "Lecturas al día", points: "%{site}: puntos sin señal", unavailable: "%{n} punto(s) no disponible(s)", more: " y %{n} más", see: "Ver dispositivos" }
      OFFLINE_ALERT = 1.hour

      def self.items(_tenant)
        Site.order(:name).flat_map do |site|
          devices = site.devices.listed.where(disabled: false, removed_at: nil)
          offline = devices.where(status: %w[offline error]).order(:name).to_a
          stale = devices.where("poll_s > 0 AND last_seen_at < now() - make_interval(secs => poll_s * 3)").order(:name).to_a
          points = site.points.where(quality: "unavailable", disabled: false, hidden: false).count
          long = offline.any? { |d| d.last_seen_at.nil? || d.last_seen_at < OFFLINE_ALERT.ago }
          see = { label: text(:see), url: Rails.application.routes.url_helpers.site_devices_path(site) }
          # Sem sinal não avisa daqui: só o relatório das 08:00 (SignalReport).
          [ item(key: "#{site.id}:offline", status: offline.empty? ? "ok" : (long ? "error" : "warn"), title: text(:offline, site: site.name), fix: (see if offline.any?), quiet: true,
                 detail: offline.empty? ? text(:all_ok) : "#{offline.size}: #{names(offline, since: true)}"),
            item(key: "#{site.id}:stale", status: stale.empty? ? "ok" : "warn", title: text(:stale, site: site.name), fix: (see if stale.any?),
                 detail: stale.empty? ? text(:fresh) : "#{stale.size}: #{names(stale)}"),
            item(key: "#{site.id}:points", status: points.zero? ? "ok" : "warn", title: text(:points, site: site.name),
                 detail: points.zero? ? text(:none) : text(:unavailable, n: points)) ]
        end
      end

      # `since`: o último contato de cada um ("Portão (há 7 dias)"); no aparelho com IP é o local, nunca o da nuvem.
      def self.names(list, since: false)
        now = Time.current
        shown = list.first(5).map { |d| since && d.last_seen_at ? "#{d.name} (#{Diagnostics::Rule.ago(d.last_seen_at, now)})" : d.name }
        shown.join(", ") + (list.size > 5 ? text(:more, n: list.size - 5) : "")
      end
    end

    # Fila do Solid Queue (do servidor, não da instalação): trabalhador vivo, atraso e falhas.
    class Queues < Check
      describe key: "queues", label: "Fila de tarefas", icon: "clock"
      texts "pt-BR" => { queue: "Fila", other: "Fora do Solid Queue neste ambiente (%{adapter})", worker: "Trabalhador", running: "Rodando",
                         dead: "Sem sinal há mais de 5 min", delay: "Atraso", oldest: "Tarefa mais antiga esperando: %{s} s · agendadas atrasadas: %{late}",
                         failed_24: "Falhas em 24 h", failures: "%{n} tarefa(s) falharam (%{kept} guardadas)" },
            en: { label: "Job queue", queue: "Queue", other: "Not on Solid Queue in this environment (%{adapter})", worker: "Worker", running: "Running",
                  dead: "No heartbeat for over 5 min", delay: "Delay", oldest: "Oldest job waiting: %{s} s · scheduled jobs running late: %{late}",
                  failed_24: "Failures in 24 h", failures: "%{n} job(s) failed (%{kept} kept)" },
            es: { label: "Cola de tareas", queue: "Cola", other: "Fuera de Solid Queue en este entorno (%{adapter})", worker: "Trabajador", running: "En ejecución",
                  dead: "Sin señal hace más de 5 min", delay: "Retraso", oldest: "Tarea más antigua esperando: %{s} s · programadas atrasadas: %{late}",
                  failed_24: "Fallas en 24 h", failures: "%{n} tarea(s) fallaron (%{kept} guardadas)" }
      DELAY_WARN = 2.minutes
      # Tarefa pronta esperando mais que isso = trabalhador parado (o Reliability::Watchdog avisa de fora do worker).
      DELAY_ERROR = 5.minutes
      HEARTBEAT = 5.minutes

      def self.items(_tenant)
        return [ item(key: "adapter", status: "ok", title: text(:queue), detail: text(:other, adapter: adapter)) ] unless adapter == "solid_queue"

        oldest = SolidQueue::ReadyExecution.minimum(:created_at)
        late = SolidQueue::ScheduledExecution.where(scheduled_at: ...DELAY_WARN.ago).count
        delay = oldest ? Time.current - oldest : 0
        failed = SolidQueue::FailedExecution.where(created_at: 24.hours.ago..).count
        alive = SolidQueue::Process.where(kind: "Worker", last_heartbeat_at: HEARTBEAT.ago..).exists?
        [ item(key: "worker", status: alive ? "ok" : "error", title: text(:worker), detail: alive ? text(:running) : text(:dead)),
          item(key: "delay", status: delay > DELAY_ERROR ? "error" : (delay > DELAY_WARN || late.positive? ? "warn" : "ok"), title: text(:delay),
               detail: text(:oldest, s: delay.round, late: late)),
          item(key: "failed", status: failed.positive? ? "error" : "ok", title: text(:failed_24),
               detail: failed.positive? ? text(:failures, n: failed, kept: SolidQueue::FailedExecution.count) : text(:none)) ]
      end

      def self.adapter = ActiveJob::Base.queue_adapter_name.to_s
    end

    # Último dump local, cópia externa e teste de restauração (G20).
    class Backup < Check
      describe key: "backup", label: "Backup", icon: "download"
      texts "pt-BR" => { daily: "Cópia diária no servidor", last: "Última: %{at}", no_dir: "Sem pasta de backup neste servidor", offsite: "Cópia fora de casa",
                         not_set: "Não configurada (docs/backup.md)", last_at: "última %{at}", restore: "Teste de restauração", no_offsite: "Sem cópia externa",
                         restore_wait: "Ainda não rodou (domingo, 5h)" },
            en: { label: "Backup", daily: "Daily copy on the server", last: "Latest: %{at}", no_dir: "No backup folder on this server", offsite: "Off-site copy",
                  not_set: "Not set up (docs/backup.md)", last_at: "latest %{at}", restore: "Restore test", no_offsite: "No off-site copy",
                  restore_wait: "Hasn't run yet (Sunday, 5 AM)" },
            es: { label: "Respaldo", daily: "Copia diaria en el servidor", last: "Última: %{at}", no_dir: "No hay carpeta de respaldo en este servidor",
                  offsite: "Copia fuera de casa", not_set: "No configurada (docs/backup.md)", last_at: "última %{at}", restore: "Prueba de restauración",
                  no_offsite: "Sin copia externa", restore_wait: "Todavía no se ejecutó (domingo, 5 h)" }

      def self.items(_tenant)
        local = ::Integrations::SystemPlugin.last_backup
        s = ::Backups.status
        [ item(key: "local", status: local.nil? ? "warn" : (local < ::Integrations::SystemPlugin::BACKUP_LATE.ago ? "error" : "ok"), at: local,
               title: text(:daily), detail: local ? text(:last, at: I18n.l(local, format: :short)) : text(:no_dir)),
          offsite(s), restore(s) ]
      end

      def self.offsite(s)
        return item(key: "offsite", status: "warn", title: text(:offsite), detail: text(:not_set)) unless ::Backups.configured?

        at = ::Backups.time("uploaded_at")
        detail = [ s["destination"], (text(:last_at, at: I18n.l(at, format: :short)) if at), (text(:failed, error: s["error"]) if s["error"]) ].compact.join(" · ")
        item(key: "offsite", status: ::Backups.offsite_ok? ? "ok" : "error", title: text(:offsite), at: at, detail: detail.presence || text(:not_run))
      end

      def self.restore(s)
        return item(key: "restore", status: "warn", title: text(:restore), detail: text(:no_offsite)) unless ::Backups.configured?

        at = ::Backups.time("restored_at")
        status = if ::Backups.restore_ok? then "ok"
        elsif s["restore_error"] then "error"
        else "warn"
        end
        detail = [ (text(:last_ok, at: I18n.l(at, format: :short)) if at), (text(:failed, error: s["restore_error"]) if s["restore_error"]) ].compact.join(" · ")
        item(key: "restore", status: status, title: text(:restore), at: at, detail: detail.presence || text(:restore_wait))
      end
    end

    class Disk < Check
      describe key: "disk", label: "Disco", icon: "archive"
      texts "pt-BR" => { unreadable: "Não deu para ler", usage: "%{used}% usado · %{free} GB livres" },
            en: { label: "Disk", unreadable: "Couldn't read it", usage: "%{used}% used · %{free} GB free" },
            es: { label: "Disco", unreadable: "No se pudo leer", usage: "%{used}% usado · %{free} GB libres" }

      def self.items(_tenant)
        d = ::Integrations::SystemPlugin.disk
        return [ item(key: "disk", status: "warn", title: label, detail: text(:unreadable)) ] unless d

        status = d[:used] >= 90 ? "error" : (d[:used] >= 80 ? "warn" : "ok")
        [ item(key: "disk", status: status, title: label, detail: text(:usage, used: d[:used], free: d[:free])) ]
      end
    end

    # Sinais vitais do servidor (ServerVitals, 24/11/2026): temperatura, internet e a última queda.
    class Server < Check
      describe key: "server", label: "Servidor", icon: "chip"
      texts "pt-BR" => { temp: "Temperatura", temp_detail: "%{temp} °C (atenção a partir de %{warn} °C, desliga perto de 114 °C)",
                         no_sensor: "Sem sensor de temperatura", internet: "Internet", online: "Conectado", offline: "Sem internet desde %{since}",
                         outage: "Última queda", profile: "Perfil: %{name}", leve: "leve", padrao: "padrão",
                         profile_detail: "Para trocar, rode o instalador de novo com MA_PERFIL=%{other}",
                         profile_hot: "O servidor está esquentando: o perfil leve gasta menos (rode o instalador de novo com MA_PERFIL=leve)" },
            en: { label: "Server", temp: "Temperature", temp_detail: "%{temp} °C (warning from %{warn} °C, shuts down near 114 °C)",
                  no_sensor: "No temperature sensor", internet: "Internet", online: "Connected", offline: "Offline since %{since}",
                  outage: "Last outage", profile: "Profile: %{name}", leve: "light", padrao: "standard",
                  profile_detail: "To change it, run the installer again with MA_PERFIL=%{other}",
                  profile_hot: "The server is running hot: the light profile uses less (run the installer again with MA_PERFIL=leve)" },
            es: { label: "Servidor", temp: "Temperatura", temp_detail: "%{temp} °C (atención desde %{warn} °C, se apaga cerca de 114 °C)",
                  no_sensor: "Sin sensor de temperatura", internet: "Internet", online: "Conectado", offline: "Sin internet desde %{since}",
                  outage: "Última caída", profile: "Perfil: %{name}", leve: "ligero", padrao: "estándar",
                  profile_detail: "Para cambiarlo, ejecute el instalador de nuevo con MA_PERFIL=%{other}",
                  profile_hot: "El servidor se está calentando: el perfil ligero gasta menos (ejecute el instalador de nuevo con MA_PERFIL=leve)" }
      PROFILES = %w[leve padrao].freeze

      def self.items(_tenant)
        s = ::ServerVitals.state
        temp = ::ServerVitals.temperature
        level = ::ServerVitals.level(temp)
        list = [ item(key: "temp", status: level, title: text(:temp),
                      detail: temp ? text(:temp_detail, temp: temp, warn: ::ServerVitals::WARN_C) : text(:no_sensor)),
                 profile_item(hot: level != "ok") ]
        if s.key?("online")
          down = s["down_since"] && Time.zone.parse(s["down_since"])
          list << item(key: "internet", status: s["online"] ? "ok" : "error", title: text(:internet),
                       detail: s["online"] ? text(:online) : text(:offline, since: I18n.l(down || Time.current, format: :short)))
        end
        if (o = ::ServerVitals.last_outage(s))
          recent = Time.zone.parse(o["to"]) > ::ServerVitals::RECENT.ago
          list << item(key: "outage", status: recent ? "warn" : "ok", title: text(:outage), at: Time.zone.parse(o["to"]),
                       detail: ::ServerVitals.last_outage_text(s))
        end
        list
      end

      # Perfil do instalador (MA_PERFIL no .env, docs/instalacao.md): só informa; vazio ou desconhecido = padrão.
      def self.profile = PROFILES.include?(ENV["MA_PERFIL"].to_s.strip) ? ENV["MA_PERFIL"].strip : "padrao"

      def self.profile_item(hot:)
        name = profile
        detail = hot && name == "padrao" ? text(:profile_hot) : text(:profile_detail, other: (PROFILES - [ name ]).first)
        item(key: "profile", status: "ok", title: text(:profile, name: text(name.to_sym)), detail: detail)
      end
    end

    # Câmeras e DVR (issues#140): conexões que o go2rtc tem abertas agora com câmera/DVR, por aparelho, e quem
    # consome (`Cameras::Load`). Stream com produtor e sem consumidor em leituras com 5 min ou mais de distância
    # fica em atenção (o caso a pegar: RTSP aberto no DVR sem ninguém). Sem GO2RTC_URL ou sem câmera, nada.
    class CameraLoad < Check
      describe key: "cameras", label: "Câmeras e DVR", icon: "video-camera"
      KINDS = %w[person recording preload frame].freeze
      texts "pt-BR" => { total: "Conexões abertas agora", total_detail: "%{active} com câmera ou DVR · %{idle} sem consumidor",
                         none: "Nenhuma conexão aberta com câmera ou DVR", device_detail: "%{active} aberta(s): %{who}",
                         idle: "%{n} sem consumidor", idle_long: "%{n} sem consumidor há %{min} min ou mais",
                         person: "%{n} pessoa(s) ao vivo", recording: "%{n} gravação(ões)", preload: "%{n} pré-carga(s)", frame: "%{n} quadro(s)",
                         offline_title: "go2rtc", offline: "Fora do ar: sem leitura das conexões" },
            en: { label: "Cameras and DVR", total: "Open connections now", total_detail: "%{active} with a camera or DVR · %{idle} with no viewer",
                  none: "No open connection with a camera or DVR", device_detail: "%{active} open: %{who}",
                  idle: "%{n} with no viewer", idle_long: "%{n} with no viewer for %{min}+ min",
                  person: "%{n} person(s) live", recording: "%{n} recording(s)", preload: "%{n} preload(s)", frame: "%{n} snapshot(s)",
                  offline_title: "go2rtc", offline: "Down: connections can't be read" },
            es: { label: "Cámaras y DVR", total: "Conexiones abiertas ahora", total_detail: "%{active} con cámara o DVR · %{idle} sin consumidor",
                  none: "Ninguna conexión abierta con cámara o DVR", device_detail: "%{active} abierta(s): %{who}",
                  idle: "%{n} sin consumidor", idle_long: "%{n} sin consumidor hace %{min} min o más",
                  person: "%{n} persona(s) en vivo", recording: "%{n} grabación(es)", preload: "%{n} precarga(s)", frame: "%{n} imagen(es)",
                  offline_title: "go2rtc", offline: "Caído: sin lectura de las conexiones" }

      def self.items(_tenant, now: Time.current)
        return [] unless ::Drivers::Go2rtc.url

        points = ::Point.where(capability: "stream", disabled: false).includes(:device).to_a
        return [] if points.empty?

        list = ::Cameras::Load.streams(points)
        ::Cameras::Load.forget_idle(points, list)
        stale = list.select { |st| ::Cameras::Load.idle_too_long?(st, now: now) }.map(&:name)
        total = item(key: "total", status: stale.any? ? "warn" : "ok", title: text(:total),
                     detail: list.empty? ? text(:none) : text(:total_detail, active: list.size, idle: list.count(&:idle?)))
        [ total ] + list.group_by { |st| st.point.device }.sort_by { |d, _| d.name.to_s }.map { |device, streams| device_item(device, streams, stale) }
      rescue ::Drivers::Go2rtc::Error
        [ item(key: "go2rtc", status: "error", title: text(:offline_title), detail: text(:offline)) ]
      end

      def self.device_item(device, streams, stale)
        tally = streams.flat_map(&:consumers).tally
        who = KINDS.filter_map { |k| text(k.to_sym, n: tally[k]) if tally[k].to_i.positive? }
        long = streams.count { |st| stale.include?(st.name) }
        idle = streams.count(&:idle?) - long
        who << text(:idle, n: idle) if idle.positive?
        who << text(:idle_long, n: long, min: (::Cameras::Load::IDLE_WARN / 60).to_i) if long.positive?
        item(key: "device:#{device.id}", status: long.positive? ? "warn" : "ok", title: device.name,
             detail: text(:device_detail, active: streams.size, who: who.join(", ")))
      end
    end

    # Versão e tempo no ar (deste processo).
    class Runtime < Check
      describe key: "runtime", label: "Versão e tempo no ar", icon: "information-circle"
      texts "pt-BR" => { dev: "desenvolvimento", version: "Versão", up_since: "No ar desde" },
            en: { label: "Version and uptime", dev: "development", version: "Version", up_since: "Up since" },
            es: { label: "Versión y tiempo activo", dev: "desarrollo", version: "Versión", up_since: "Activo desde" }

      def self.items(_tenant)
        version = ENV["APP_VERSION"].presence&.first(12) || text(:dev)
        [ item(key: "version", status: "ok", title: text(:version), detail: "#{version} · Ruby #{RUBY_VERSION} · Rails #{Rails.version}"),
          item(key: "uptime", status: "ok", title: text(:up_since), at: BOOTED_AT,
               detail: "#{I18n.l(BOOTED_AT, format: :short)} (#{uptime(Time.current - BOOTED_AT)})") ]
      end

      def self.uptime(seconds)
        d, rest = seconds.to_i.divmod(86_400)
        h, rest = rest.divmod(3600)
        [ ("#{d} d" if d.positive?), ("#{h} h" if d.positive? || h.positive?), "#{rest / 60} min" ].compact.join(" ")
      end
    end

    # Sombra (F10): resultado da última comparação de cada local.
    class Shadow < Check
      describe key: "shadow", label: "Sombra", icon: "moon"
      texts "pt-BR" => { waiting: "Em sombra, sem comparação ainda", on: "Em sombra", off: "Fora da sombra", last: "%{state} · última comparação %{at}: ",
                         clean: "sem divergência", diverge: "%{n} divergência(s)", none_site: "Nenhum local em sombra" },
            en: { label: "Shadow", waiting: "In shadow, no comparison yet", on: "In shadow", off: "Out of shadow", last: "%{state} · last comparison %{at}: ",
                  clean: "no differences", diverge: "%{n} difference(s)", none_site: "No place in shadow" },
            es: { label: "Sombra", waiting: "En sombra, todavía sin comparación", on: "En sombra", off: "Fuera de la sombra", last: "%{state} · última comparación %{at}: ",
                  clean: "sin diferencias", diverge: "%{n} diferencia(s)", none_site: "Ningún lugar en sombra" }
      DIVERGENT = %w[different missing extra].freeze

      def self.items(_tenant)
        Site.order(:name).filter_map do |site|
          report = ShadowReport.where(site_id: site.id).recent.first
          on = ::Shadow.site?(site)
          next unless report || on

          next item(key: site.id, status: "warn", title: site.name, detail: text(:waiting)) unless report

          div = divergences(report)
          item(key: site.id, status: div.zero? ? "ok" : "warn", title: site.name, at: report.created_at,
               detail: text(:last, state: text(on ? :on : :off), at: I18n.l(report.created_at, format: :short)) +
                       (div.zero? ? text(:clean) : text(:diverge, n: div)))
        end.presence || [ item(key: "none", status: "ok", title: label, detail: text(:none_site)) ]
      end

      def self.divergences(report) = DIVERGENT.sum { |k| report.summary[k].to_i }
    end

    # Confiabilidade (docs/confiabilidade.md): aparelhos sem sinal há mais de
    # `dead_device_hours` (a automação já não comanda; só informa), ponto com
    # comandos falhando em seguida, automação falhando/interrompida em
    # seguida e pico de comandos com falha. Os itens com erro viram aviso
    # diário (um por problema) pelo HealthCheckJob, menos o de aparelho sem
    # sinal (`quiet`: assunto do relatório das 08:00, SignalReport).
    class Reliability < Check
      describe key: "reliability", label: "Confiabilidade", icon: "shield-check"
      texts "pt-BR" => { dead: "%{site}: aparelhos sem sinal há mais de %{h} h", none_dead: "Nenhum", skipped: "automações não os comandam (pessoas ainda podem)",
                         point: "%{name}: %{n} comandos seguidos falharam", automation: "%{name}: %{n} execuções seguidas sem concluir",
                         last_error: "último erro: %{error}", streaks: "Falhas seguidas", streaks_ok: "Nenhum ponto ou automação falhando em seguida",
                         spike: "Comandos com falha na última hora", spike_detail: "%{n} falharam (limite %{max})", see: "Ver" },
            en: { label: "Reliability", dead: "%{site}: devices without signal for over %{h} h", none_dead: "None", skipped: "automations skip them (people can still try)",
                  point: "%{name}: %{n} commands failed in a row", automation: "%{name}: %{n} runs in a row didn't finish",
                  last_error: "last error: %{error}", streaks: "Repeated failures", streaks_ok: "No point or automation failing repeatedly",
                  spike: "Failed commands in the last hour", spike_detail: "%{n} failed (limit %{max})", see: "See" },
            es: { label: "Confiabilidad", dead: "%{site}: dispositivos sin señal hace más de %{h} h", none_dead: "Ninguno", skipped: "las automatizaciones no los comandan (las personas aún pueden)",
                  point: "%{name}: %{n} comandos seguidos fallaron", automation: "%{name}: %{n} ejecuciones seguidas sin concluir",
                  last_error: "último error: %{error}", streaks: "Fallas seguidas", streaks_ok: "Ningún punto o automatización fallando seguido",
                  spike: "Comandos con falla en la última hora", spike_detail: "%{n} fallaron (límite %{max})", see: "Ver" }
      # Comandos com falha numa hora a partir do qual é pico.
      SPIKE = 10
      RUN_FAILURES = %w[failed interrupted].freeze

      def self.items(tenant)
        dead(tenant) + streaks(tenant) + [ spike ]
      end

      def self.dead(tenant)
        hours = ::Reliability.setting(:dead_device_hours, tenant)
        Site.order(:name).map do |site|
          list = ::Reliability.dead_devices(site)
          detail = list.empty? ? text(:none_dead) : "#{list.first(8).map { |d, s| "#{d.name} (#{::Reliability.duration_text(s)})" }.join(', ')} · #{text(:skipped)}"
          item(key: "#{site.id}:dead", status: list.empty? ? "ok" : "warn", title: text(:dead, site: site.name, h: hours), detail: detail, quiet: true,
               fix: ({ label: text(:see), url: url.site_devices_path(site, situacao: "offline") } if list.any?))
        end
      end

      def self.streaks(tenant)
        n = ::Reliability.streak(tenant)
        list = failing_points(n).map do |point, error|
          item(key: "point:#{point.id}", status: "error", title: text(:point, name: point.name, n: n), detail: text(:last_error, error: error.to_s.truncate(150)),
               fix: { label: text(:see), url: url.point_path(point) })
        end
        list += failing_automations(n).map do |automation, error|
          item(key: "automation:#{automation.id}", status: "error", title: text(:automation, name: automation.name, n: n),
               detail: text(:last_error, error: error.to_s.truncate(150)), fix: { label: text(:see), url: url.automation_automation_runs_path(automation) })
        end
        list.presence || [ item(key: "streaks", status: "ok", title: text(:streaks), detail: text(:streaks_ok)) ]
      end

      # Pontos com falha nas últimas 24 h cujos `n` últimos comandos que chegaram ao fim falharam.
      def self.failing_points(n)
        ids = ::Command.where(status: "failed", created_at: 24.hours.ago..).distinct.pluck(:point_id)
        Point.where(id: ids).order(:name).filter_map do |point|
          last = ::Command.where(point_id: point.id, status: %w[confirmed failed expired]).order(created_at: :desc).limit(n).pluck(:status, :error)
          [ point, last.first[1] ] if last.size == n && last.all? { |s, _| s == "failed" }
        end
      end

      # Automações com falha/interrupção nas últimas 24 h cujas `n` últimas execuções terminadas falharam.
      def self.failing_automations(n)
        ids = AutomationRun.real.where(status: RUN_FAILURES, finished_at: 24.hours.ago..).distinct.pluck(:automation_id)
        Automation.where(id: ids).order(:name).filter_map do |a|
          last = AutomationRun.real.where(automation_id: a.id, shadow: false).where.not(finished_at: nil).where.not(status: %w[skipped cancelled loop])
                              .order(finished_at: :desc).limit(n).pluck(:status, :error)
          [ a, last.first[1] ] if last.size == n && last.all? { |s, _| RUN_FAILURES.include?(s) }
        end
      end

      def self.spike
        n = ::Command.where(status: "failed", created_at: 1.hour.ago..).count
        item(key: "spike", status: n >= SPIKE ? "error" : "ok", title: text(:spike), detail: text(:spike_detail, n: n, max: SPIKE))
      end

      def self.url = Rails.application.routes.url_helpers
    end

    # Pontes de exposição (Matter…): fora do ar, aguardando pareamento ou pareada com N controladores.
    # Só a ponte ligada pela tela ou com algo exposto; sem isso, nenhum item. Lê a situação que o
    # serviço manda (`::Bridges.status`, expira em STATUS_TTL), sem caso por ponte.
    class Bridges < Check
      describe key: "bridges", label: "Pontes de exposição", icon: "chip"
      texts "pt-BR" => { title: "Ponte %{name}", down: "Fora do ar: o serviço da ponte não deu sinal nos últimos minutos.", waiting: "Aguardando pareamento",
                         paired_one: "Pareada com 1 controlador", paired: "Pareada com %{n} controladores", open: "Abrir a ponte" },
            en: { label: "Exposure bridges", title: "%{name} bridge", down: "Offline: the bridge service hasn't reported in the last few minutes.", waiting: "Waiting to be paired",
                  paired_one: "Paired with 1 controller", paired: "Paired with %{n} controllers", open: "Open the bridge" },
            es: { label: "Puentes de exposición", title: "Puente %{name}", down: "Fuera de línea: el servicio del puente no dio señal en los últimos minutos.", waiting: "Esperando emparejamiento",
                  paired_one: "Emparejado con 1 controlador", paired: "Emparejado con %{n} controladores", open: "Abrir el puente" }

      def self.items(tenant)
        ::Bridges.plugins.filter_map do |bridge|
          site_id = BridgeExposure.where(bridge: bridge.key).pick(:site_id)
          next unless bridge.enabled?(tenant) || site_id

          site = Site.find_by(id: site_id) || Site.order(:name).first
          fix = { label: text(:open), url: Rails.application.routes.url_helpers.site_bridge_path(site, bridge.key) } if site
          st = ::Bridges.status(bridge, tenant)
          title = text(:title, name: bridge.title)
          at = Time.zone.parse(st["at"].to_s) if st && st["at"].present?
          if st.nil?
            item(key: bridge.key, status: "error", title: title, detail: text(:down), fix: fix)
          elsif !ActiveModel::Type::Boolean.new.cast(st["commissioned"])
            item(key: bridge.key, status: "warn", title: title, detail: text(:waiting), fix: fix, at: at)
          else
            item(key: bridge.key, status: "ok", title: title, detail: paired(st["fabrics"].to_i), at: at)
          end
        end
      end

      def self.paired(n) = n == 1 ? text(:paired_one) : text(:paired, n: n)
    end

    # O que falta para trocar o Home Assistant (ou outro sistema) por este (docs/cutover.md). Só informa.
    class Cutover < Check
      describe key: "cutover", label: "Pronto para a troca", icon: "check-circle", alerts: false
      texts en: { label: "Ready to switch" }, es: { label: "Listo para el cambio" }

      def self.items(tenant) = ::Cutover.items(tenant)
    end
  end
end
