# Ar-condicionado IR pela rede local (issues#414): os mesmos 4 pontos do ar IR
# (Ligado, Modo, Temperatura desejada, Ventilação; bloco `ir_acs` do tuya.yml,
# `address.ir_ac` = campo) ganham no endereço do aparelho o conjunto de códigos
# (`ir_codes`, id na biblioteca IrCodes) e o transporte (`ir_transport`, id do
# ponto `remote` do local cujo driver tem `send_code`). Com conjunto, o comando
# sai por aqui, nunca pela OpenAPI (Tuya::IrAc), e a qualidade dos pontos
# acompanha a do ponto do transporte (hub fora da rede = indisponível).
#
# Estado = último comando (IR não tem volta): só o Ligado liga/desliga; com o
# ar ligado, mudar ajuste manda o código do estado inteiro (modo → ventilação →
# temperatura, irmãos sem valor = `default` do mapa); com o ar desligado, só
# grava. O valor só é gravado depois do envio sem erro, e é o que de fato foi
# (combinação que o conjunto não tem cai na mais próxima).
module IrClimate
  class Error < StandardError; end

  KEYS = %w[ir_codes ir_transport].freeze

  module_function

  def local?(device) = device.address.to_h["ir_codes"].present?
  # Conjunto da biblioteca ou o aprendido no assistente (issues#415, IrClimate::Learn).
  def set_for(device)
    id = device.address.to_h["ir_codes"]
    id == Learn::SET_ID ? Learn.climate(device) : IrCodes.climate(id)
  end
  def eligible?(device) = Tuya::IrAc.device?(device)

  # Pontos `remote` do local que mandam código (o driver tem `send_code` e diz o formato em IR_FORMAT).
  def transports(site)
    site.points.where(capability: "remote").includes(:device).select { |p| transport?(p) }.sort_by { |p| [ p.device.name.to_s, p.name.to_s ] }
  end

  def transport?(point)
    klass = Drivers.klass(point.device.driver)
    klass&.method_defined?(:send_code) && klass.const_defined?(:IR_FORMAT)
  end

  def transport_point(device)
    id = device.address.to_h["ir_transport"].presence or return nil
    point = device.site.points.find_by(id: id, capability: "remote")
    point if point && transport?(point)
  end

  def assign!(device, set_id:, transport_id:)
    raise Error, I18n.t("ir_climate.errors.not_ir") unless eligible?(device)
    raise Error, I18n.t("ir_climate.errors.invalid_set") unless IrCodes.climate(set_id)

    transport = transports(device.site).find { |p| p.id.to_s == transport_id.to_s } or raise Error, I18n.t("ir_climate.errors.invalid_transport")
    device.update!(address: device.address.to_h.merge("ir_codes" => set_id.to_s, "ir_transport" => transport.id.to_s))
    sync!(device, transport.quality)
    Learn.sync_points!(device) # o modo, a ventilação e a faixa voltam às do mapa (o aprendido fica guardado)
    device
  end

  # Tira o conjunto: o ar volta ao caminho sem conjunto (OpenAPI, issues#402), que relê na próxima varredura.
  def clear!(device)
    device.update!(address: device.address.to_h.except(*KEYS))
    Learn.sync_points!(device)
    device
  end

  # Driver do ar com conjunto (Drivers.for): só os pontos do ar; outro ponto do aparelho segue o driver dele.
  class Driver
    def execute(point, command, value)
      return Drivers.klass(point.device.driver).new.execute(point, command, value) unless Tuya::IrAc.ir?(point)

      IrClimate.execute(point, Points::Command.new(point, command, value).new_value)
    end
  end

  def execute(point, new_value)
    device = point.device
    set = set_for(device) or raise Error, I18n.t("ir_climate.errors.invalid_set")
    remote = transport_point(device) or raise Error, I18n.t("ir_climate.errors.invalid_transport")
    siblings = Tuya::IrAc.ir_points(device).index_by { |p| p.address["ir_ac"] }
    conf = Tuya::IrAc.conf(point.address["ir"]).to_h
    values = Tuya::IrAc::FIELDS.to_h { |f| [ f, siblings[f]&.value.nil? ? conf.dig(f, "default") : siblings[f].value ] }
    field = point.address["ir_ac"]
    values[field] = new_value

    return point.report!(new_value, quality: point.quality) if field != "power" && values["power"] != true # desligado: só grava
    return send!(device, remote, set.off, set.encoding).then { report(siblings, "power" => false) } if values["power"] != true

    state = set.resolve(values)
    send!(device, remote, state["code"], set.encoding)
    report(siblings, state.except("code"))
  rescue IrCodes::Error => e
    raise Error, e.message
  end

  def report(siblings, state)
    state.each { |f, v| siblings[f]&.report!(v) }
    state
  end

  def send!(device, remote, code, from)
    transport = Drivers.for(remote.device)
    payload = IrCodes::Convert.call(code, from: from, to: transport.class::IR_FORMAT)
    begin
      transport.send_code(remote, payload)
    rescue StandardError => e
      remote.report!(remote.value, quality: "unavailable") # o hub não respondeu: o ar segue (IrClimate.follow!)
      sync!(device, "unavailable")
      raise e
    end
    remote.report!(remote.value) unless remote.quality == "good" # respondeu: o hub voltou
    payload
  end

  # Ponto `remote` mudou de qualidade (Point#report!): os ares que usam ele como transporte acompanham.
  def follow!(remote)
    Device.where(site_id: remote.site_id).where("address->>'ir_transport' = ?", remote.id.to_s).find_each do |device|
      sync!(device, remote.quality) if local?(device)
    end
  end

  def sync!(device, quality)
    q = quality == "unavailable" ? "unavailable" : "good"
    device.update_columns(status: q == "good" ? "online" : "offline")
    Tuya::IrAc.ir_points(device).each { |p| p.report!(p.value, quality: q) unless p.quality == q }
  end

  # Para a API e a tela: conjunto e transporte escolhidos.
  def summary(device)
    return nil unless eligible?(device)

    set = set_for(device)
    remote = transport_point(device)
    learn = Learn.summary(device)
    { "local" => local?(device), "set_id" => device.address.to_h["ir_codes"], "set_label" => (set_label(device, set, learn) if set), "learn" => learn,
      "transport_point_id" => remote&.id, "transport_label" => (transport_label(remote) if remote),
      "transport_available" => remote ? remote.quality != "unavailable" : nil }
  end

  def set_label(device, set, learn)
    Learn.active?(device) ? I18n.t("ir_learn.set_label", learned: learn["learned"], total: learn["total"]) : IrCodes.label(set.entry)
  end

  def transport_label(point) = "#{point.device.name} · #{point.name}"
end
