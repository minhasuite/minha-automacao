module Integrations
  # Meu Gestor · Horário da loja (minhasuite/issues#329): o horário de funcionamento e os feriados da loja, cadastrados
  # no Meu Gestor (GET /api/v1/stores/:id/opening, parte 1 em issues#324), viram o ponto "Loja aberta" (liga/desliga só
  # leitura) e a agenda "Feriados da loja" no aparelho da integração. As automações usam os blocos que já existem
  # (Ponto está / Ponto mudou e Há evento agora / Evento começou): "movimento fora do horário dispara o alarme".
  #
  # Passos: endereço (já vem o do Meu Gestor) e chave com `people:read` ou `shifts:read`; conectar lê as lojas
  # (GET /api/v1/stores) e o técnico escolhe a loja (com uma só, ela já vem escolhida). A chave fica cifrada em
  # `credentials` e nunca vai para tela, flash, log, trace nem AuditEvent.
  #
  # Leitura (MeuGestorHoursJob, na fila aos 7 e aos 37 min de cada hora, e no Sincronizar): de hoje a hoje+30 no fuso do
  # local; os intervalos (ISO com offset) e o fim da janela lida ficam em `settings["opening"]`. O `tick` de cada minuto
  # só compara Time.current com esses instantes, sem HTTP, e chama Point#report! quando o valor ou a situação mudam.
  # Sem horário no Gestor, ou com a janela lida vencida (sem conexão há dias), o ponto fica indisponível com valor nil:
  # nunca "desligado", que passaria em "está desligado" e dispararia o alarme com a loja aberta.
  class MeuGestorHoursPlugin < Plugin
    describe key: "meu_gestor_hours", title: "Meu Gestor · Horário da loja", icon: "clock",
             description: "Traz do Meu Gestor o horário e os feriados da loja: o ponto Loja aberta e a agenda Feriados da loja, para automações do tipo \"movimento fora do horário dispara o alarme\"."
    texts en: { title: "Meu Gestor · Store hours", description: "Brings the store hours and holidays from Meu Gestor: the Store open point and the Store holidays calendar, for automations like \"motion after hours sets off the alarm\"." },
          es: { title: "Meu Gestor · Horario de la tienda", description: "Trae de Meu Gestor el horario y los feriados de la tienda: el punto Tienda abierta y la agenda Feriados de la tienda, para automatizaciones como \"movimiento fuera de horario dispara la alarma\"." }

    DEFAULT_URL = "https://meugestor.minhasuite.com".freeze
    HTTPS = MeuGestorPlugin::HTTPS
    DAYS = 30 # o Gestor aceita até 31 (Stores::Opening::MAX_DAYS)
    READ_MINUTE = 7 # aos 7 e aos 37 min (a cada 30 min, longe do minuto 0, onde tudo roda)

    class HttpError < MeuGestorPlugin::HttpError; end

    class << self
      def roomless? = true
      def custom_sync? = true
      def inventory(_integration) = []

      # "Sincronizar" (SyncIntegrationJob, na fila): relê as lojas e o horário.
      def sync!(integration)
        load_stores!(integration)
        integration.save!
        read!(integration) if ready?(integration)
        integration.ok!
        { found: 0, fresh: 0, removed: 0, keys: 0 }
      rescue Integrations::Error => e
        integration.error!(e)
        raise
      end

      def setup(site, form)
        integration = new_integration(site, name: title, poll_s: 0)
        error = configure(integration, form) and return outcome(:form, alert: error)
        load_stores!(integration)
        list = stores(integration)
        integration.settings = integration.settings.merge("store_id" => list.first["id"], "store_name" => list.first["name"]) if list.size == 1
        integration.save!
        integration.ok!
        first_read(integration, I18n.t(ready?(integration) ? "meu_gestor_hours.flash.connected_store" : "meu_gestor_hours.flash.connected"))
      rescue Integrations::Error => e
        outcome(:form, alert: I18n.t("meu_gestor_hours.flash.test_failed", error: e.message))
      end

      # Editar: endereço e chave (vazio mantém a guardada) e loja.
      def login(integration, form)
        error = configure(integration, form) and return outcome(:connect, integration: integration, alert: error)
        load_stores!(integration)
        error = choose(integration, form) and return outcome(:connect, integration: integration, alert: error)
        integration.save!
        integration.ok!
        first_read(integration, I18n.t("meu_gestor_hours.flash.saved"))
      rescue Integrations::Error => e
        outcome(:connect, integration: integration, alert: I18n.t("meu_gestor_hours.flash.test_failed", error: e.message))
      end

      # Com loja: cria o aparelho e já lê o horário, para a tela mostrar a situação. Sem loja (desmarcada), o ponto que
      # já existe fica indisponível na hora, sem esperar o tick.
      def first_read(integration, notice)
        unless ready?(integration)
          apply!(integration)
          return outcome(:connect, integration: integration, notice: notice)
        end

        device_for(integration)
        read!(integration)
        outcome(:connect, integration: integration, notice: notice)
      rescue Integrations::Error => e
        outcome(:connect, integration: integration, alert: I18n.t("meu_gestor_hours.flash.read_failed", error: e.message))
      end

      # → texto do erro ou nil.
      def configure(integration, form)
        url = form[:url].to_s.strip.chomp("/").presence || integration.settings["url"].presence || DEFAULT_URL
        return I18n.t("meu_gestor.errors.need_https") unless url.match?(HTTPS)

        key = form[:api_key].to_s.strip
        integration.credentials = integration.secrets.merge("api_key" => key).to_json if key.present?
        return I18n.t("meu_gestor.errors.need_key") if integration.secrets["api_key"].blank?

        integration.settings = integration.settings.merge("url" => url)
        nil
      end

      # Loja do formulário: só vale id que está na lista lida do Gestor. Trocar de loja apaga o horário da anterior.
      def choose(integration, form)
        return nil unless form.key?(:store_id)

        store = stores(integration).find { _1["id"] == form[:store_id].to_s }
        return I18n.t("meu_gestor_hours.errors.store") if form[:store_id].present? && store.nil?

        settings = integration.settings.merge("store_id" => store&.dig("id"), "store_name" => store&.dig("name"))
        settings = settings.except("opening") if settings["store_id"] != integration.settings["store_id"]
        integration.settings = settings
        nil
      end

      # Lojas da empresa no Gestor ([{id, name}]), guardadas em settings para a tela.
      def load_stores!(integration)
        data = Array(call(integration, "/stores")["data"]).select { _1.is_a?(Hash) && _1["id"].present? }
        list = data.map { { "id" => _1["id"].to_s, "name" => _1["name"].to_s.squish.first(80) } }
        integration.settings = integration.settings.merge("stores" => list)
      end

      def stores(integration) = Array(integration.settings["stores"])
      def store_id(integration) = integration.settings["store_id"].presence
      def ready?(integration) = store_id(integration).present? && integration.secrets["api_key"].present?

      # Lê o horário de hoje a hoje+30 (fuso do local), guarda e aplica. Erro sobe; o horário guardado continua valendo
      # até o fim da janela lida.
      def read!(integration, now = Time.current)
        zone = zone(integration)
        from = now.in_time_zone(zone).to_date
        to = from + DAYS
        path = "/stores/#{CGI.escape(store_id(integration).to_s)}/opening?from=#{from.iso8601}&to=#{to.iso8601}"
        opening = parse_opening(call(integration, path)["data"], zone, to, now)
        integration.merge_settings!(opening: opening)
        Calendars.store!(device_for(integration).points.find_by!(capability: "calendar"), holiday_events(integration), now)
        apply!(integration, now)
        integration.ok!
        opening
      rescue Integrations::Error => e
        integration.error!(e)
        # Loja que não existe mais no Gestor: o horário guardado era dela e deixa de valer na hora.
        integration.merge_settings!(opening: nil) if e.is_a?(HttpError) && e.status == 404
        apply!(integration, now)
        raise
      end

      # Corpo do /opening → o que fica guardado. Formato inesperado = sem dado válido (erro, como sem conexão).
      def parse_opening(data, zone, to, now)
        raise Integrations::Error, I18n.t("meu_gestor_hours.errors.invalid") unless data.is_a?(Hash) && [ true, false ].include?(data["configured"])

        gestor_zone = ActiveSupport::TimeZone[data["timezone"].to_s] || zone
        intervals = Array(data["intervals"]).map do |i|
          s = strict_time(i.is_a?(Hash) && i["starts_at"])
          e = strict_time(i.is_a?(Hash) && i["ends_at"])
          raise Integrations::Error, I18n.t("meu_gestor_hours.errors.invalid") unless s && e && s < e

          { "starts_at" => s.iso8601, "ends_at" => e.iso8601 }
        end
        holidays = Array(data["closed_days"]).filter_map do |d|
          next unless d.is_a?(Hash) && d["reason"] == "holiday"

          date = Date.iso8601(d["date"].to_s)
          { "date" => date.iso8601, "name" => d["name"].to_s.squish.first(80).presence }
        rescue Date::Error
          nil
        end
        { "configured" => data["configured"], "intervals" => intervals.sort_by { _1["starts_at"] }, "holidays" => holidays,
          "valid_until" => gestor_zone.local(to.year, to.month, to.day).advance(days: 1).iso8601, "read_at" => now.iso8601 }
      end

      # Feriados (dia inteiro, no fuso do local) para a agenda.
      def holiday_events(integration)
        zone = zone(integration)
        Array(opening(integration)["holidays"]).filter_map do |h|
          day = zone.parse(h["date"].to_s) or next
          { "summary" => h["name"].presence || I18n.t("meu_gestor_hours.points.holidays"), "start" => day.iso8601,
            "end" => (day + 1.day).iso8601, "all_day" => true }
        end
      end

      # A cada minuto (RunSchedulesJob): vira o ponto pelo que está guardado (sem HTTP) e, aos 7 e 37 min, põe a leitura
      # na fila. Cada integração no tenant dela; uma com erro não derruba as outras.
      def tick(now)
        ActsAsTenant.without_tenant do
          Integration.where(driver: driver).find_each do |integration|
            ActsAsTenant.with_tenant(integration.tenant) do
              apply!(integration, now)
              MeuGestorHoursJob.perform_later(integration.id) if now.min % 30 == READ_MINUTE && ready?(integration)
            rescue StandardError => e
              Rails.error.report(e, handled: true, context: { plugin: name, integration: integration.id })
            end
          end
        end
      end

      # [valor, situação] do ponto "Loja aberta" agora, só pelo guardado.
      def state(integration, now = Time.current)
        o = opening(integration)
        return [ nil, "unavailable" ] unless o["configured"] == true

        until_at = time(o["valid_until"])
        return [ nil, "unavailable" ] if until_at.nil? || now >= until_at

        [ !current_interval(integration, now).nil?, "good" ]
      end

      def apply!(integration, now = Time.current)
        point = open_point(integration) or return
        value, quality = state(integration, now)
        return if point.value == value && point.quality == quality

        point.report!(value, quality: quality, at: now)
      end

      def opening(integration) = integration.settings["opening"].is_a?(Hash) ? integration.settings["opening"] : {}

      # [[início, fim]] guardados, em Time.
      def intervals(integration)
        Array(opening(integration)["intervals"]).filter_map do |i|
          s = time(i["starts_at"])
          e = time(i["ends_at"])
          [ s, e ] if s && e
        end
      end

      # Intervalo de agora, juntando os que encostam (fecha às 12:00 e abre às 12:00 = aberta direto).
      def current_interval(integration, now = Time.current)
        list = intervals(integration)
        found = list.find { |s, e| now >= s && now < e } or return nil
        finish = found[1]
        while (nxt = list.find { |s, e| s <= finish && e > finish })
          finish = nxt[1]
        end
        [ found[0], finish ]
      end

      # Próximas aberturas depois de agora (o intervalo de agora fica de fora).
      def upcoming(integration, now = Time.current, limit: 5)
        intervals(integration).select { |s, _| s > now }.first(limit)
      end

      def next_holidays(integration, now = Time.current, limit: 5)
        today = now.in_time_zone(zone(integration)).to_date.iso8601
        Array(opening(integration)["holidays"]).select { _1["date"].to_s >= today }.first(limit)
      end

      def zone(integration) = ActiveSupport::TimeZone[integration.site.timezone.to_s] || Time.zone

      # Aparelho da integração (sem cômodo) com os dois pontos; nada recebe comando.
      def device_for(integration)
        device = integration.site.devices.find_or_create_by!(driver: "virtual", external_id: "meu_gestor_hours:#{integration.id}") do |d|
          d.name = I18n.t("meu_gestor_hours.device")
          d.integration = integration
          d.manufacturer = "Meu Gestor"
        end
        ensure_point(device, "open", I18n.t("meu_gestor_hours.points.open"), capability: "onoff", writable: false)
        ensure_point(device, "holidays", I18n.t("meu_gestor_hours.points.holidays"), capability: "calendar", history: "none")
        device
      end

      def ensure_point(device, role, name, **attrs)
        device.points.find_by("address->>'role' = ?", role) ||
          device.points.create!(site: device.site, name: name, key: Integrations.unique_key(device.site, device, name), address: { "role" => role }, **attrs)
      end

      def open_point(integration)
        Point.joins(:device).find_by(devices: { integration_id: integration.id, external_id: "meu_gestor_hours:#{integration.id}" }, capability: "onoff")
      end

      # GET no Gestor → corpo JSON. A chave vai só no cabeçalho; o erro nunca leva o corpo nem a chave.
      def call(integration, path)
        url = "#{integration.settings['url'].to_s.chomp('/')}/api/v1#{path}"
        headers = { "X-Api-Key" => integration.secrets["api_key"].to_s, "Accept" => "application/json" }
        res = SafeHttp.request("GET", url, headers: headers, timeout: 15)
        return MeuGestorPlugin.parse(res.body) if res.status.between?(200, 299)
        raise Integrations::Error, I18n.t("meu_gestor.errors.unavailable", status: res.status) if res.status == 429 || res.status >= 500

        raise HttpError.new(status_message(res.status), status: res.status)
      rescue SafeHttp::Error => e
        raise Integrations::Error, I18n.t("meu_gestor.errors.network", error: e.message.truncate(120))
      end

      def status_message(status)
        case status
        when 401 then I18n.t("meu_gestor.errors.unauthorized")
        when 403 then I18n.t("meu_gestor_hours.errors.forbidden")
        when 404 then I18n.t("meu_gestor_hours.errors.not_found")
        else I18n.t("meu_gestor.errors.status", status: status)
        end
      end

      def time(text)
        text.present? ? Time.zone.parse(text.to_s) : nil
      rescue ArgumentError
        nil
      end

      # ISO 8601 com offset (instante absoluto); hora solta ou sem fuso não vale.
      def strict_time(text)
        return nil unless text.is_a?(String) && text.match?(/\A\d{4}-\d\d-\d\dT\d\d:\d\d(:\d\d(\.\d+)?)?(Z|[+-]\d\d:?\d\d)\z/)

        Time.iso8601(text).in_time_zone
      rescue ArgumentError
        nil
      end
    end
  end
end
