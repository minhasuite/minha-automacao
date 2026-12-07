module Integrator
  # O resumo que a instalação manda para a central (só contagens e situações; ver o topo de `Integrator`).
  # Reaproveita o que já existe: Saúde (`Health.run`), integração Sistema, `ServerVitals`, backups e versão.
  # Schema 2 (issues#144): `update` = o resultado da última atualização ({state, tag, at}, sem passo nem mensagem),
  # para a central contar a falha da beta no piloto. A central aceita o schema 1 (sem o bloco).
  module Report
    SCHEMA = 2
    UPDATE_ENDED = %w[done rolled_back failed].freeze

    module_function

    def build(now: Time.current)
      tenants = ActsAsTenant.without_tenant { Tenant.all.to_a }
      system = Integrations::SystemPlugin
      vitals = ServerVitals.state
      backup = Backups.status
      {
        "schema" => SCHEMA,
        "at" => now.iso8601,
        "version" => { "tag" => Updates.current_tag, "commit" => Updates.current_commit, "channel" => Updates.channel },
        "server" => {
          "temp" => ServerVitals.temperature, "cpu" => system.cpu, "memory" => system.memory, "disk" => system.disk&.slice(:used, :free),
          "host_up_since" => system.booted_at&.iso8601, "app_up_since" => system::STARTED_AT.iso8601,
          "online" => vitals.fetch("online", true), "last_outage" => ServerVitals.last_outage(vitals)&.slice("kind", "from", "to", "seconds"),
          "queue_late" => queue_late
        },
        "backup" => {
          "local_at" => system.last_backup&.iso8601, "offsite_configured" => Backups.configured?, # só o sim/não (LGPD)
          "offsite_at" => backup["uploaded_at"], "offsite_error" => backup["error"].present?,
          "restored_at" => backup["restored_at"], "restore_ok" => (Backups.restore_ok?(now) if backup["restored_at"])
        },
        "health" => health(tenants),
        "house" => house(tenants, now),
        "update" => update,
        # issues#143: situação do acesso remoto (off, starting, running, manual, other, offline) e a url do túnel da
        # central; nada de token, IP ou nome.
        "remote" => RemoteAccess.report(tenants.min_by { |t| [ t.created_at, t.id ] })
      }
    end

    # Fim da última atualização (pelo botão ou sozinha) ou nil (nenhuma, ou rodando). Só situação, versão e hora.
    def update(st = Updates.status)
      return nil unless UPDATE_ENDED.include?(st["state"])

      { "state" => st["state"], "tag" => st["to"].to_s.split(":").last.presence, "at" => st["at"] }
    end

    # Situação de cada verificação da Saúde (a pior entre as empresas) e quantos itens com problema; sem os textos.
    # Sem "Serviços" (issues#154): ela lê stats de todos os containers e só roda quando a tela ou a API pedem.
    def health(tenants)
      keys = Health.checks.map(&:key) - [ Health::Checks::Services.key ]
      tenants.flat_map { |t| Health.run(t, only: keys) }.group_by { |r| r.check.key }.to_h do |key, results|
        items = results.flat_map(&:items).reject(&:ignored)
        [ key, { "status" => Health.worst(items.map(&:status)), "problems" => items.count(&:problem?) } ]
      end
    end

    def house(tenants, now)
      ActsAsTenant.without_tenant do
        ids = tenants.map(&:id)
        since = now - 24.hours
        { "sites" => Site.where(tenant_id: ids).count, "devices" => Device.where(tenant_id: ids, disabled: false).count,
          "points_unavailable" => Point.where(tenant_id: ids, quality: "unavailable", disabled: false, hidden: false).count,
          "commands_24h" => Command.where(tenant_id: ids).where(created_at: since..).count,
          "commands_failed_24h" => Command.where(tenant_id: ids, status: "failed").where(created_at: since..).count,
          "runs_failed_24h" => AutomationRun.where(tenant_id: ids, status: "failed", dry_run: false).where(created_at: since..).count,
          "ai_errors_24h" => AiCall.where(tenant_id: ids, status: "error").where(created_at: since..).count,
          # issues#147: só a contagem dos alertas do vigia (SecurityWatch), sem IP, nome nem detalhe (LGPD).
          "security_24h" => AuditEvent.where(tenant_id: ids).where("action LIKE 'security.%'").where(created_at: since..).count }.merge(cameras(ids))
      end
    end

    # issues#140: conexões abertas com câmeras/DVR no servidor (produtor RTSP ativo no go2rtc) e as sem consumidor.
    # Só os dois números (nada de IP, URL ou nome de câmera); nil sem GO2RTC_URL ou com o go2rtc fora do ar.
    def cameras(tenant_ids)
      load = Cameras::Load.totals(Point.where(tenant_id: tenant_ids, capability: "stream", disabled: false).to_a)
      { "camera_producers" => load&.dig(:active), "camera_producers_idle" => load&.dig(:idle) }
    end

    # Comandos esperando a fila há mais de 1 minuto (worker parado ou atolado).
    def queue_late
      ActsAsTenant.without_tenant { Command.where(status: "pending").where(created_at: ...1.minute.ago).count }
    end
  end
end
