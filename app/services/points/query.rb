require "shellwords"

module Points
  # Consulta sobre o conjunto de pontos de um local (Lote 4, G8; os
  # `states.*`, `label_entities`, `integration_entities` e o auto-entities do
  # HA). A mesma consulta serve à lista automática e ao contador do painel, ao
  # Liquid (`{{ "capability=onoff state=on" | points_where | size }}`), às
  # expressões (`count_points("tag=bateria below=30") > 0`) e aos sensores
  # calculados.
  #
  # Filtro = entrada em `FILTERS` (chave → lambda(consulta, ponto, valor)); filtro
  # novo é uma linha aqui, sem `case`. Valor com vírgula = qualquer um da lista.
  # Texto: `chave=valor` separados por espaço, aspas para valor com espaço
  # (`area="Sala de estar"`).
  class Query
    FILTERS = {
      "capability" => ->(_q, p, v) { list(v).include?(p.capability) },
      "device_class" => lambda { |_q, p, v|
        l = list(v)
        l.include?(p.device_class) || (p.capability == "measure" && ((l.include?("power") && p.unit == "W") || (l.include?("energy") && p.unit == "kWh")))
      },
      "area" => ->(q, p, v) { list(v).any? { |a| a == p.effective_area_id || a.casecmp?(q.area_names[p.effective_area_id].to_s) } },
      # ondaA1 (A1): no andar (o próprio andar e as áreas dentro dele), pelo nome ou id.
      "floor" => ->(q, p, v) { list(v).any? { |f| q.floor_ids(f).include?(p.effective_area_id) } },
      "quality" => ->(_q, p, v) { list(v).include?(p.quality) },
      # ondaA1 (A2): o rótulo do aparelho e da área vale para os pontos deles.
      "tag" => ->(q, p, v) { list(v).any? { |t| (tagged = q.tagged(t)).include?(p.id) || tagged.include?(p.device_id) || tagged.include?(p.effective_area_id) } },
      "state" => ->(q, p, v) { list(v).include?(q.on?(p) ? "on" : "off") },
      "is" => ->(q, p, v) { list(v).include?(q.value(p).to_s) },
      "integration" => ->(_q, p, v) { list(v).include?(p.device&.driver) },
      "device" => ->(_q, p, v) { list(v).any? { |d| p.device&.name.to_s.downcase.include?(d.downcase) } },
      "name" => ->(_q, p, v) { list(v).any? { |n| p.name.downcase.include?(n.downcase) } },
      # Pontos escolhidos pela chave (a lista fixa de entidades do HA: `['a', 'b'] | select(...)`).
      "key" => ->(_q, p, v) { list(v).include?(p.key) },
      # Atributo do ponto (`points.attrs`, do sensor calculado): "nome>0", "nome<5", "nome=texto"; vários com vírgula = todos.
      "attr" => ->(_q, p, v) { list(v).all? { |c| attr_match?(p, c) } },
      # Pontos escolhidos pelo id (o auto-entities importado do HA: entidades fixas e as que saem).
      "id" => ->(_q, p, v) { list(v).include?(p.id) },
      "not_id" => ->(_q, p, v) { list(v).exclude?(p.id) },
      "not_integration" => ->(_q, p, v) { list(v).exclude?(p.device&.driver) },
      # O liga/desliga das automações (AutomationPoints): true = só elas; false = sem elas (as luzes de verdade).
      "automation" => ->(_q, p, v) { (AutomationPoints.automation?(p) || p.device&.external_id == AutomationPoints::DEVICE_ID) == (v.to_s != "false") },
      # P2.1 (regras de arrumação como dado): o que se comanda (gravável e não só de leitura), capacidade fora da lista,
      # unidade e risco do ponto.
      "commandable" => ->(_q, p, v) { (p.writable && !Point::READ_ONLY.include?(p.capability)) == (v.to_s != "false") },
      "not_capability" => ->(_q, p, v) { list(v).exclude?(p.capability) },
      # issues#126: pontos da integração Sistema (disco, backup, automações; aparelho `system:<id>`). false = sem eles.
      "system" => ->(_q, p, v) { p.device&.external_id.to_s.start_with?("system:") == (v.to_s != "false") },
      "unit" => ->(_q, p, v) { list(v).include?(p.unit.to_s) },
      "risk" => ->(_q, p, v) { list(v).include?(p.risk) },
      # Automação que rodou nos últimos N minutos (o `last_triggered` do HA).
      "ran_min" => ->(q, p, v) { (t = q.ran_at(p)) && t > q.now - v.to_f.minutes },
      "exclude" => ->(_q, p, v) { list(v).none? { |n| "#{p.name} #{p.key} #{p.device&.name}".downcase.include?(n.downcase) } },
      "above" => ->(q, p, v) { (x = q.value(p)).is_a?(Numeric) && x > v.to_f },
      "below" => ->(q, p, v) { (x = q.value(p)).is_a?(Numeric) && x < v.to_f },
      "unchanged_min" => ->(q, p, v) { p.changed_at.nil? || p.changed_at <= q.now - v.to_f.minutes },
      "changed_min" => ->(q, p, v) { p.changed_at.present? && p.changed_at > q.now - v.to_f.minutes },
      # issues#400: sinal do aparelho abaixo de N% (LQI do Zigbee × 100 / 255, o último gravado). Sem sinal medido não entra.
      "signal_below" => ->(_q, p, v) { (s = signal(p)) && s < v.to_f }
    }.freeze
    # Ordem e corte (não filtram).
    SORTS = { "name" => ->(_q, p) { p.name.downcase }, "value" => ->(q, p) { q.value(p).is_a?(Numeric) ? q.value(p) : Float::INFINITY },
              "changed_at" => ->(_q, p) { p.changed_at || Time.zone.at(0) },
              "ran_at" => ->(q, p) { q.ran_at(p) || Time.zone.at(0) },
              # issues#400: do pior sinal para o melhor e por nome da área; sem sinal/área no fim (também com `-`).
              "signal" => ->(_q, p) { signal(p) }, "area" => ->(q, p) { q.area_names[p.effective_area_id]&.downcase } }.freeze
    # Chaves cujo vazio vai para o fim nas duas direções.
    LAST_WHEN_NIL = %w[signal area].freeze
    MAX_SORT_KEYS = 2
    # `per_device=true`: um ponto por aparelho (o primeiro na ordem), antes do `limit`.
    OPTIONS = %w[sort limit per_device].freeze
    KEYS = (FILTERS.keys + OPTIONS).freeze
    MAX = 500

    ATTR = /\A([a-z0-9_]+)\s*(>=|<=|>|<|=)\s*(.*)\z/i

    def self.attr_match?(point, cond)
      m = cond.to_s.match(ATTR) or return false
      name, op, want = m.captures
      have = point.attrs.to_h[name]
      return have.to_s == want if op == "="

      x = Float(have.to_s, exception: false) or return false
      x.public_send(op, want.to_f)
    end

    # A regra única de "o que existe" (painel, cartão de área, Liquid, sensores,
    # painel automático): ponto oculto ou desativado e aparelho removido da conta
    # (varredura) ou desativado não entram. Senão o aparelho queimado vira "sem
    # sinal" para sempre.
    def self.exists?(p)
      return false if p.hidden || p.disabled

      d = p.device
      d.nil? || (d.removed_at.nil? && !d.disabled)
    end

    # Sinal do aparelho em % (0–100) pelo último LQI gravado (`devices.address.mesh.lqi`, Mqtt::Z2m::Bridge); nil sem LQI.
    def self.lqi(p)
      x = p.device&.address.to_h.dig("mesh", "lqi")
      x.is_a?(Numeric) ? x : nil
    end

    def self.signal(p) = (x = lqi(p)) && (x * 100.0 / 255).round

    def self.on?(v) = [ true, "true", "1" ].include?(v)

    def self.list(v) = Array(v).flat_map { |x| x.to_s.split(",") }.map(&:strip).compact_blank

    # "capability=onoff state=on" → {"capability" => "onoff", "state" => "on"}. Chave
    # desconhecida = ArgumentError (mensagem para a tela).
    def self.parse(text)
      return text.to_h.stringify_keys if text.is_a?(Hash)

      pairs = Shellwords.split(text.to_s).map { |w| w.split("=", 2) }
      bad = pairs.reject { |k, v| KEYS.include?(k) && v.present? }.map(&:first)
      raise ArgumentError, "consulta com filtro desconhecido: #{bad.join(', ')} (use #{KEYS.join(', ')})" if bad.any?

      pairs.to_h
    rescue ::ArgumentError => e
      raise ArgumentError, e.message.start_with?("consulta") ? e.message : "consulta inválida: #{e.message}"
    end

    def self.error(text)
      parse(text)
      nil
    rescue ArgumentError => e
      e.message
    end

    attr_reader :now

    # `points`: os do local já carregados (ou a consulta do local); `value`:
    # valor de cada ponto (a simulação passa os hipotéticos).
    def initialize(site, points: nil, value: nil, now: Time.current)
      @site = site
      @points = points
      @value = value
      @now = now
    end

    def call(q, with_state: true)
      q = self.class.parse(q)
      list = candidates(q)
      q.each do |k, v|
        next if OPTIONS.include?(k) || (!with_state && k == "state")

        f = FILTERS[k] or next
        list = list.select { |p| f.call(self, p, v) }
      end
      list = sort(list, q["sort"])
      list = per_device(list) if self.class.on?(q["per_device"])
      q["limit"].present? ? list.first(q["limit"].to_i.clamp(1, MAX)) : list
    end

    # O ponto passa na consulta? (só os filtros: sem "o que existe", ordem nem corte; a arrumação das visões e o
    # painel automático perguntam ponto a ponto.)
    def match?(point, q, with_state: true)
      self.class.parse(q).all? do |k, v|
        next true if OPTIONS.include?(k) || (!with_state && k == "state")

        f = FILTERS[k] or next true
        f.call(self, point, v)
      end
    end

    # Até duas chaves (`area,signal`), cada uma com seu `-`; a segunda desempata a primeira. Chave desconhecida é ignorada.
    def sort(list, key)
      keys = self.class.list(key).first(MAX_SORT_KEYS).filter_map { |k| (by = SORTS[name = k.delete_prefix("-")]) && [ by, k.start_with?("-"), name ] }
      return list if keys.empty?
      return sort_one(list, *keys.first) if keys.size == 1

      list.each_with_index.sort do |(a, ia), (b, ib)|
        keys.lazy.map { |by, desc, name| compare(by.call(self, a), by.call(self, b), desc, name) }.find(&:nonzero?) || (ia <=> ib)
      end.map(&:first)
    end

    # Um ponto por aparelho (o primeiro de cada um, na ordem da lista); ponto sem aparelho fica.
    def per_device(list)
      seen = Set.new
      list.select { |p| p.device_id.nil? || seen.add?(p.device_id) }
    end

    private def sort_one(list, by, desc, name)
      known, unknown = LAST_WHEN_NIL.include?(name) ? list.partition { |p| !by.call(self, p).nil? } : [ list, [] ]
      known = known.sort_by { |p| by.call(self, p) }
      (desc ? known.reverse : known) + unknown
    end

    private def compare(x, y, desc, name)
      return 0 if x.nil? && y.nil?
      return (LAST_WHEN_NIL.include?(name) ? 1 : -1) if x.nil?
      return (LAST_WHEN_NIL.include?(name) ? -1 : 1) if y.nil?

      c = (x <=> y).to_i
      desc ? -c : c
    end

    # Os que existem, uma vez por consulta (o painel faz dezenas de consultas sobre os mesmos ~500 pontos).
    def existing = @existing ||= all.select { |p| self.class.exists?(p) }

    # Por onde começar: com `area` (o cartão de área, os itens do cômodo), só os pontos daquelas áreas
    # (por id ou nome); o filtro continua valendo depois, então o resultado é o mesmo.
    def candidates(q)
      return existing unless q["area"].present?

      @by_area ||= existing.group_by(&:effective_area_id)
      @area_ids_by_name ||= area_names.group_by { |_, name| name.to_s.downcase }.transform_values { |rows| rows.map(&:first) }
      ids = self.class.list(q["area"]).flat_map { |a| area_names.key?(a) ? [ a ] : @area_ids_by_name.fetch(a.downcase, []) }.uniq
      ids.size == 1 ? @by_area.fetch(ids.first, []) : existing.select { |p| ids.include?(p.effective_area_id) }
    end

    def value(p) = @value ? @value.call(p) : p.value
    # Ligado/aberto; firmware (`update`) "ligado" = há versão nova (o `update.*` do HA).
    def on?(p) = [ true, "open" ].include?(v = value(p)) || (v.is_a?(Hash) && v["state"] == "available")
    def all = @all ||= (@points || @site.points.includes(:device)).to_a
    def area_names = @area_names ||= @site.areas.pluck(:id, :name).to_h

    def floor_ids(ref)
      (@floors ||= {})[ref.to_s.downcase] ||= begin
        rows = @site.areas.pluck(:id, :parent_id, :name, :kind)
        floor = rows.find { |id, _, name, kind| kind == "floor" && (id == ref || name.casecmp?(ref.to_s)) }
        floor ? Area.subtree_ids(rows.map { |r| r.first(2) }, floor.first) : Set.new
      end
    end
    # Última execução da automação do ponto (AutomationPoints: `address.automation_id`).
    def ran_at(p)
      id = p.address.to_h["automation_id"] or return nil
      (@runs ||= @site.automations.pluck(:id, :last_run_at).to_h)[id]
    end

    def tagged(name) = (@tags ||= {})[name.to_s.downcase] ||= Tagging.joins(:tag).where(tags: { name: name.to_s.downcase }, taggable_type: %w[Point Device Area]).pluck(:taggable_id).to_set

    # Liquid: `{{ "tag=bateria below=30" | points_where | map: "name" | join: ", " }}`.
    # Cada ponto vem como no `points[...]` das automações.
    module LiquidFilter
      def points_where(input)
        ctx = @context.registers[:automation_context] or raise Liquid::Error, "points_where fora de um texto do local"
        ctx.query(input).map { |p| ctx.point_drop(p) }
      rescue ArgumentError => e
        raise Liquid::Error, e.message
      end
    end
  end
end
