module Health
  module Checks
    # Serviços (issues#154): memória e CPU de cada container do servidor (compose, aplicativos e túnel),
    # pelo supervisor (`GET /system/services`, `Host.services` com cache de 30 s). Só informa: memória
    # alta fica em atenção, nunca erro nem aviso. Sem supervisor (VPS, dev) ou com ele fora do ar, um
    # item só dizendo que não está disponível.
    class Services < Check
      describe key: "services", label: "Serviços", icon: "chart-bar", alerts: false
      texts "pt-BR" => { unavailable: "Não disponível neste servidor", host: "Memória da máquina",
                         host_detail: "%{used} de %{total} MB em uso · %{free} MB livres", usage: "%{mem} MB · %{cpu} % CPU",
                         stopped: "Parado", no_reading: "Sem leitura agora" },
            en: { label: "Services", unavailable: "Not available on this server", host: "Machine memory",
                  host_detail: "%{used} of %{total} MB in use · %{free} MB free", usage: "%{mem} MB · %{cpu} % CPU",
                  stopped: "Stopped", no_reading: "No reading right now" },
            es: { label: "Servicios", unavailable: "No disponible en este servidor", host: "Memoria de la máquina",
                  host_detail: "%{used} de %{total} MB en uso · %{free} MB libres", usage: "%{mem} MB · %{cpu} % CPU",
                  stopped: "Detenido", no_reading: "Sin lectura ahora" }
      # Memória livre abaixo disso (% do total) = atenção no item da máquina.
      FREE_MIN_PCT = 15
      # Serviço usando mais que isso (% do total) = atenção no item dele.
      SERVICE_MAX_PCT = 50

      def self.items(_tenant)
        data = ::Host.services or return [ item(key: "unavailable", status: "ok", title: text(:unavailable)) ]

        total = data.dig("host", "memory_mb").to_f
        rows = Array(data["services"])
        running, stopped = rows.partition { |s| s["state"] == "running" }
        [ host_item(data["host"].to_h), *running.sort_by { |s| [ s["memory_mb"].nil? ? 1 : 0, -s["memory_mb"].to_f, s["name"].to_s ] }.map { |s| service_item(s, total) },
          *stopped.sort_by { |s| s["name"].to_s }.map { |s| item(key: "service:#{s['name']}", status: "ok", title: s["name"].to_s, detail: text(:stopped)) } ].compact
      end

      def self.host_item(host)
        total = host["memory_mb"].to_f
        return nil unless total.positive?

        free = host["memory_free_mb"].to_f
        item(key: "host", status: free < total * FREE_MIN_PCT / 100.0 ? "warn" : "ok", title: text(:host),
             detail: text(:host_detail, used: mb(total - free), total: mb(total), free: mb(free)))
      end

      def self.service_item(svc, total)
        mem = svc["memory_mb"]
        key = "service:#{svc['name']}"
        return item(key: key, status: "ok", title: svc["name"].to_s, detail: text(:no_reading)) if mem.nil?

        cpu = ActiveSupport::NumberHelper.number_to_rounded(svc["cpu_pct"].to_f, precision: 1, strip_insignificant_zeros: true, locale: I18n.locale)
        warn = total.positive? && mem.to_f > total * SERVICE_MAX_PCT / 100.0
        item(key: key, status: warn ? "warn" : "ok", title: svc["name"].to_s, detail: text(:usage, mem: mb(mem), cpu: cpu))
      end

      def self.mb(value) = ActiveSupport::NumberHelper.number_to_delimited(value.to_f.round, locale: I18n.locale)
    end
  end
end
