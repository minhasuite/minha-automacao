module Notifications
  module DailyDiagnosis
    # Fatos de um local para o diagnóstico do resumo diário, montados direto do banco: só agregados de até 7 dias,
    # horário em faixas de BAND_H horas no fuso do local, sem dado sensível. Cada sujeito (ponto ou aparelho) leva
    # o id e o nome (passado pelo Sensitive.scrub). Entram:
    # - quedas e voltas por ponto (Event `quality`), contadas por faixa de hora em 24 h e em 7 dias;
    # - comandos `failed` e `skipped` por ponto (Command), em 7 dias;
    # - achados não silenciados da Saúde dos aparelhos (Diagnostics.run): só regra, severidade e sujeito (o texto
    #   do achado fica de fora: o IpChanged traz IP); fora os de informação (sem área, canal sem nome: não são
    #   problema, como na Saúde) e os de integração (não têm ponto nem aparelho);
    # - do servidor (ServerVitals, só o que ele guarda): a temperatura atual e a última queda de rede ou
    #   desligamento, se caiu nos 7 dias.
    # No máximo MAX_SUBJECTS sujeitos, os de mais ocorrências, para o prompt não crescer sem limite.
    class Facts
      PERIOD = 7.days
      RECENT = 24.hours
      BAND_H = 2
      MAX_SUBJECTS = 40
      MAX_FINDINGS = 5
      DOWN = %w[unavailable error].freeze

      attr_reader :site, :now

      def initialize(site, now: Time.current)
        @site = site
        @now = now
        @zone = ActiveSupport::TimeZone[site.timezone.to_s] || Notifications.zone(site.tenant, site.id)
      end

      # {"period_days", "timezone", "hour_bands", "subjects" => [...], "server" => {...}?}.
      def to_h
        @to_h ||= {
          "period_days" => (PERIOD / 1.day).to_i, "timezone" => @zone.tzinfo.name, "hour_band_h" => BAND_H,
          "subjects" => subjects, "server" => server
        }.compact
      end

      def empty? = to_h["subjects"].empty? && to_h["server"].nil?

      # Ids que a leitura pode citar: os pontos e aparelhos do local e, se houver fato dele, o servidor.
      def point_ids = @point_ids ||= site.points.pluck(:id).to_set
      def device_ids = @device_ids ||= site.devices.pluck(:id).to_set
      def server? = to_h.key?("server")

      private

      def subjects
        items = Hash.new { |h, k| h[k] = { "type" => k[0], "id" => k[1] } }
        quality(items)
        commands(items)
        findings(items)
        return [] if items.empty?

        names!(items)
        items.values.sort_by { |s| [ -weight(s), s["name"].to_s ] }.first(MAX_SUBJECTS)
      end

      def weight(s) = s["drops_7d"].to_i + s["returns_7d"].to_i + s["failed_commands_7d"].to_i + s["skipped_commands_7d"].to_i + Array(s["findings"]).size

      # Quedas (para indisponível/erro) e voltas (de indisponível/erro para bom) por ponto, faixa de hora e janela.
      def quality(items)
        since = now - RECENT
        band = Event.sanitize_sql_array([ "floor(extract(hour from (events.at AT TIME ZONE 'UTC') AT TIME ZONE ?) / ?)::int", @zone.tzinfo.name, BAND_H ])
        recent = Event.sanitize_sql_array([ "events.at >= ?", since ])
        rows = Event.where(site_id: site.id, kind: "quality", at: (now - PERIOD)..now).where.not(point_id: nil)
                    .group(:point_id, Arel.sql("events.payload->>'to'"), Arel.sql("events.payload->>'from'"), Arel.sql(band), Arel.sql(recent)).count
        rows.each do |(point_id, to, from, b, is_recent), n|
          kind = if DOWN.include?(to) && !DOWN.include?(from) then "drops"
          elsif to == "good" && DOWN.include?(from) then "returns"
          end
          next unless kind

          s = items[[ "point", point_id ]]
          s["#{kind}_7d"] = s["#{kind}_7d"].to_i + n
          bump(s, "#{kind}_by_band_7d", b, n)
          next unless is_recent

          s["#{kind}_24h"] = s["#{kind}_24h"].to_i + n
          bump(s, "#{kind}_by_band_24h", b, n)
        end
        items.each_value { |s| s.each { |k, v| s[k] = v.sort.to_h if k.include?("_by_band_") } }
      end

      def bump(s, key, band, n)
        label = format("%02dh-%02dh", band * BAND_H, (band + 1) * BAND_H)
        (s[key] ||= {})[label] = s[key][label].to_i + n
      end

      def commands(items)
        Command.where(site_id: site.id, status: %w[failed skipped], created_at: (now - PERIOD)..now).group(:point_id, :status).count.each do |(point_id, status), n|
          items[[ "point", point_id ]]["#{status}_commands_7d"] = n
        end
      end

      def findings(items)
        Diagnostics.problems(Diagnostics.run(site, now: now)).each do |f|
          key = case f.subject
          when Point then [ "point", f.subject.id ]
          when Device then [ "device", f.subject.id ]
          end
          next unless key

          list = (items[key]["findings"] ||= [])
          list << { "rule" => f.rule.key, "label" => Sensitive.scrub(f.rule.label), "severity" => f.severity } if list.size < MAX_FINDINGS
        end
      end

      # Nome (e o aparelho do ponto), passado pelo Sensitive.scrub. Sujeito que não é do local sai.
      def names!(items)
        points = site.points.where(id: items.keys.select { |t, _| t == "point" }.map(&:last)).includes(:device).index_by(&:id)
        devices = site.devices.where(id: items.keys.select { |t, _| t == "device" }.map(&:last)).index_by(&:id)
        items.delete_if do |(type, id), s|
          record = type == "point" ? points[id] : devices[id]
          next true unless record

          s["name"] = Sensitive.scrub(record.name)
          s["device"] = Sensitive.scrub(record.device.name) if type == "point" && record.device
          false
        end
      end

      # Do servidor: só com queda nos 7 dias ou temperatura em atenção. A temperatura vai junto, como contexto.
      def server
        state = ServerVitals.state
        temp = state["temp"]
        outage = ServerVitals.last_outage(state)
        to = (Time.zone.parse(outage["to"].to_s) if outage)
        recent = to && to >= now - PERIOD
        return nil unless recent || (temp && temp >= ServerVitals::WARN_C)

        info = { "temperature_c" => temp }
        if recent
          from = Time.zone.parse(outage["from"].to_s)
          info["last_outage"] = { "kind" => outage["kind"], "date" => to.in_time_zone(@zone).to_date.iso8601,
                                  "start_band" => from && format("%02dh-%02dh", from.in_time_zone(@zone).hour / BAND_H * BAND_H, (from.in_time_zone(@zone).hour / BAND_H + 1) * BAND_H),
                                  "minutes" => (outage["seconds"].to_i / 60.0).round }
        end
        info.compact
      rescue StandardError => e
        Rails.logger.warn("[diagnosis] server: #{e.class}: #{e.message}")
        nil
      end
    end
  end
end
