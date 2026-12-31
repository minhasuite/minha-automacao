module Bridges
  # Ponte Matter (integ): o serviço `matter-bridge` (Node + matter.js, pasta
  # matter-bridge/, ligado pela aba Matter via `MatterService`) publica cada ponto
  # exposto como aparelho de uma ponte Matter; Apple Casa, Google Home e Alexa
  # pareiam pelo QR e comandam pela rede de casa. O estado vai no formato do
  # matter.js ({cluster => {atributo => valor}}) e cada atributo de `commands`
  # que o ecossistema muda volta como comando. A ordem de TYPES decide (o
  # primeiro que serve). Tipo novo = uma entrada aqui + a classe no
  # matter-bridge/index.js. `ecosystems`: quem aceita o tipo por Matter (true)
  # e o que a fonte não deixa claro (nil = a confirmar no piloto); fonte da
  # Alexa: a lista oficial da Amazon citada em docs/integracoes.md.
  class MatterBridge < Base
    describe key: "matter", title: "Matter", icon: "chip",
             description: "Apple Casa (Siri), Google Home e Alexa veem os pontos escolhidos como aparelhos Matter e comandam pela rede de casa, sem nuvem."
    texts "pt-BR" => { types: { door_lock: "Fechadura", window_covering: "Cortina", thermostat: "Termostato", extended_color_light: "Luz colorida", dimmable_light: "Luz com intensidade", on_off_light: "Luz", on_off_plug: "Tomada", contact_sensor: "Sensor de abertura", occupancy_sensor: "Sensor de presença", temperature_sensor: "Temperatura", humidity_sensor: "Umidade" } },
          en: { title: "Matter", description: "Apple Home (Siri), Google Home and Alexa see the chosen points as Matter devices and control them over your home network, no cloud.",
                types: { door_lock: "Lock", window_covering: "Cover", thermostat: "Thermostat", extended_color_light: "Color light", dimmable_light: "Dimmable light", on_off_light: "Light", on_off_plug: "Plug", contact_sensor: "Contact sensor", occupancy_sensor: "Occupancy sensor", temperature_sensor: "Temperature", humidity_sensor: "Humidity" } },
          es: { title: "Matter", description: "Apple Casa (Siri), Google Home y Alexa ven los puntos elegidos como aparatos Matter y los controlan por la red de casa, sin nube.",
                types: { door_lock: "Cerradura", window_covering: "Cortina", thermostat: "Termostato", extended_color_light: "Luz de color", dimmable_light: "Luz regulable", on_off_light: "Luz", on_off_plug: "Enchufe", contact_sensor: "Sensor de apertura", occupancy_sensor: "Sensor de presencia", temperature_sensor: "Temperatura", humidity_sensor: "Humedad" } }

    LIGHT = Alexa::SmartHome::Interfaces::PowerController::LIGHT
    COVER = /cortina|persiana|janela|toldo|blind|shade|curtain/i
    LEVEL = 254 # Matter: nível e cor vão de 0 a 254

    def self.runner = MatterService
    def self.enabled?(tenant) = MatterService.enabled?(tenant)

    def self.level(pct) = (pct.to_f * LEVEL / 100).round.clamp(1, LEVEL)
    def self.pct_of(level) = (level.to_f * 100 / LEVEL).round
    def self.on?(p) = (s = sibling(p, "onoff")) ? s.value == true : true
    def self.onoff(p, v) = (s = sibling(p, "onoff")) ? [ v ? "on" : "off", nil, s ] : nil
    def self.temperature?(p) = p.device_class == "temperature" || p.unit.to_s.match?(/°?C\z/)
    def self.centi(v) = v.is_a?(Numeric) ? (v * 100).round : nil

    # Modo do ar (issues#403) ↔ systemMode do termostato Matter, pelos rótulos
    # comuns de config/device_maps/climate.yml e os sinônimos que outras bases
    # usam (o ar IR da Tuya diz frio/quente/ventilar/secar), sem código por
    # fabricante. 0 = desligado; Automático (e modo desconhecido) aparece como
    # Refrigerar: o endpoint não tem a feature AutoMode (docs/integracoes.md).
    SYSTEM_MODES = { 3 => %w[Refrigerar frio cool], 4 => %w[Aquecer quente heat], 7 => %w[Ventilar fan], 8 => %w[Desumidificar secar dry] }.freeze
    SYSTEM_MODE_DEFAULT = 3
    def self.mode_label?(label, mode) = SYSTEM_MODES.fetch(mode).any? { |l| l.casecmp?(label.to_s.strip) }
    def self.system_mode_of(label) = SYSTEM_MODES.keys.find { |m| mode_label?(label, m) } || SYSTEM_MODE_DEFAULT

    # Ponto Modo do ar: o enum irmão com `address.field == "mode"` (base climate) ou,
    # sem ele, o enum cujas opções têm um rótulo de modo. Nunca o primeiro enum
    # qualquer: o ar tem também a Ventilação.
    def self.mode_point(p)
      enums = p.device.points.select { |s| s.capability == "enum" && !s.disabled && s.id != p.id }
      enums.find { |s| s.address.to_h["field"] == "mode" } ||
        enums.find { |s| s.option_values.any? { |o| SYSTEM_MODES.keys.any? { |m| mode_label?(o, m) } } }
    end

    # systemMode do ar ou nil (sem Liga/desliga ou sem Modo: fica o padrão do index.js).
    def self.system_mode(p)
      (power = sibling(p, "onoff")) && (mode = mode_point(p)) or return nil
      power.value == true ? system_mode_of(mode.value) : 0
    end

    # systemMode vindo de fora → comandos [cmd, arg, ponto] na ordem liga → modo, ou nil.
    def self.system_mode_commands(p, v)
      (power = sibling(p, "onoff")) && (mode = mode_point(p)) or return nil
      sm = Integer(v.to_s, exception: false) or return nil
      return power.value == true ? [ [ "off", nil, power ] ] : nil if sm.zero?

      label = SYSTEM_MODES.key?(sm) && mode.option_values.find { |o| mode_label?(o, sm) } or return nil
      cmds = []
      cmds << [ "on", nil, power ] unless power.value == true
      cmds << [ "select", label, mode ] unless mode.value.to_s == label
      cmds.presence
    end

    TYPES = {
      # Portão/fechadura (risco crítico: a exposição pede confirmação). Trancar = fechar.
      "door_lock" => {
        label: "Fechadura", ecosystems: { "alexa" => true, "google" => true, "apple" => true }, applies: ->(p) { p.capability == "gate" },
        state: ->(_p, v) { { "doorLock" => { "lockState" => v.to_s == "closed" ? 1 : 2 } } },
        commands: { "doorLock.lockState" => ->(p, v) { (want = v.to_i == 1 ? "closed" : "open") == p.value ? nil : [ "pulse" ] } }
      },
      # Posição em % de cortina/persiana. Matter: 0 = aberta, 10000 = fechada.
      "window_covering" => {
        label: "Cortina", ecosystems: { "alexa" => true, "google" => true, "apple" => true }, applies: ->(p) { p.capability == "setpoint" && p.unit.to_s.strip == "%" && (p.name.match?(COVER) || p.device.name.match?(COVER)) },
        state: lambda { |p, v|
          pos = (100 - to_pct(p, v)) * 100
          { "windowCovering" => { "currentPositionLiftPercent100ths" => pos, "targetPositionLiftPercent100ths" => pos } }
        },
        commands: { "windowCovering.targetPositionLiftPercent100ths" => ->(p, v) { [ "set", from_pct(p, 100 - (v.to_f / 100)) ] } }
      },
      "thermostat" => {
        label: "Termostato", ecosystems: { "alexa" => true, "google" => true, "apple" => true }, applies: ->(p) { p.capability == "setpoint" && temperature?(p) },
        state: lambda { |p, v|
          temp = p.device.points.find { |s| s.capability == "measure" && s.device_class == "temperature" }&.value
          { "thermostat" => { "occupiedHeatingSetpoint" => centi(v), "occupiedCoolingSetpoint" => centi(v), "localTemperature" => centi(temp),
                              "systemMode" => system_mode(p) }.compact }
        },
        commands: { "thermostat.occupiedHeatingSetpoint" => ->(_p, v) { [ "set", v.to_f / 100 ] },
                    "thermostat.occupiedCoolingSetpoint" => ->(_p, v) { [ "set", v.to_f / 100 ] },
                    # Liga, desliga ou troca o modo do ar (pode virar dois comandos).
                    "thermostat.systemMode" => ->(p, v) { system_mode_commands(p, v) } }
      },
      # Cor (Points::Color, hs + brilho "v"); liga/desliga pelo ponto onoff da mesma lâmpada.
      "extended_color_light" => {
        label: "Luz colorida", ecosystems: { "alexa" => true, "google" => true, "apple" => true }, applies: ->(p) { p.capability == "color" },
        state: lambda { |p, v|
          c = v.is_a?(Hash) ? v : {}
          { "onOff" => { "onOff" => on?(p) }, "levelControl" => { "currentLevel" => level(c.fetch("v", 100)) },
            "colorControl" => { "currentHue" => (c["h"].to_f * LEVEL / 360).round, "currentSaturation" => level(c["s"].to_f) } }
        },
        commands: {
          "onOff.onOff" => ->(p, v) { onoff(p, v) },
          "levelControl.currentLevel" => ->(p, v) { [ "set", (p.value.is_a?(Hash) ? p.value : { "h" => 0, "s" => 0 }).slice("h", "s").merge("v" => pct_of(v)) ] },
          "colorControl.currentHue" => ->(p, v) { [ "set", (p.value.is_a?(Hash) ? p.value : {}).slice("s", "v").merge("h" => (v.to_f * 360 / LEVEL).round) ] },
          "colorControl.currentSaturation" => ->(p, v) { [ "set", { "h" => 0 }.merge((p.value.is_a?(Hash) ? p.value : {}).slice("h", "v")).merge("s" => pct_of(v)) ] }
        }
      },
      "dimmable_light" => {
        label: "Luz com intensidade", ecosystems: { "alexa" => true, "google" => true, "apple" => true }, applies: ->(p) { p.capability == "dimmer" },
        state: ->(p, v) { { "onOff" => { "onOff" => sibling(p, "onoff") ? on?(p) : to_pct(p, v).positive? }, "levelControl" => { "currentLevel" => level(to_pct(p, v)) } } },
        commands: {
          "onOff.onOff" => ->(p, v) { onoff(p, v) || [ "set", v ? (p.max || 100) : (p.min || 0) ] },
          "levelControl.currentLevel" => ->(p, v) { [ "set", from_pct(p, pct_of(v)) ] }
        }
      },
      "on_off_light" => {
        label: "Luz", ecosystems: { "alexa" => true, "google" => true, "apple" => true }, applies: ->(p) { p.capability == "onoff" && (p.name.match?(LIGHT) || p.device.name.match?(LIGHT) || p.icon == "light-bulb") },
        state: ->(_p, v) { { "onOff" => { "onOff" => v == true } } },
        commands: { "onOff.onOff" => ->(p, v) { v == p.value ? nil : [ v ? "on" : "off" ] } }
      },
      "on_off_plug" => {
        label: "Tomada", ecosystems: { "alexa" => true, "google" => true, "apple" => true }, applies: ->(p) { p.capability == "onoff" },
        state: ->(_p, v) { { "onOff" => { "onOff" => v == true } } },
        commands: { "onOff.onOff" => ->(p, v) { v == p.value ? nil : [ v ? "on" : "off" ] } }
      },
      # Matter: stateValue verdadeiro = encostado (fechado); no MA verdadeiro = aberto.
      "contact_sensor" => { label: "Sensor de abertura", ecosystems: { "alexa" => true, "google" => true, "apple" => true }, applies: ->(p) { p.capability == "contact" },
                            state: ->(_p, v) { { "booleanState" => { "stateValue" => v != true } } } },
      "occupancy_sensor" => { label: "Sensor de presença", ecosystems: { "alexa" => true, "google" => true, "apple" => true }, applies: ->(p) { p.capability == "motion" },
                              state: ->(_p, v) { { "occupancySensing" => { "occupancy" => { "occupied" => v == true } } } } },
      "temperature_sensor" => { label: "Temperatura", ecosystems: { "alexa" => true, "google" => true, "apple" => true }, applies: ->(p) { p.capability == "measure" && p.device_class == "temperature" },
                                state: ->(_p, v) { { "temperatureMeasurement" => { "measuredValue" => centi(v) } } } },
      "humidity_sensor" => { label: "Umidade", ecosystems: { "alexa" => nil, "google" => nil, "apple" => true }, applies: ->(p) { p.capability == "measure" && p.device_class == "humidity" },
                             state: ->(_p, v) { { "relativeHumidityMeasurement" => { "measuredValue" => centi(v) } } } }
    }.freeze
  end
end
