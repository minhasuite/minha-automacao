module Dashboards
  module Widgets
    # Umidade do solo com planta (issues#310): um ponto de umidade do solo (o AY-303Z pelo z2m, `device_class`
    # soil_moisture, em %) desenhado pelo `ss_soil_moisture`/`SsSoilMoisture` do componentes-ui. As faixas são do
    # card: abaixo de `dry` (padrão 15) é seco, a partir de `ok` (padrão 30) é ok e entre os dois é atenção. Sem
    # leitura (valor não numérico ou qualidade ≠ good) = `unknown`, sem `ratio`. A web e o app só desenham.
    class SoilMoistureWidget < Base
      DRY = 15
      OK = 30
      describe type: "soil_moisture", label: "Umidade do solo", icon: "beaker", required: %w[bind], params: %w[dry ok], bind: true
      texts en: { label: "Soil moisture", bad: "“Dry below” and “OK from” are numbers from 0 to 100, with “Dry below” the smaller one" },
            es: { label: "Humedad del suelo", bad: "“Seco por debajo de” y “Bien desde” son números de 0 a 100, con “Seco por debajo de” menor" },
            "pt-BR" => { bad: "“Seco abaixo de” e “Ok a partir de” são números de 0 a 100, com “Seco abaixo de” menor" }

      def self.errors(w)
        given = w.slice("dry", "ok")
        return [] if given.empty?

        ok = given.values.all? { |v| v.is_a?(Numeric) && v.between?(0, 100) } && limits(w).then { |d, o| d < o }
        ok ? [] : [ text(:bad) ]
      end

      def self.limits(w) = [ (w["dry"] || DRY).to_f, (w["ok"] || OK).to_f ]

      def self.band(value, dry, ok)
        if value < dry then "dry"
        elsif value < ok then "warn"
        else "ok"
        end
      end

      def self.data(_r, w, binds)
        point = binds.first
        dry, ok = limits(w)
        v = point&.value
        good = v.is_a?(Numeric) && point.quality == "good"
        [ { "point_ids" => [ point&.id ].compact, "ratio" => (good ? (v.to_f / 100).clamp(0, 1).round(3) : nil),
            "band" => (good ? band(v, dry, ok) : "unknown"), "dry" => number(dry), "ok" => number(ok) }, [] ]
      end

      def self.attrs(p, site = nil) = super.merge("dry" => number(p[:dry]), "ok" => number(p[:ok])).compact
      def self.form = "web/dashboards/widget_forms/soil_moisture"
    end
  end
end
