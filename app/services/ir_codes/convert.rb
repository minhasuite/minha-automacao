module IrCodes
  # Conversor de código IR (issues#414): tudo passa por pulsos em µs (marca,
  # espaço, marca…). Formato novo = linha em FORMATS com `to_pulses` e
  # `from_pulses`; o transporte diz o que aceita em `IR_FORMAT` (driver).
  #
  # - broadlink: Base64 do pacote do Broadlink (0x26 IR, repetição, tamanho
  #   em 2 bytes little-endian, pulsos em unidades de 269/8192 ms ≈ 32,84 µs;
  #   pulso maior que 255 unidades = 0x00 + 2 bytes big-endian; a pausa final
  #   costuma ser 0x00 0x0d 0x05; zeros depois do tamanho são enchimento).
  # - tuya: Base64 dos pulsos em µs como inteiros de 16 bits little-endian (o
  #   mesmo que o hub IR da Tuya devolve no aprender, dp 202). Pulso acima de
  #   65535 µs é **cortado** em 65535 (só a pausa final passa disso, e ela não
  #   muda o código); dividir trocaria a ordem marca/espaço.
  # - raw: lista de pulsos em µs (ESPHome do SmartIR: espaço negativo), em
  #   texto JSON ou Array.
  #
  # Código vazio ou inválido levanta IrCodes::Error: nunca sai código vazio.
  module Convert
    UNIT_US = 269_000.0 / 8192
    MAX_US = 65_535
    FORMATS = %w[broadlink tuya raw].freeze

    module_function

    def call(code, from:, to:)
      from, to = from.to_s, to.to_s
      return check(code, from) if from == to

      from_pulses(to_pulses(code, from), to)
    end

    def to_pulses(code, format)
      pulses = send(:"#{fmt(format)}_to_pulses", code)
      raise Error, I18n.t("ir_climate.errors.empty_code") if pulses.empty? || pulses.any? { |p| !p.positive? }

      pulses
    end

    def from_pulses(pulses, format)
      raise Error, I18n.t("ir_climate.errors.empty_code") if pulses.blank?

      send(:"pulses_to_#{fmt(format)}", pulses.map { |p| p.to_i.abs })
    end

    def fmt(format) = FORMATS.include?(format.to_s) ? format.to_s : raise(Error, I18n.t("ir_climate.errors.format", name: format))

    def check(code, format)
      to_pulses(code, format)
      code
    end

    def decode64(code)
      raise Error, I18n.t("ir_climate.errors.empty_code") if code.to_s.strip.empty?

      text = code.to_s.gsub(/\s/, "").sub(/=+\z/, "")
      Base64.strict_decode64(text + ("=" * ((4 - (text.size % 4)) % 4))) # o "=" do fim refeito: há JSON sem ele e com "=" a mais
    rescue ArgumentError
      raise Error, I18n.t("ir_climate.errors.invalid_code")
    end

    def broadlink_to_pulses(code)
      bytes = decode64(code).bytes
      raise Error, I18n.t("ir_climate.errors.invalid_code") if bytes.size < 4 || bytes[0] != 0x26

      payload = bytes[4, bytes[2] | (bytes[3] << 8)].to_a
      pulses = []
      i = 0
      while i < payload.size
        break if payload[i..].all?(&:zero?) # enchimento depois do fim não é pulso

        if payload[i].zero?
          raise Error, I18n.t("ir_climate.errors.invalid_code") if i + 2 >= payload.size

          units = (payload[i + 1] << 8) | payload[i + 2]
          i += 3
        else
          units = payload[i]
          i += 1
        end
        pulses << (units * UNIT_US).round
      end
      pulses
    end

    def pulses_to_broadlink(pulses)
      payload = pulses.flat_map do |us|
        units = (us / UNIT_US).round.clamp(1, 0xffff)
        units > 0xff ? [ 0x00, units >> 8, units & 0xff ] : [ units ]
      end
      Base64.strict_encode64(([ 0x26, 0x00, payload.size & 0xff, payload.size >> 8 ] + payload).pack("C*"))
    end

    def tuya_to_pulses(code)
      raw = decode64(code)
      raise Error, I18n.t("ir_climate.errors.invalid_code") if raw.bytesize.odd?

      raw.unpack("v*")
    end

    def pulses_to_tuya(pulses) = Base64.strict_encode64(pulses.map { |us| us.clamp(1, MAX_US) }.pack("v*"))

    def raw_to_pulses(code)
      list = code.is_a?(Array) ? code : JSON.parse(code.to_s)
      raise Error, I18n.t("ir_climate.errors.invalid_code") unless list.is_a?(Array) && list.all?(Integer)

      list.map(&:abs)
    rescue JSON::ParserError
      raise Error, I18n.t("ir_climate.errors.invalid_code")
    end

    def pulses_to_raw(pulses) = JSON.generate(pulses.each_with_index.map { |us, i| i.even? ? us : -us })
  end
end
