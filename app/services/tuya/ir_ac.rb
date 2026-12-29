module Tuya
  # Ar-condicionado infravermelho da Tuya (infrared_ac, controle virtual atrás
  # do hub IR wnykq; issues#402). Pontos pelo bloco `ir_acs` do
  # config/device_maps/tuya.yml (um por campo: power, mode, temp, wind), com o
  # hub (`ir_hub`) e o controle (`ir_remote`) no endereço. Comando e leitura
  # pela OpenAPI do projeto Tuya IoT (Tuya::OpenApi):
  #
  # - comando: o código IR de ar leva o estado inteiro, então o valor novo vai
  #   junto do valor atual dos pontos irmãos (sem valor = `default` do mapa).
  #   Mudar modo, temperatura ou vento mantém o power como está: só o ponto
  #   Ligado liga ou desliga. Sucesso = os pontos com o estado mandado (IR não
  #   tem confirmação do aparelho).
  # - leitura (varredura, Sincronizar e a conferência de 10 min): só GET do
  #   último estado que a Tuya mandou. Sem credencial, sem estado ou com erro =
  #   pontos indisponíveis, nunca valor inventado.
  module IrAc
    FIELDS = %w[power mode temp wind].freeze

    module_function

    def map = Tuya::Cloud::MAP["ir_acs"].to_h
    def conf(category) = map[category.to_s]

    # Inventário: pontos do ar para a entrada da varredura (`via` = hub IR).
    def points(category, remote_id, hub_id)
      c = conf(category) or return []

      c.map do |field, f|
        address = { "dps" => "ir_ac_#{field}", "ir_ac" => field, "ir" => category.to_s, "ir_remote" => remote_id.to_s, "ir_hub" => hub_id.presence&.to_s }.compact
        spec = { "name" => f["name"], "capability" => f["capability"], "risk" => "sensitive", "writable" => true, "address" => address }
        spec["options"] = Array(f["values"]).map(&:to_s) if f["values"]
        spec.merge(f.slice("unit", "min", "max", "step"))
      end
    end

    def ir?(point) = point.address["ir_ac"].present?
    def ir_points(device) = device.points.select { |p| ir?(p) }
    def device?(device) = ir_points(device).any?

    # Hub e controle do ar (o hub do ponto ou, sem ele, o `via` do aparelho).
    def target(point)
      hub = point.address["ir_hub"].presence || point.device.address.to_h["via"].presence
      remote = point.address["ir_remote"].presence || point.device.external_id
      raise Integrations::Error, I18n.t("tuya_ir.no_hub") if hub.blank? || remote.blank?

      [ hub, remote ]
    end

    # Comando no ponto: estado inteiro com o valor novo; grava os pontos que mudaram.
    def execute(point, new_value)
      c = conf(point.address["ir"]) or raise Integrations::Error, I18n.t("tuya_ir.no_hub")
      siblings = ir_points(point.device).index_by { |p| p.address["ir_ac"] }
      values = FIELDS.to_h { |f| [ f, siblings[f]&.value.nil? ? c.dig(f, "default") : siblings[f].value ] }
      values[point.address["ir_ac"]] = new_value
      payload = encode(c, values)
      api(point.device).ac_command(*target(point), payload)
      siblings.each { |f, p| p.report!(p == point ? new_value : values[f]) if p == point || p.value.nil? || p.quality == "unavailable" }
      payload
    end

    # MA → Tuya: power 0/1, mode/wind pelo índice em `values`, temp inteiro dentro do mín/máx.
    def encode(c, values)
      t = c["temp"].to_h
      { "power" => values["power"] == true ? 1 : 0,
        "mode" => index(c, "mode", values["mode"]),
        "temp" => values["temp"].to_f.round.clamp(t["min"] || 16, t["max"] || 30),
        "wind" => index(c, "wind", values["wind"]) }
    end

    def index(c, field, value)
      list = Array(c.dig(field, "values")).map(&:to_s)
      list.index(value.to_s) || list.index(c.dig(field, "default").to_s) || 0
    end

    # Tuya → MA ({power, mode, temp, wind}, número ou texto); campo que não veio fica nil.
    def decode(c, status)
      s = status.to_h.stringify_keys
      { "power" => s.key?("power") ? s["power"].to_s == "1" || s["power"] == true : nil,
        "mode" => (Array(c.dig("mode", "values"))[Integer(s["mode"].to_s, exception: false) || -1] if s.key?("mode")),
        "temp" => s.key?("temp") ? (Integer(s["temp"].to_s, exception: false) || Float(s["temp"].to_s, exception: false)) : nil,
        "wind" => (Array(c.dig("wind", "values"))[Integer(s["wind"].to_s, exception: false) || -1] if s.key?("wind")) }
    end

    # Releitura dos ares da integração. Uma falha não derruba as outras leituras.
    def refresh(integration, devices)
      list = devices.select { |d| device?(d) && !IrClimate.local?(d) } # com conjunto local (issues#414) não lê pela nuvem
      return if list.empty?
      return list.each { |d| Drivers::TuyaLocal.unavailable!(d) } unless OpenApi.configured?(integration)

      client = OpenApi.new(integration)
      list.each { |d| read(d, client) }
    rescue Integrations::AuthError => e # credencial recusada: as outras leituras também falhariam
      Rails.logger.warn("[tuya-ir] leitura: #{e.message}")
      list.each { |d| Drivers::TuyaLocal.unavailable!(d) }
    end

    def read(device, client)
      points = ir_points(device)
      c = conf(points.first.address["ir"])
      status = client.ac_status(*target(points.first))
      values = c && status.is_a?(Hash) && status.present? ? decode(c, status) : {}
      return Drivers::TuyaLocal.unavailable!(device) if values.values.all?(&:nil?)

      points.each do |p|
        v = values[p.address["ir_ac"]]
        v.nil? ? (p.report!(p.value, quality: "unavailable") unless p.quality == "unavailable") : p.report!(v)
      end
    rescue Integrations::Error => e
      Rails.logger.warn("[tuya-ir] estado de #{device.name}: #{e.message}")
      raise if e.is_a?(Integrations::AuthError)

      Drivers::TuyaLocal.unavailable!(device)
    end

    def api(device)
      integration = device.integration or raise Integrations.auth(Integrations::Error.new(I18n.t("tuya_ir.missing")))
      OpenApi.new(integration)
    end
  end
end
