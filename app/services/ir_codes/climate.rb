module IrCodes
  # Um conjunto de códigos de ar (JSON de climate do SmartIR): commands[modo][ventilação][temperatura] = código,
  # e `off`. Modo e ventilação no MA pelos nomes do `mapping.yml`; temperatura em °C (o conjunto em °F converte).
  class Climate
    attr_reader :entry, :data

    def initialize(entry, data)
      @entry = entry
      @data = data
    end

    def id = entry["id"]
    def encoding = entry["encoding"]
    def fahrenheit? = entry["unit"] == "F"
    def commands = data["commands"].to_h
    def off = commands["off"].presence || raise(Error, I18n.t("ir_climate.errors.no_off"))

    # Valor do MA → nome no JSON, na ordem do mapa (o primeiro que o JSON tem fica: auto antes de heat_cool).
    def modes = @modes ||= names(IrCodes.mapping["modes"], commands.except("off").select { |_, v| v.is_a?(Hash) }.keys)
    def fans(mode_key) = names(IrCodes.mapping["fans"], commands[mode_key].to_h.keys)

    def temps_c
      list = modes.values.flat_map { |m| commands[m].values.select { |v| v.is_a?(Hash) }.flat_map(&:keys) }.filter_map { |t| Float(t, exception: false) }
      list.map { |t| to_c(t) }.uniq.sort
    end

    # Estado pedido ({mode, wind, temp}) → código e o estado que de fato foi. Modo/ventilação que o conjunto não tem =
    # o primeiro disponível; temperatura = a mais próxima que existe. Nada serve = IrCodes::Error.
    def resolve(values)
      raise Error, I18n.t("ir_climate.errors.no_modes") if modes.empty?

      mode = modes.key?(values["mode"].to_s) ? values["mode"].to_s : modes.keys.first
      by_fan = commands[modes[mode]]
      fan_names = fans(modes[mode])
      raise Error, I18n.t("ir_climate.errors.no_combo", mode: mode) if fan_names.empty?

      wind = fan_names.key?(values["wind"].to_s) ? values["wind"].to_s : fan_names.keys.first
      code, temp = pick_temp(by_fan[fan_names[wind]], values["temp"])
      raise Error, I18n.t("ir_climate.errors.no_combo", mode: mode) if code.blank?

      { "power" => true, "mode" => mode, "wind" => wind, "temp" => temp || values["temp"], "code" => code }
    end

    private

    def names(map, keys)
      by_name = keys.index_by { |k| k.to_s.downcase }
      map.each_with_object({}) { |(name, value), h| h[value] ||= by_name[name] if by_name[name] }
    end

    # Ventilação sem nível de temperatura (ex.: só ventilar) = o código direto; com balanço (swing) = o parado/primeiro.
    def pick_temp(level, wanted)
      return [ code_of(level), nil ] unless level.is_a?(Hash) && level.keys.any? { |k| Float(k, exception: false) }

      want = wanted.nil? ? nil : (fahrenheit? ? wanted.to_f * 9 / 5 + 32 : wanted.to_f)
      key = level.keys.select { |k| Float(k, exception: false) }.min_by { |k| [ want ? (k.to_f - want).abs : 0, k.to_f ] }
      [ code_of(level[key]), to_c(key.to_f) ]
    end

    def code_of(node)
      node = node.values_at("stop", "off").compact.first || node.values.first while node.is_a?(Hash)
      node.presence
    end

    def to_c(t)
      c = fahrenheit? ? ((t - 32) * 5 / 9).round : t
      c == c.to_i ? c.to_i : c
    end
  end
end
