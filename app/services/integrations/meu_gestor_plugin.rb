module Integrations
  # Meu Gestor (minhasuite/issues#319): alerta aberto vira chamado no fluxo "Manutenção" do Gestor, com o
  # responsável e o prazo da fase de lá. Só sai: o MA manda (POST) e o Gestor não chama a casa. A volta
  # (issues#327) também é pedido do MA: o MeuGestorLookupJob consulta a cada 5 min e concluir ou cancelar o chamado
  # no Gestor dá ciente e fecha o alerta aqui, sem devolver evento.
  #
  # O dono informa o endereço https do Gestor e uma chave de integração com o escopo `maintenance:write` (criada lá
  # em Configurações › Integrações). A chave fica cifrada em `credentials` e nunca vai para tela, flash, log, trace
  # nem AuditEvent. Conectar testa a leitura (`GET /maintenance_calls/status`) e gera o `instance_ref` (UUID) da
  # instalação, base da referência do chamado ("ma:<instance_ref>:<alerta>"): duas instalações na mesma empresa do
  # Gestor não colidem. Conectar, editar e desconectar: só o Dono (`owner_only?`).
  #
  # O envio é do MeuGestorCallJob (à parte do aviso do alerta): SafeHttp, Shadow.block! e nova tentativa só pelo
  # Transient (429/502/503/504 ou conexão que nem abriu); 4xx não repete e marca a integração "Com erro".
  class MeuGestorPlugin < Plugin
    describe key: "meu_gestor", title: "Meu Gestor", icon: "briefcase",
             description: "Alerta escolhido abre chamado no fluxo Manutenção do Meu Gestor, com responsável e prazo. Ciente aqui põe o chamado em andamento; concluir ou cancelar o chamado no Gestor fecha o alerta."
    texts en: { title: "Meu Gestor", description: "A chosen alert opens a ticket in the Meu Gestor Maintenance flow, with an owner and a deadline. Acknowledging here moves the ticket to in progress; completing or cancelling it in Meu Gestor closes the alert." },
          es: { title: "Meu Gestor", description: "La alerta elegida abre una solicitud en el flujo Mantenimiento de Meu Gestor, con responsable y plazo. El enterado aquí la pone en curso; concluirla o cancelarla en Meu Gestor cierra la alerta." }

    PATH = "/api/v1/maintenance_calls".freeze
    HTTPS = %r{\Ahttps://[^\s/?#]+(:\d+)?(/[^\s?#]*)?\z}i

    # Recusa do Gestor (4xx): não repete.
    class HttpError < Integrations::Error
      attr_reader :status

      def initialize(message, status:)
        @status = status.to_i
        super(message)
      end
    end

    # Gestor fora do ar ou ocupado (5xx, 429): o Transient decide se repete.
    class BusyError < Integrations::Error
      include Transient::Busy
    end

    class << self
      def owner_only? = true
      def roomless? = true
      def custom_sync? = true
      def inventory(_integration) = []

      # "Sincronizar" refaz o teste de leitura.
      def sync!(integration)
        test!(integration)
        integration.save!
        integration.ok!
        { found: 0, fresh: 0, removed: 0, keys: 0 }
      end

      # A integração Meu Gestor do local, se conectada (endereço, chave e instance_ref); nil = não.
      def connected(site)
        site.integrations.where(driver: driver).order(:created_at).detect do |i|
          i.settings["url"].present? && i.settings["instance_ref"].present? && i.secrets["api_key"].present?
        end
      end

      def setup(site, form)
        integration = new_integration(site, name: "Meu Gestor", poll_s: 0)
        error = configure(integration, form) and return outcome(:form, alert: error)
        test!(integration)
        integration.save!
        integration.ok!
        outcome(:connect, integration: integration, notice: I18n.t("meu_gestor.flash.connected", company: integration.account))
      rescue Integrations::Error => e
        outcome(:form, alert: I18n.t("meu_gestor.flash.test_failed", error: e.message))
      end

      # Editar: campo vazio mantém o guardado (a chave nunca volta para a tela).
      def login(integration, form)
        error = configure(integration, form) and return outcome(:connect, integration: integration, alert: error)
        test!(integration)
        integration.save!
        integration.ok!
        outcome(:connect, integration: integration, notice: I18n.t("meu_gestor.flash.connected", company: integration.account))
      rescue Integrations::Error => e
        outcome(:connect, integration: integration, alert: I18n.t("meu_gestor.flash.test_failed", error: e.message))
      end

      # → texto do erro ou nil.
      def configure(integration, form)
        url = form[:url].to_s.strip.chomp("/").presence || integration.settings["url"].to_s
        return I18n.t("meu_gestor.errors.need_https") unless url.match?(HTTPS)

        key = form[:api_key].to_s.strip
        integration.credentials = integration.secrets.merge("api_key" => key).to_json if key.present?
        return I18n.t("meu_gestor.errors.need_key") if integration.secrets["api_key"].blank?

        integration.settings = integration.settings.merge("url" => url, "instance_ref" => integration.settings["instance_ref"].presence || SecureRandom.uuid)
        nil
      end

      # Teste de leitura: o Gestor tem o fluxo Manutenção e diz o nome da empresa.
      def test!(integration)
        data = call(integration, "GET", "/status")
        company = data.dig("data", "company").to_s.squish.first(80).presence || title
        integration.settings = integration.settings.merge("account" => company)
      end

      # Envio de um evento do alerta: "open" (abre o chamado), "ack" (ciente) ou "resolved" (encerrado sem ciente).
      def deliver!(integration, alert, event)
        if event == "open"
          call(integration, "POST", "", open_payload(integration, alert))
        else
          call(integration, "POST", "/events", { ref: ref(integration, alert), event: event, by: (alert.acked_by&.name if event == "ack") }.compact)
        end
      end

      # Situação dos chamados pelas refs (até 100; a volta, issues#327) → [{ref, closed, outcome, closed_by, ...}].
      # Ref que o Gestor não conhece fica de fora da resposta.
      def lookup!(integration, refs)
        Array(call(integration, "POST", "/lookup", { refs: refs })["data"]).select { _1.is_a?(Hash) }
      end

      def ref(integration, alert) = "ma:#{integration.settings['instance_ref']}:#{alert.id}"

      def open_payload(integration, alert)
        rule = alert.alert_rule
        point = alert.point
        device = point.device
        site = alert.site
        minutes = ((Time.current - (point.changed_at || alert.opened_at)) / 60).floor
        zone = ActiveSupport::TimeZone[site.timezone.to_s] || Time.zone
        { ref: ref(integration, alert), title: rule.name.to_s.first(200), description: rule.body_for(minutes).to_s.first(2000),
          local: [ site.name, (point.area || device.area)&.name ].compact_blank.join(" · "),
          device: [ device.name, point.name ].compact_blank.uniq.join(" · "),
          severity: rule.severity, opened_at: alert.opened_at.in_time_zone(zone).iso8601 }
      end

      # Pedido ao Gestor → corpo JSON. A chave vai só no cabeçalho; o erro nunca leva o corpo da resposta nem a chave.
      def call(integration, method, path = "", body = nil)
        url = "#{integration.settings['url'].to_s.chomp('/')}#{PATH}#{path}"
        headers = { "X-Api-Key" => integration.secrets["api_key"].to_s, "Accept" => "application/json", "Content-Type" => "application/json" }
        res = SafeHttp.request(method, url, headers: headers, body: body&.to_json, timeout: 10)
        return parse(res.body) if res.status.between?(200, 299)

        if res.status == 429 || res.status >= 500
          raise BusyError.new(I18n.t("meu_gestor.errors.unavailable", status: res.status), status: res.status,
                                                                                           retry_after: Transient.parse_retry_after(Array(res.headers["retry-after"]).first))
        end
        raise HttpError.new(status_message(res.status), status: res.status)
      rescue SafeHttp::Error => e
        raise Integrations::Error, I18n.t("meu_gestor.errors.network", error: e.message.truncate(120))
      end

      def status_message(status)
        case status
        when 401 then I18n.t("meu_gestor.errors.unauthorized")
        when 403 then I18n.t("meu_gestor.errors.forbidden")
        when 404 then I18n.t("meu_gestor.errors.not_found")
        else I18n.t("meu_gestor.errors.status", status: status)
        end
      end

      def parse(body)
        JSON.parse(body.to_s)
      rescue JSON::ParserError
        {}
      end
    end
  end
end
