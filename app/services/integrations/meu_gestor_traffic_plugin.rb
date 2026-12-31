module Integrations
  # Meu Gestor · Movimento da loja (minhasuite/issues#325): a câmera da porta conta as entradas (FootTraffic) e, de hora
  # em hora, o MA manda ao Gestor quantas pessoas entraram em cada hora fechada (POST /api/v1/foot_traffic). Só sai
  # número por hora: nenhuma imagem, rosto nem identificador de pessoa. É à parte da integração dos chamados
  # (MeuGestorPlugin): outra chave, com o escopo `foot_traffic:write`, e técnico ou dono do local configura.
  #
  # Passos: endereço (já vem o do Meu Gestor) e chave; conectar lê as lojas da empresa (GET /api/v1/stores, que a
  # mesma chave libera) e, na tela seguinte, o técnico escolhe a loja de destino e os pontos que contam. Sem loja,
  # nada sai. A chave fica cifrada em `credentials` e nunca vai para tela, flash, log, trace nem AuditEvent.
  #
  # Envio (MeuGestorTrafficJob, posto na fila pelo `tick` aos 3 min de cada hora): as horas fechadas das últimas 48 h,
  # uma linha por hora (zero inclusive), desde o começo da contagem. Se o último envio que deu certo é mais velho
  # (servidor sem internet), manda desde ele, até 7 dias, em lotes de 200 horas. O Gestor substitui a hora repetida.
  class MeuGestorTrafficPlugin < Plugin
    describe key: "meu_gestor_traffic", title: "Meu Gestor · Movimento da loja", icon: "users",
             description: "Conta as entradas da loja pela câmera da porta e manda ao Meu Gestor as entradas por hora. Só o número sai daqui, nunca imagem."
    texts en: { title: "Meu Gestor · Store traffic", description: "Counts store entries with the door camera and sends hourly entries to Meu Gestor. Only the number leaves this server, never images." },
          es: { title: "Meu Gestor · Movimiento de la tienda", description: "Cuenta las entradas de la tienda con la cámara de la puerta y envía a Meu Gestor las entradas por hora. Solo sale el número, nunca imágenes." }

    DEFAULT_URL = "https://meugestor.minhasuite.com".freeze
    HTTPS = MeuGestorPlugin::HTTPS
    RECENT = 48.hours
    MAX_BACK = 7.days
    BATCH = 200
    SEND_MINUTE = 3 # depois da hora fechar (e longe do minuto 0, onde tudo roda)

    class HttpError < MeuGestorPlugin::HttpError; end

    class << self
      def roomless? = true
      def custom_sync? = true
      def inventory(_integration) = []

      # "Sincronizar" relê as lojas.
      def sync!(integration)
        load_stores!(integration)
        integration.save!
        integration.ok!
        { found: 0, fresh: 0, removed: 0, keys: 0 }
      end

      def setup(site, form)
        integration = new_integration(site, name: title, poll_s: 0)
        error = configure(integration, form) and return outcome(:form, alert: error)
        load_stores!(integration)
        integration.save!
        integration.ok!
        outcome(:connect, integration: integration, notice: I18n.t("meu_gestor_traffic.flash.connected"))
      rescue Integrations::Error => e
        outcome(:form, alert: I18n.t("meu_gestor_traffic.flash.test_failed", error: e.message))
      end

      # Editar: endereço e chave (vazio mantém o guardado), loja e pontos.
      def login(integration, form)
        error = configure(integration, form) and return outcome(:connect, integration: integration, alert: error)
        load_stores!(integration)
        error = choose(integration, form) and return outcome(:connect, integration: integration, alert: error)
        integration.save!
        integration.ok!
        outcome(:connect, integration: integration, notice: I18n.t("meu_gestor_traffic.flash.saved"))
      rescue Integrations::Error => e
        outcome(:connect, integration: integration, alert: I18n.t("meu_gestor_traffic.flash.test_failed", error: e.message))
      end

      # → texto do erro ou nil.
      def configure(integration, form)
        url = form[:url].to_s.strip.chomp("/").presence || integration.settings["url"].presence || DEFAULT_URL
        return I18n.t("meu_gestor.errors.need_https") unless url.match?(HTTPS)

        key = form[:api_key].to_s.strip
        integration.credentials = integration.secrets.merge("api_key" => key).to_json if key.present?
        return I18n.t("meu_gestor_traffic.errors.need_key") if integration.secrets["api_key"].blank?

        integration.settings = integration.settings.merge("url" => url)
        nil
      end

      # Loja e pontos do formulário. Loja precisa estar na lista lida do Gestor; ponto, ser do local e servir.
      def choose(integration, form)
        settings = integration.settings
        if form.key?(:store_id)
          store = stores(integration).find { _1["id"] == form[:store_id].to_s }
          return I18n.t("meu_gestor_traffic.errors.store") if form[:store_id].present? && store.nil?

          settings = settings.merge("store_id" => store&.dig("id"), "store_name" => store&.dig("name"))
        end
        if form.key?(:point_ids)
          allowed = FootTraffic.candidates(integration.site).to_h { |p, _| [ p.id, true ] }
          ids = Array(form[:point_ids]).map(&:to_s).select { allowed[_1] }.uniq
          settings = settings.merge("point_ids" => ids)
        end
        # A contagem começa quando há loja e ponto; o envio nunca manda hora de antes disso.
        settings["counting_since"] ||= Time.current.iso8601 if settings["store_id"].present? && Array(settings["point_ids"]).any?
        integration.settings = settings
        nil
      end

      # Lojas da empresa no Gestor ([{id, name}]), guardadas em settings para a tela.
      def load_stores!(integration)
        data = Array(call(integration, "GET", "/stores")["data"]).select { _1.is_a?(Hash) && _1["id"].present? }
        list = data.map { { "id" => _1["id"].to_s, "name" => _1["name"].to_s.squish.first(80) } }
        integration.settings = integration.settings.merge("stores" => list)
      end

      def stores(integration) = Array(integration.settings["stores"])
      def store_id(integration) = integration.settings["store_id"].presence
      def point_ids(integration) = Array(integration.settings["point_ids"])
      # Sem ponto escolhido não manda: horas zeradas tirariam o Gestor do "Ligue a contagem" sem nada contando.
      def ready?(integration) = store_id(integration).present? && point_ids(integration).any? && integration.secrets["api_key"].present?

      # A cada minuto (RunSchedulesJob): aos 3 min de cada hora, põe na fila o envio de cada integração pronta.
      def tick(now)
        return unless now.min == SEND_MINUTE

        ActsAsTenant.without_tenant do
          Integration.where(driver: driver).where("settings ->> 'store_id' <> ''").pluck(:id).each { MeuGestorTrafficJob.perform_later(_1) }
        end
      end

      # Horas a mandar agora: [começo da hora no fuso do local, ...], só fechadas.
      def hours_to_send(integration, now = Time.current)
        zone = FootTraffic.zone(integration.site)
        to = now.in_time_zone(zone).beginning_of_hour
        from = to - RECENT
        sent = time(integration.settings["sent_through"])
        from = sent if sent && sent < from
        from = [ from, to - MAX_BACK ].max
        since = time(integration.settings["counting_since"])
        from = [ from, since.in_time_zone(zone).beginning_of_hour ].max if since
        hours = []
        hour = from.in_time_zone(zone).beginning_of_hour
        while hour < to
          hours << hour
          hour += 1.hour
        end
        hours
      end

      # Manda as horas em lotes; cada lote que deu certo avança `sent_through`. Erro sobe (o job grava).
      def deliver!(integration, now = Time.current)
        hours = hours_to_send(integration, now)
        return 0 if hours.empty?

        counts = FootTrafficHour.where(integration_id: integration.id, starts_at: hours.first..hours.last).pluck(:starts_at, :entries)
                                .to_h { |at, n| [ at.to_i, n ] }
        hours.each_slice(BATCH) do |batch|
          rows = batch.map { { starts_at: _1.iso8601, entries: counts[_1.to_i] || 0 } }
          call(integration, "POST", "/foot_traffic", { store_id: store_id(integration), hours: rows })
          integration.merge_settings!(sent_through: (batch.last + 1.hour).iso8601)
        end
        hours.size
      end

      # Pedido ao Gestor → corpo JSON. A chave vai só no cabeçalho; o erro nunca leva o corpo nem a chave.
      def call(integration, method, path, body = nil)
        url = "#{integration.settings['url'].to_s.chomp('/')}/api/v1#{path}"
        headers = { "X-Api-Key" => integration.secrets["api_key"].to_s, "Accept" => "application/json", "Content-Type" => "application/json" }
        res = SafeHttp.request(method, url, headers: headers, body: body&.to_json, timeout: 15)
        return MeuGestorPlugin.parse(res.body) if res.status.between?(200, 299)
        raise Integrations::Error, I18n.t("meu_gestor.errors.unavailable", status: res.status) if res.status == 429 || res.status >= 500

        raise HttpError.new(status_message(res.status), status: res.status)
      rescue SafeHttp::Error => e
        raise Integrations::Error, I18n.t("meu_gestor.errors.network", error: e.message.truncate(120))
      end

      def status_message(status)
        case status
        when 401 then I18n.t("meu_gestor.errors.unauthorized")
        when 403 then I18n.t("meu_gestor_traffic.errors.forbidden")
        when 404 then I18n.t("meu_gestor_traffic.errors.not_found")
        when 422 then I18n.t("meu_gestor_traffic.errors.refused")
        else I18n.t("meu_gestor.errors.status", status: status)
        end
      end

      def time(text)
        text.present? ? Time.zone.parse(text.to_s) : nil
      rescue ArgumentError
        nil
      end
    end
  end
end
