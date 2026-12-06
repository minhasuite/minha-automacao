module Diagnostics
  # Quedas e reinícios dos aparelhos de um local num período (regras "Cai e volta" e "Reiniciou" e a
  # parte "Aparelhos instáveis" do resumo diário usam a mesma contagem, para não divergirem).
  #
  # Queda = evento de qualidade de um ponto do aparelho para `unavailable`/`error` seguido da volta a `good`
  # (`stale` não é queda nem fim de queda). Pontos do mesmo aparelho no mesmo minuto = uma queda; queda que
  # voltou em menos de `unstable_min_down_s` não conta; minuto em que `unstable_mass_devices` ou mais
  # aparelhos do local caíram juntos não conta para nenhum (foi servidor, rede ou integração).
  #
  # Reinício = ponto de tempo ligado (`uptime_points` do YAML) cujo valor cai entre duas leituras seguidas,
  # ou, no ponto "ligado desde", valor novo mais de `jitter_s` depois do anterior.
  #
  # Cada método faz uma consulta só para o local inteiro. → {device_id => [instantes, em ordem]}.
  module Drops
    DOWN = %w[unavailable error].freeze

    module_function

    def drops(ctx, range)
      points = ctx.points.index_by(&:id)
      return {} if points.empty?

      rows = Event.where(point_id: points.keys, kind: "quality", at: range)
                  .where("payload->>'to' IN (?)", DOWN + %w[good]).order(:point_id, :at)
                  .pluck(:point_id, :at, Arel.sql("payload->>'to'"))
      intervals = down_intervals(rows, points)
      min_down = ctx.settings["unstable_min_down_s"].to_i
      mass = mass_minutes(intervals, ctx.settings["unstable_mass_devices"].to_i)
      intervals.each_with_object(Hash.new { |h, k| h[k] = [] }) do |(device_id, list), out|
        list.each do |down_at, up_at|
          minute = down_at.change(sec: 0)
          next if up_at.nil? || up_at - down_at < min_down || mass.include?(minute) || out[device_id].include?(minute)

          out[device_id] << minute
        end
      end.transform_values(&:sort).reject { |_id, v| v.empty? }
    end

    # {device_id => [[caiu, voltou|nil], ...]}: uma por ponto que caiu (a volta pode não ter vindo ainda).
    def down_intervals(rows, points)
      open = {}
      rows.each_with_object(Hash.new { |h, k| h[k] = [] }) do |(point_id, at, to), out|
        if DOWN.include?(to)
          out[points[point_id].device_id] << (open[point_id] = [ at, nil ]) unless open.key?(point_id)
        elsif (pair = open.delete(point_id))
          pair[1] = at
        end
      end
    end

    # Minutos em que `limit` ou mais aparelhos diferentes caíram juntos (0 = sem corte).
    def mass_minutes(intervals, limit)
      return Set.new unless limit.positive?

      by_minute = Hash.new { |h, k| h[k] = Set.new }
      intervals.each { |device_id, list| list.each { |down_at, _| by_minute[down_at.change(sec: 0)] << device_id } }
      by_minute.select { |_m, ids| ids.size >= limit }.keys.to_set
    end

    def reboots(ctx, range)
      specs = uptime_points(ctx)
      return {} if specs.empty?

      ids = specs.keys.map { |id| ActiveRecord::Base.connection.quote(id) }.join(", ")
      sql = ActiveRecord::Base.sanitize_sql_array([ <<~SQL.squish, range.begin, range.end ])
        SELECT r.point_id, r.at, r.value, r.prev, r.value_text, r.prev_text
        FROM (SELECT point_id, at, value, value_text, LAG(value) OVER w AS prev, LAG(value_text) OVER w AS prev_text
              FROM readings WHERE at >= ? AND at <= ? AND point_id IN (#{ids})
              WINDOW w AS (PARTITION BY point_id ORDER BY at)) r
        WHERE (r.value IS NOT NULL AND r.prev IS NOT NULL AND r.value < r.prev)
           OR (r.value_text IS NOT NULL AND r.prev_text IS NOT NULL AND r.value_text <> r.prev_text)
      SQL
      ActiveRecord::Base.connection.select_all(sql).each_with_object(Hash.new { |h, k| h[k] = [] }) do |row, out|
        point, spec = specs.fetch(row["point_id"])
        next unless rebooted?(row, spec)

        out[point.device_id] << time(row["at"])
      end.transform_values(&:sort)
    end

    def rebooted?(row, spec)
      return row["value"].present? && row["prev"].present? && row["value"].to_f < row["prev"].to_f unless spec["since"]

      now, before = [ row["value_text"], row["prev_text"] ].map { |v| parse(v) }
      now.present? && before.present? && now - before > spec.fetch("jitter_s", 300).to_i
    end

    # {point_id => [ponto, spec]} dos pontos de tempo ligado dos aparelhos ativos.
    def uptime_points(ctx)
      list = Array(ctx.config["uptime_points"])
      ctx.points.each_with_object({}) do |p, out|
        field = p.address.to_h["field"].to_s
        spec = list.find { |s| field == s["field"].to_s || field.end_with?("_#{s['field']}") } or next
        next unless spec["since"] || Array(spec["units"]).map(&:to_s).include?(p.unit.to_s)

        out[p.id] = [ p, spec ]
      end
    end

    def parse(text)
      Time.zone.parse(text.to_s)
    rescue ArgumentError
      nil
    end

    # O banco guarda UTC sem fuso; o adaptador já devolve Time, mas texto também serve.
    def time(value) = value.is_a?(String) ? Time.find_zone("UTC").parse(value).in_time_zone : value.in_time_zone
  end
end
