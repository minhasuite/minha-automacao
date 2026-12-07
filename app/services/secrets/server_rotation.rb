module Secrets
  # Troca automática das variáveis do servidor (.env) pelo supervisor (issues#160; docs/segredos.md, "Troca
  # automática"). Só as marcadas `auto` em config/secrets/server_env.list, uma por vez, só o Dono e só com supervisor.
  #
  # O Rails só pede: `POST /system/secrets/rotate` no supervisor, que roda o bin/ma-rotate num container à parte
  # (gera o valor, regrava a linha do .env, ALTER USER na DB_PASSWORD, sobe com os perfis em uso, espera o /up e volta
  # o .env anterior se falhar). O valor novo nasce no servidor e nunca passa por aqui. A exceção é a chave de serviço
  # (`service_key`): o Rails cria a ServiceApiKey nova com os mesmos locais e permissões e manda o token direto ao
  # supervisor, sem tela, log nem params; a antiga só é revogada depois do sucesso.
  #
  # A operação (id, nome, quem pediu, chaves velha/nova; nunca valor) fica em `tenants.settings["secrets"]["operations"]`.
  # A instalação reinicia no meio, então o resultado é aplicado depois, pelo `SecretRotationSyncJob` (a cada minuto),
  # que lê backups/secrets-status.json e aplica cada id uma vez só: `done` grava a data (o mesmo lugar do "Troquei"),
  # o AuditEvent `secret.rotated` e revoga a chave antiga; `rolled_back`/`failed` revogam a nova e nada de data.
  module ServerRotation
    # `status` = código HTTP para a API (422 nome, 503 sem supervisor, 409 já há uma operação em andamento).
    class Error < StandardError
      attr_reader :status, :code

      def initialize(message, status:, code:)
        super(message)
        @status = status
        @code = code
      end
    end

    FINAL = %w[done rolled_back failed].freeze
    STATES = (%w[running] + FINAL).freeze
    # Pedido sem nenhum sinal do script nesse tempo (o container nem subiu): dá por falha e revoga a chave nova.
    STALE_AFTER = 30.minutes
    KEEP = 10
    STATUS_KEYS = %w[id name state step at message apps_failed].freeze

    module_function

    def available? = Apps::Supervisor.configured?
    def status_file = ENV.fetch("SECRETS_STATUS_FILE", "/backups/secrets-status.json")

    # O botão aparece: variável `auto`, com supervisor, definida no .env e, se for chave de serviço, ligada a uma
    # ServiceApiKey ativa desta instalação.
    def rotatable?(tenant, var, env: ENV)
      return false unless var&.auto && available? && env[var.name].present?

      !var.service_key || linked_key(tenant, env[var.name]).present?
    end

    def linked_key(tenant, plain)
      key = ServiceApiKey.find_by_token(plain)
      key if key && key.user&.tenant_id == tenant.id
    end

    # Pede a troca de uma variável. Devolve a operação (sem valor). Levanta Error.
    def start!(tenant, name, user:, env: ENV)
      var = ServerEnvList.find_auto(name)
      raise Error.new(I18n.t("secrets.auto.errors.not_auto"), status: 422, code: :not_auto) unless var
      raise Error.new(I18n.t("secrets.auto.errors.unavailable"), status: 503, code: :supervisor_unavailable) unless available?
      # Aplica antes o resultado final que ainda está no arquivo de status: o pedido novo vai sobrescrevê-lo.
      sync_pending!(tenant)
      raise Error.new(I18n.t("secrets.auto.errors.busy"), status: 409, code: :conflict) if running?(tenant)

      op = { "id" => SecureRandom.uuid, "name" => var.name, "user_id" => user.id.to_s, "requested_at" => Time.current.iso8601 }
      body = { names: [ var.name ], id: op["id"], user_id: op["user_id"] }
      if var.service_key
        old = linked_key(tenant, env[var.name]) or raise Error.new(I18n.t("secrets.auto.errors.no_key"), status: 422, code: :not_auto)
        new_key, plain = ServiceApiKey.issue(old.user, name: old.name, scopes: old.scopes, site_ids: old.site_ids, expires_at: old.expires_at)
        op.merge!("old_key_id" => old.id.to_s, "new_key_id" => new_key.id.to_s)
        body[:value] = plain
      end

      save_operation!(tenant, op)
      begin
        Apps::Supervisor.request(:post, "/system/secrets/rotate", body, timeout: 120)
      rescue Apps::Supervisor::Error => e
        new_key&.revoke!
        drop_operation!(tenant, op["id"])
        raise Error.new(e.message, status: e.status == 409 ? 409 : 503, code: e.status == 409 ? :conflict : :supervisor_unavailable)
      end
      Rails.logger.info("[segredos] troca automática de #{var.name} pedida (#{op['id']})")
      op.slice("id", "name", "requested_at").merge("state" => "running", "step" => "queued")
    end

    # Arquivo de status do bin/ma-rotate, só com as chaves conhecidas (o script nunca escreve valor).
    def file_status
      path = status_file
      data = File.exist?(path) ? JSON.parse(File.read(path)) : {}
      data.is_a?(Hash) && STATES.include?(data["state"]) ? data.slice(*STATUS_KEYS) : {}
    rescue JSON::ParserError, SystemCallError
      {}
    end

    def operations(tenant) = Secrets.settings(tenant)["operations"].is_a?(Hash) ? Secrets.settings(tenant)["operations"] : {}

    # A última troca desta instalação, para a tela e a API: andamento enquanto roda, resultado depois.
    def last(tenant, status: file_status)
      op = operations(tenant).values.max_by { _1["requested_at"].to_s } or return nil
      base = op.slice("id", "name", "requested_at")
      if status["id"] == op["id"]
        base.merge(status.slice("state", "step", "at", "message")).merge("apps_failed" => Array(status["apps_failed"]))
      elsif op["result"]
        base.merge("state" => op["result"], "step" => op["step"], "at" => op["applied_at"], "message" => op["message"], "apps_failed" => Array(op["apps_failed"]))
      else
        base.merge("state" => "running", "step" => "queued", "apps_failed" => [])
      end
    end

    def running?(tenant) = last(tenant)&.dig("state") == "running"

    # Aplica o resultado da operação do arquivo de status (uma vez só por id) e dá por falha o pedido que nunca começou.
    def sync!(now: Time.current)
      status = file_status
      ActsAsTenant.without_tenant do
        Tenant.find_each do |tenant|
          next if operations(tenant).empty?

          ActsAsTenant.with_tenant(tenant) { sync_tenant!(tenant, status, now) }
        end
      end
    end

    # Sob demanda (tela e GET da API): se o arquivo já tem o resultado final de uma operação ainda não aplicada,
    # aplica agora, para a lista não mostrar "Sem data" até o job do minuto seguinte. Idempotente como o sync!.
    def sync_pending!(tenant, status: file_status)
      return unless FINAL.include?(status["state"])
      return unless (op = operations(tenant)[status["id"]]) && !op["result"]

      sync_tenant!(tenant, status, Time.current)
    end

    def sync_tenant!(tenant, status, now)
      tenant.with_lock do
        operations(tenant).each_value do |op|
          next if op["result"]

          if status["id"] == op["id"] && FINAL.include?(status["state"])
            apply!(tenant, op, status)
          elsif status["id"] != op["id"] && Time.zone.parse(op["requested_at"].to_s).to_i < (now - STALE_AFTER).to_i
            apply!(tenant, op, { "state" => "failed", "step" => "start", "message" => I18n.t("secrets.auto.never_started") })
          end
        end
      end
    end

    def apply!(tenant, op, status)
      if status["state"] == "done"
        Secrets.record_server_date!(tenant, op["name"], Time.zone.today)
        Secrets.audit!(tenant, User.find_by(id: op["user_id"]), "secret.rotated", "env-#{op['name']}")
        ServiceApiKey.find_by(id: op["old_key_id"])&.revoke! if op["old_key_id"]
      elsif op["new_key_id"]
        ServiceApiKey.find_by(id: op["new_key_id"])&.revoke!
      end
      done = op.merge("result" => status["state"], "step" => status["step"], "message" => status["message"],
                      "apps_failed" => Array(status["apps_failed"]), "applied_at" => Time.current.iso8601)
      Secrets.patch!(tenant, "operations" => operations(tenant).merge(op["id"] => done))
      Rails.logger.info("[segredos] troca automática de #{op['name']}: #{status['state']} (#{op['id']})")
    end

    def save_operation!(tenant, op)
      ops = operations(tenant).merge(op["id"] => op)
      keep = ops.values.sort_by { _1["requested_at"].to_s }.last(KEEP).map { _1["id"] }
      Secrets.patch!(tenant, "operations" => ops.slice(*keep))
    end

    def drop_operation!(tenant, id)
      Secrets.patch!(tenant.reload, "operations" => operations(tenant).except(id))
    end

    # Formato da API (sem valor).
    def as_api(info)
      return nil unless info

      { id: info["id"], name: info["name"], state: info["state"], step: info["step"], requested_at: info["requested_at"],
        at: info["at"], message: info["message"], apps_failed: info["apps_failed"] || [] }
    end
  end
end
