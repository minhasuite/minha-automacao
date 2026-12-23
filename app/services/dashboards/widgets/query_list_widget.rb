module Dashboards
  module Widgets
    # Lista automática (F5): os pontos do `query` (até 24); os que podem entrar
    # (sem o filtro de estado) são dependência do tempo real.
    #
    # O auto-entities do HA traz mais três coisas, todas opcionais:
    #   `or`      — outras consultas somadas à primeira (cada regra `include` do
    #               HA vira uma; a ordem é a do `sort` da primeira);
    #   `display` — "rows" (lista, o padrão) ou "tiles" (grade de tiles, `columns` 1–4 no computador);
    #   `labels`  — {id do ponto → nome} para o nome que o painel do HA dava.
    class QueryListWidget < Base
      describe type: "query_list", label: "Lista automática", icon: "filter", required: %w[query], params: %w[empty_text display]
      texts en: { label: "Smart list", bad_or: "the extra queries must be a list (up to %{max})", bad_display: "display must be rows or tiles" },
            es: { label: "Lista automática", bad_or: "las consultas extra deben ser una lista (hasta %{max})", bad_display: "la vista debe ser rows o tiles" },
            "pt-BR" => { bad_or: "as consultas a mais precisam ser uma lista (até %{max})", bad_display: "a exibição é rows ou tiles" }

      MAX_OR = 30
      DISPLAYS = %w[rows tiles].freeze

      def self.errors(w)
        e = []
        e << text(:bad_or, max: MAX_OR) if w.key?("or") && !(w["or"].is_a?(Array) && w["or"].size <= MAX_OR && w["or"].all?(Hash))
        e << text(:bad_display) if w.key?("display") && !DISPLAYS.include?(w["display"])
        e << text(:bad_display) if w.key?("columns") && !(w["columns"].is_a?(Integer) && w["columns"].between?(1, 4))
        e << text(:bad_or, max: MAX_OR) if w.key?("labels") && !w["labels"].is_a?(Hash)
        e
      end

      def self.data(r, w, _binds)
        all = matches(r, w)
        shown = all.first(Resolver::LIST_LIMIT)
        shown.each { |p| r.use(p) }
        data = { "point_ids" => shown.map(&:id), "count" => all.size }
        data["signal"] = signal(r, shown) if signal_mode?(w)
        [ data, matches(r, w, with_state: false) ]
      end

      # issues#400 (modo sinal): alguma consulta do widget filtra ou ordena pelo sinal do aparelho.
      def self.signal_mode?(w)
        queries(w).any? { |q| q.key?("signal_below") || Points::Query.list(q["sort"]).any? { |k| k.delete_prefix("-") == "signal" } }
      end

      # % e tom (a régua da tela de rede, Pairing::MapLayout) e a área de cada ponto listado com sinal medido.
      def self.signal(r, points)
        tones = { "weak" => "danger", "fair" => "warn", "good" => "success" }
        points.each_with_object({}) do |p, h|
          lqi = Points::Query.lqi(p) or next
          h[p.id] = { "pct" => Points::Query.signal(p), "tone" => tones[Pairing::MapLayout.tone(lqi)], "area" => r.area(p.effective_area_id)&.name }
        end
      end

      def self.queries(w) = [ w["query"], *Array(w["or"]) ].select { |q| q.is_a?(Hash) }

      # A primeira consulta e as do `or`, sem repetir ponto, na ordem do `sort` da primeira.
      # `per_device` da primeira vale também para a lista somada (issues#400).
      def self.matches(r, w, with_state: true)
        qs = queries(w)
        return r.query(qs.first, with_state: with_state) if qs.size <= 1

        found = r.sort(qs.flat_map { |q| r.query(q, with_state: with_state) }.uniq(&:id), w.dig("query", "sort"))
        Points::Query.on?(w.dig("query", "per_device")) ? r.per_device(found) : found
      end

      # Ideia 14: a lista inteira (sem o corte de 24), com o motivo de cada um.
      def self.drill(r, w, _key) = { "title" => w["label"].presence || I18n.t("dashboards.drill.title"), "points" => matches(r, w) }

      def self.attrs(p, _site = nil)
        q = query(p)
        { "query" => q.presence, "bind" => (p[:bind].presence if q.empty?), "empty_text" => p[:empty_text].presence,
          "display" => (p[:display] if DISPLAYS.include?(p[:display]) && p[:display] != "rows") }
      end

      # Filtros que o formulário mostra; os outros (id, automation, ran_min…) vêm do HA e ficam ao editar.
      FORM_QUERY = %i[capability state tag area device_class quality integration unchanged_min signal_below exclude sort per_device].freeze

      def self.keep(old, new)
        hidden = old["query"].to_h.except(*FORM_QUERY.map(&:to_s))
        new.merge(old.slice("or", "labels", "columns")).merge("query" => hidden.merge(new["query"].to_h).presence).compact
      end

      def self.query(p) = p.fetch(:query, {}).to_h.compact_blank
      def self.form = %w[web/dashboards/widget_forms/query web/dashboards/widget_forms/query_list]
    end
  end
end
