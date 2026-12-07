module Secrets
  # Origens do inventário (uma classe por origem, nome em `Secrets::SOURCES`). Cada uma lê o segredo de onde ele já
  # mora e devolve `Secrets::Entry` sem o valor. Nada de `case` por tipo: aparelho pergunta ao driver
  # (`Drivers.klass(...).secret_test`), integração ao plugin (`reconfigurable?`), IA ao provedor.
  module Sources
    # `devices.credential` (local_key da Tuya, token do Xiaomi, senha da câmera/DVR e afins).
    class Devices
      def self.entries(tenant, now)
        Device.includes(:site, :points).order(:name).filter_map do |d|
          driver = Drivers.klass(d.driver)
          present = d.credential.present?
          required = driver.respond_to?(:secret_required?) && driver.secret_required?(d) # driver nil responde false
          next unless present || required

          guided = Secrets::Rotation.guided?(d)
          action = guided ? { label: I18n.t("secrets.actions.rotate"), url: Secrets.routes.settings_secret_rotation_path("device-#{d.id}") }
                          : { label: I18n.t("secrets.actions.device"), url: Secrets.routes.device_path(d) }
          age = d.secret_rotated_at || d.created_at
          Entry.new(key: "device-#{d.id}", name: I18n.t("secrets.names.#{d.driver}", default: I18n.t("secrets.names.device")),
                    source: "device", kind: "device:#{d.driver}", owner: "#{d.name} · #{d.site.name}", rotated_at: d.secret_rotated_at, age_from: age,
                    tail: Secrets.tail(d.credential), action: action, guided: guided,
                    status: Secrets.status_for(tenant, present: present, age_from: age, now: now, used: !d.disabled && d.removed_at.nil?,
                                                       factory: present && d.address["username"].present? && Secrets.factory?(d.address["username"], d.credential)))
        end
      end
    end

    # `integrations.credentials` (contas: cookies, refresh token, senha). Gira pelo Reconfigurar que já existe.
    class Integrations
      def self.entries(tenant, now)
        Integration.includes(:site).order(:name).map do |i|
          present = i.credentials.present?
          reconfigurable = i.plugin&.reconfigurable?
          age = i.secret_rotated_at || i.created_at
          Entry.new(key: "integration-#{i.id}", name: I18n.t("secrets.names.integration"), source: "integration",
                    kind: "integration:#{i.driver}", owner: "#{i.name} (#{i.driver_label}) · #{i.site.name}", rotated_at: i.secret_rotated_at, age_from: age,
                    action: ({ label: I18n.t("secrets.actions.reconfigure"), url: Secrets.routes.connect_integration_path(i) } if reconfigurable),
                    status: Secrets.status_for(tenant, present: present, age_from: age, now: now, used: present || reconfigurable))
        end
      end
    end

    # `ai_accounts.api_key` (Configurações → IA). Troca guiada com o mesmo teste da tela da IA.
    class AiAccounts
      def self.entries(tenant, now)
        AiAccount.order(:provider).filter_map do |a|
          plugin = a.plugin or next
          present = a.api_key.present?
          age = a.secret_rotated_at || a.created_at
          guided = present || plugin.key_required? # provedor sem chave (wyoming, google_translate) e sem chave: nada a trocar
          Entry.new(key: "ai-#{a.provider}", name: I18n.t("secrets.names.ai"), source: "ai", kind: "ai:#{a.provider}", owner: plugin.label,
                    rotated_at: a.secret_rotated_at, age_from: age, tail: Secrets.tail(a.api_key), guided: guided,
                    action: ({ label: I18n.t("secrets.actions.rotate"), url: Secrets.routes.settings_secret_rotation_path("ai-#{a.provider}") } if guided),
                    status: Secrets.status_for(tenant, present: present, age_from: age, now: now, used: a.enabled && (present || plugin.key_required?)))
        end
      end
    end

    # O `secret` cifrado das ações "Chamar HTTP" na DSL (publicada e rascunho). Troca no editor da automação.
    class HttpActions
      def self.entries(tenant, now)
        Automation.includes(:site).order(:name).flat_map do |a|
          # O rascunho copia a definição publicada: a mesma cifra nos dois é um segredo só.
          count = [ a.definition, a.draft ].compact.flat_map { |defn| secrets_in(defn) }.uniq.size
          next [] if count.zero?

          Array.new(count) do |n|
            Entry.new(key: "http-#{a.id}-#{n + 1}", name: I18n.t("secrets.names.http", n: n + 1), source: "http",
                      owner: "#{a.name} · #{a.site.name}", age_from: a.updated_at,
                      action: { label: I18n.t("secrets.actions.automation"), url: Secrets.routes.edit_automation_path(a) },
                      status: Secrets.status_for(tenant, present: true, age_from: a.updated_at, now: now))
          end
        end
      end

      # As cifras ({"enc" => …}) dos nós "http" com segredo na definição (em qualquer profundidade). Só a cifra, nunca o valor.
      def self.secrets_in(node)
        case node
        when Hash
          own = node["type"] == "http" && node["secret"].is_a?(Hash) && node["secret"]["enc"].present? ? [ node["secret"]["enc"] ] : []
          own + node.values.flat_map { secrets_in(_1) }
        when Array then node.flat_map { secrets_in(_1) }
        else []
        end
      end
    end

    # `automations.webhook_token`. Gera outro no editor da automação.
    class Webhooks
      def self.entries(tenant, now)
        Automation.includes(:site).where.not(webhook_token: nil).order(:name).map do |a|
          Entry.new(key: "webhook-#{a.id}", name: I18n.t("secrets.names.webhook"), source: "webhook", owner: "#{a.name} · #{a.site.name}",
                    age_from: a.updated_at, action: { label: I18n.t("secrets.actions.automation"), url: Secrets.routes.edit_automation_path(a) },
                    status: Secrets.status_for(tenant, present: true, age_from: a.updated_at, now: now, used: a.webhook?))
        end
      end
    end

    # Variáveis do servidor (.env) da lista declarada `config/secrets/server_env.list` (a mesma do bin/ma-env).
    # Só lê se existe; a data é a do "troquei" do Dono (`tenants.settings["secrets"]["server"]`); nunca escreve no .env.
    class ServerEnv
      LIST = Rails.root.join("config/secrets/server_env.list")
      Var = Data.define(:name, :secret, :required, :no_expiry, :url)

      def self.vars
        @vars ||= LIST.readlines.filter_map do |line|
          name, kind, *flags = line.sub(/#.*/, "").split
          next if name.blank?

          Var.new(name: name, secret: kind == "secret", required: flags.include?("required"), no_expiry: flags.include?("no_expiry"), url: flags.include?("url"))
        end.freeze
      end

      def self.secrets = vars.select(&:secret)
      def self.names = secrets.map(&:name)

      def self.entries(tenant, now, env: ENV)
        marked = Secrets.settings(tenant)["server"] || {}
        secrets.map do |v|
          present = env[v.name].present?
          date = (Date.iso8601(marked[v.name].to_s) rescue nil)
          age = date&.in_time_zone
          Entry.new(key: "env-#{v.name}", name: v.name, source: "server", kind: "server:#{v.name}", owner: I18n.t("secrets.server.owner"), rotated_at: age, age_from: age,
                    no_expiry: v.no_expiry,
                    status: Secrets.status_for(tenant, present: present, age_from: age, now: now, used: present || v.required, no_expiry: v.no_expiry))
        end
      end
    end
  end
end
