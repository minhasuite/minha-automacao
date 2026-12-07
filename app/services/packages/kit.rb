module Packages
  # Kit de instalação (issues#129): o manifesto com `fields` (os papéis do kit,
  # no formato do `fields` do `Dashboards::Presets::DataPreset`, mais
  # `suggest`) e itens com `{{ fields.<papel> }}`. O de-para diz qual aparelho
  # adotado faz cada papel; os valores ficam em `Package#field_values`.
  #
  #   { "key": "portao", "label": "Portão", "kind": "point", "required": true,
  #     "filter": { "capability": "contact,gate" }, "suggest": ["portão", "portao", "gate"] }
  #
  # `kind`: point, points ou area. `{{ fields.cameras.2 }}` = o 2º ponto do
  # papel `cameras` (kind points), para um widget que pede um ponto só.
  #
  # Valor de cada papel, nesta ordem: a escolha da IA ("Sugerir com IA",
  # issues#151: `ai`, já filtrada pelo Packages::KitSuggest) → o que veio no
  # pedido (chave presente, mesmo vazia = deixar em branco) → o guardado no
  # pacote, se ainda serve → a sugestão (heurística por nome, sem IA) → o
  # `default`. `origin(role)` diz de onde veio: "ia", "palavras" ou nil. Papel obrigatório
  # vazio bloqueia a instalação; item que depende de papel opcional vazio sai
  # do plano (cada tipo decide pelo `fill`).
  class Kit
    KINDS = %w[point points area].freeze
    MAX_POINTS = 8
    MAX_OPTIONS = 300
    # Item que tem os próprios `fields` (o painel pronto): os marcadores dele não são do kit.
    OWN_FIELDS = %w[preset].freeze
    INDEX = /\{\{\s*fields\.([a-z][a-z0-9_]*)\.(\d{1,2})\s*\}\}/
    Role = Struct.new(:key, :label, :hint, :kind, :required, :filter, :spec, :suggest, :default, keyword_init: true)

    attr_reader :site, :manifest, :given, :stored, :ai

    def self.kit?(manifest) = manifest.to_h["fields"].is_a?(Array) && manifest["fields"].any?

    # Erros do `fields` e dos marcadores (independe do local).
    def self.errors(manifest)
      list = manifest.to_h["fields"]
      return [] if list.nil?
      return [ I18n.t("packages.kit.errors.fields", max: Dashboards::Presets::DataPreset::MAX_FIELDS) ] unless list.is_a?(Array) && list.size <= Dashboards::Presets::DataPreset::MAX_FIELDS

      keys = list.filter_map { |f| f["key"] if f.is_a?(Hash) }
      e = []
      list.each_with_index do |f, i|
        ok = f.is_a?(Hash) && f["key"].to_s.match?(Dashboards::Presets::DataPreset::FIELD) && KINDS.include?(f["kind"]) && keys.count(f["key"]) == 1 &&
             (f["filter"].nil? || f["filter"].is_a?(Hash)) && (f["suggest"].nil? || (f["suggest"].is_a?(Array) && f["suggest"].all?(String)))
        e << I18n.t("packages.kit.errors.field", n: i + 1, kinds: KINDS.join(", ")) unless ok
      end
      unknown = Array(manifest["items"]).flat_map { |it| it.is_a?(Hash) && OWN_FIELDS.exclude?(it["type"]) ? Dashboards::Placeholders.names(it, "fields") : [] }.uniq - keys
      e << I18n.t("packages.kit.errors.unknown", fields: unknown.join(", ")) if unknown.any?
      e
    end

    # `given`: os valores do pedido (nil = não veio de-para); `stored`: os do pacote instalado.
    def initialize(site, manifest, given: nil, stored: nil, ai: nil)
      @site = site
      @manifest = manifest.to_h
      @given = given&.to_h&.stringify_keys
      @stored = stored.to_h.stringify_keys
      @ai = ai.to_h.stringify_keys
    end

    # As escolhas da IA ({papel → id ou ids}) passam na frente; o resto fica como estava.
    def ai=(picks)
      @ai = picks.to_h.stringify_keys
      @values = @origins = nil
    end

    def roles
      @roles ||= Array(manifest["fields"]).filter_map do |f|
        next unless f.is_a?(Hash) && KINDS.include?(f["kind"]) && f["key"].is_a?(String)

        loc = Dashboards::CardTemplates.method(:loc)
        Role.new(key: f["key"], label: loc.(f["label"]).presence || f["key"], hint: loc.(f["hint"]).presence, kind: f["kind"], required: f["required"] == true,
                 filter: Dashboards::Presets::DataPreset.filter(f["filter"]), spec: f["filter"].to_h, suggest: Array(f["suggest"]).grep(String), default: f["default"])
      end
    end

    def any? = roles.any?

    # Papel → valor que vale agora (id, lista de ids ou id da área; nil = vazio).
    def values
      @values ||= begin
        @origins = {}
        roles.to_h do |r|
          raw, @origins[r.key] = if (pick = accept(r, ai[r.key])).present? then [ pick, "ia" ]
          elsif given&.key?(r.key) then [ given[r.key], nil ]
          elsif valid(r, stored[r.key]).present? then [ stored[r.key], nil ]
          elsif (s = suggestion(r)).present? then [ s, "palavras" ]
          else [ r.default, nil ]
          end
          [ r.key, valid(r, raw) ]
        end
      end
    end

    # De onde veio o valor do papel: "ia" (Sugerir com IA), "palavras" (a sugestão pelo nome) ou nil
    # (a pessoa, o guardado no pacote ou o padrão do manifesto).
    def origin(role)
      values
      @origins[role.is_a?(Role) ? role.key : role.to_s]
    end

    # Valor bruto → só o que é mesmo do local e passa no filtro do papel (nil = nada serve).
    def accept(role, raw) = valid(role, raw)

    # Os que entram em `Package#field_values`: só os papéis deste manifesto.
    def field_values = values.reject { |_k, v| Dashboards::Placeholders.empty?(v) }

    def missing = roles.select { |r| r.required && empty?(values[r.key]) }
    def errors = missing.any? ? [ I18n.t("packages.kit.missing", roles: missing.map(&:label).to_sentence) ] : []

    # O papel precisa de atenção na atualização: é novo (não estava guardado)
    # ou o guardado deixou de servir (ponto apagado, fora do filtro).
    def attention?(role) = stored.any? && !(stored.key?(role.key) && valid(role, stored[role.key]).present?)
    def stored_invalid?(role) = stored.key?(role.key) && valid(role, stored[role.key]).blank?

    # Papel com marcador vazio no item (obrigatório: o item espera o de-para; opcional: o tipo decide).
    def blocked?(item) = names(item).any? { |k| missing.any? { |r| r.key == k } }
    def names(item) = OWN_FIELDS.include?(item["type"]) ? [] : Dashboards::Placeholders.names(item, "fields")

    # O item com os valores (marcadores com índice viram papéis próprios) → [item, valores].
    def expand(item, vals = values)
      return [ item, vals ] if OWN_FIELDS.include?(item["type"])

      extra = {}
      json = JSON.generate(item).gsub(INDEX) do
        key, n = Regexp.last_match(1), Regexp.last_match(2).to_i
        extra["#{key}__#{n}"] = (Array(vals[key])[n - 1] if n.positive?)
        "{{ fields.#{key}__#{n} }}"
      end
      [ JSON.parse(json), vals.merge(extra) ]
    end

    # Valores de exemplo (validar o manifesto sem o local, como o preset).
    def sample = roles.to_h { |r| [ r.key, Dashboards::Presets::DataPreset::SAMPLE[r.kind] ] }

    # Pontos (ou áreas) que podem fazer o papel, os mais prováveis primeiro → [[registro, nota]].
    def candidates(role)
      @candidates ||= {}
      @candidates[role.key] ||= begin
        words = words_for(role)
        list = role.kind == "area" ? site.areas.order(:name).to_a : points.select { |p| role.filter.nil? || role.filter.call(p) }
        list.map { |rec| [ rec, score(rec, words) ] }.sort_by { |rec, n| [ -n, rec.name.to_s.downcase ] }.first(MAX_OPTIONS)
      end
    end

    # A sugestão do papel: o melhor com nota > 0 (point, area) ou todos com nota > 0 (points).
    def suggestion(role)
      best = candidates(role).select { |_rec, n| n.positive? }.map(&:first)
      role.kind == "points" ? best.first(MAX_POINTS).map(&:id).presence : best.first&.id
    end

    # O que falta no local para o papel ("contato ou portão", "uma área"), para o vazio da tela.
    def need(role)
      return I18n.t("packages.kit.need_area") if role.kind == "area"

      caps = role.spec["capability"].to_s.split(",").map(&:strip).compact_blank
      return I18n.t("packages.kit.need_point") if caps.empty?

      I18n.t("packages.kit.need_caps", caps: caps.map { |c| Point::CAPABILITY_LABELS.fetch(c, c).downcase }.to_sentence(two_words_connector: I18n.t("packages.kit.or"), last_word_connector: I18n.t("packages.kit.or")))
    end

    def option_name(rec)
      return rec.name if rec.is_a?(Area)

      title, context = rec.display_names
      [ title, context ].compact_blank.join(" · ")
    end

    # Para a API e a tela: [{key, label, hint, kind, required, suggestion, value, attention, origin, options}].
    def payload
      roles.map do |r|
        { "key" => r.key, "label" => r.label, "hint" => r.hint, "kind" => r.kind, "required" => r.required, "suggestion" => suggestion(r), "value" => values[r.key],
          "attention" => attention?(r), "origin" => origin(r), "options" => candidates(r).map { |rec, _n| { "id" => rec.id, "name" => option_name(rec) } } }
      end
    end

    private

    def empty?(v) = Dashboards::Placeholders.empty?(v)

    def points = @points ||= site.points.where(disabled: false).includes(:area, device: :area).ordered.to_a

    # Valor bruto → só o que é mesmo do local e passa no filtro do papel.
    def valid(role, raw)
      ok = ->(id) { candidates(role).find { |rec, _n| rec.id == id.to_s }&.first }
      case role.kind
      when "points" then Array(raw).compact_blank.map(&:to_s).uniq.filter_map { |id| ok.(id)&.id }.first(MAX_POINTS).presence
      else (raw.is_a?(String) || raw.is_a?(Symbol)) && raw.present? ? ok.(raw)&.id : nil
      end
    end

    def words_for(role) = (role.suggest + [ role.label, role.key.tr("_", " ") ]).flat_map { |w| tokens(w) }.uniq

    def score(rec, words)
      text = if rec.is_a?(Area) then rec.name
      else [ rec.name, rec.key.to_s.tr("._", "  "), rec.device&.name, (rec.area || rec.device&.area)&.name ].compact.join(" ")
      end
      have = tokens(text)
      words.count { |w| have.any? { |h| h == w || (w.size >= 4 && h.start_with?(w)) } }
    end

    def tokens(text) = I18n.transliterate(text.to_s.downcase).split(/[^a-z0-9]+/).select { |w| w.size >= 3 }
  end
end
