# Assistente de aprender o ar IR botão a botão (issues#415), para o modelo que
# não está na biblioteca aberta (IrCodes). Tudo no endereço do aparelho de ar,
# em `ir_learn`, ao lado do `ir_codes`/`ir_transport` da parte 1 (issues#414):
#
#   { "transport" => id do ponto `remote` que aprende (driver com `learn`, `send_code` e IR_FORMAT),
#     "encoding"  => formato dos códigos (o IR_FORMAT do transporte que aprendeu),
#     "modes" / "fans" / "temp_min" / "temp_max" => o que a pessoa marcou no passo 1,
#     "commands"  => códigos no formato do JSON de climate do SmartIR (o mesmo da biblioteca):
#                    { "off" => código, "cool" => { "auto" => { "22" => código } } },
#     "skipped"   => chaves puladas, "pending" => { "key", "command_id" } do último aprender,
#     "done"      => true depois do Concluir }
#
# Chave de um código: "off" ou "modo|ventilação|temperatura" com os valores do MA
# ("frio|auto|22"). A ordem é Desligar primeiro, depois modos × ventilações ×
# temperaturas. Aprender vai pelo caminho de sempre (Points::Command "learn" no
# ponto do transporte → ExecuteCommandJob → `learn` do driver → Remotes): o nome do
# botão é "ar-ir:<aparelho>:<chave>" e o Remotes entrega o código aqui (`capture`),
# fora dos botões do controle. Com o Desligar aprendido, o conjunto aprendido
# passa a valer (`ir_codes` = "learned") e os pontos do ar só oferecem o que tem código.
module IrClimate
  module Learn
    SET_ID = "learned"
    PREFIX = "ar-ir"
    WARN_AT = 60
    DEFAULT = { "modes" => %w[frio], "fans" => %w[auto], "temp_min" => 18, "temp_max" => 26 }.freeze
    WAITING = %w[pending sent].freeze

    module_function

    # --- o que o ar oferece (mapa `ir_acs` do tuya.yml) e o que a pessoa marcou ---

    def conf(device) = Tuya::IrAc.conf(Tuya::IrAc.ir_points(device).first&.address&.dig("ir")).to_h
    def mode_values(device) = Array(conf(device).dig("mode", "values")).map(&:to_s)
    def fan_values(device) = Array(conf(device).dig("wind", "values")).map(&:to_s)

    def temp_bounds(device)
      t = conf(device)["temp"].to_h
      [ (t["min"] || 16).to_i, (t["max"] || 30).to_i ]
    end

    def state(device) = device.address.to_h["ir_learn"].is_a?(Hash) ? device.address["ir_learn"] : {}
    def started?(device) = state(device).key?("modes")
    def active?(device) = device.address.to_h["ir_codes"] == SET_ID
    def done?(device) = state(device)["done"] == true

    def choice(device)
      s = DEFAULT.merge(state(device).slice(*DEFAULT.keys))
      lo, hi = temp_bounds(device)
      { "modes" => mode_values(device) & Array(s["modes"]), "fans" => fan_values(device) & Array(s["fans"]),
        "temp_min" => s["temp_min"].to_i.clamp(lo, hi), "temp_max" => s["temp_max"].to_i.clamp(lo, hi) }
    end

    def temps(device)
      c = choice(device)
      (c["temp_min"]..c["temp_max"]).to_a
    end

    def key(mode, fan, temp) = "#{mode}|#{fan}|#{temp}"

    def parse_key(key)
      mode, fan, temp = key.to_s.split("|", 3)
      [ mode, fan, Integer(temp.to_s, exception: false) ] if mode.present? && fan.present? && temp
    end

    def keys(device)
      c = choice(device)
      [ "off" ] + c["modes"].product(c["fans"], temps(device)).map { |m, f, t| key(m, f, t) }
    end

    # Total antes de começar: modos × ventilações × temperaturas + Desligar.
    def total(device) = keys(device).size
    def long?(device) = total(device) > WARN_AT

    # --- códigos guardados (formato do SmartIR, nomes pelo mapping.yml ao contrário) ---

    def smartir_mode(value) = IrCodes.mapping["modes"].key(value.to_s)
    def smartir_fan(value) = IrCodes.mapping["fans"].key(value.to_s)

    def path(key)
      return [ "off" ] if key == "off"

      parts = parse_key(key) or return nil

      mode, fan, temp = parts
      [ smartir_mode(mode), smartir_fan(fan), temp.to_s ] if smartir_mode(mode) && smartir_fan(fan)
    end

    def code(device, key)
      p = path(key) or return nil
      c = state(device)["commands"].to_h.dig(*p)
      c if c.is_a?(String) && c.present?
    end

    def learned?(device, key) = code(device, key).present?
    def skipped(device) = Array(state(device)["skipped"])
    def skipped?(device, key) = skipped(device).include?(key) && !learned?(device, key)

    def next_key(device, after: nil)
      list = keys(device)
      list = list.drop((list.index(after) || -1) + 1) if after
      list.find { |k| !learned?(device, k) && !skipped?(device, k) }
    end

    def previous_key(device, key)
      list = keys(device)
      i = list.index(key)
      list[i - 1] if i&.positive?
    end

    def counts(device)
      list = keys(device)
      learned = list.count { |k| learned?(device, k) }
      jumped = list.count { |k| skipped?(device, k) }
      { "learned" => learned, "skipped" => jumped, "missing" => list.size - learned - jumped, "total" => list.size }
    end

    # Texto do passo: "Desligar" ou "Refrigerar, Auto, 22 °C".
    def label(key)
      return I18n.t("ir_learn.off") if key == "off"

      parts = parse_key(key) or return key.to_s

      mode, fan, temp = parts
      [ mode_label(mode), fan_label(fan), "#{temp} °C" ].join(", ")
    end

    def mode_label(value) = I18n.t("ir_learn.modes.#{IrCodes.fold(value)}", default: value.to_s)
    def fan_label(value) = I18n.t("ir_learn.fans.#{IrCodes.fold(value)}", default: value.to_s)

    # --- transporte ---

    def transports(site) = IrClimate.transports(site).select { |p| Drivers.klass(p.device.driver)&.method_defined?(:learn) }

    def transport(device)
      id = state(device)["transport"].presence || device.address.to_h["ir_transport"].presence or return nil
      transports(device.site).find { |p| p.id.to_s == id.to_s }
    end

    def format_of(point) = Drivers.klass(point.device.driver)::IR_FORMAT

    # --- passo 1: o que o controle tem ---

    def save_choice!(device, modes:, fans:, temp_min:, temp_max:, transport_id:)
      raise Error, I18n.t("ir_climate.errors.not_ir") unless IrClimate.eligible?(device)

      remote = transports(device.site).find { |p| p.id.to_s == transport_id.to_s } or raise Error, I18n.t("ir_climate.errors.invalid_transport")
      modes = mode_values(device) & Array(modes).map(&:to_s)
      fans = fan_values(device) & Array(fans).map(&:to_s)
      raise Error, I18n.t("ir_learn.errors.no_mode") if modes.empty?
      raise Error, I18n.t("ir_learn.errors.no_fan") if fans.empty?

      lo, hi = temp_bounds(device)
      t_min = Integer(temp_min.to_s, exception: false)
      t_max = Integer(temp_max.to_s, exception: false)
      raise Error, I18n.t("ir_learn.errors.temps", min: lo, max: hi) unless t_min && t_max && t_min.between?(lo, hi) && t_max.between?(lo, hi) && t_min <= t_max

      device.with_lock do
        s = state(device.reload)
        s = reencode(s, format_of(remote))
        s = s.merge("transport" => remote.id.to_s, "modes" => modes, "fans" => fans, "temp_min" => t_min, "temp_max" => t_max, "done" => false)
        address = device.address.to_h.merge("ir_learn" => s)
        address["ir_transport"] = remote.id.to_s if active?(device)
        device.update!(address: address)
      end
      sync_points!(device)
      device
    end

    # Trocar o transporte por um de outro formato (Broadlink ↔ Tuya) converte o que já foi aprendido.
    def reencode(s, to)
      from = s["encoding"].presence
      return s.merge("encoding" => to) if from.nil? || from == to || s["commands"].blank?

      s.merge("encoding" => to, "commands" => deep_map(s["commands"]) { |code| IrCodes::Convert.call(code, from: from, to: to) })
    rescue IrCodes::Error => e
      raise Error, e.message
    end

    def deep_map(node, &block) = node.is_a?(Hash) ? node.transform_values { |v| deep_map(v, &block) } : yield(node)

    # --- passo 2: um código por vez ---

    def name(device, key) = "#{PREFIX}:#{device.id}:#{key}"

    def parse_name(name)
      prefix, id, key = name.to_s.split(":", 3)
      [ id, key ] if prefix == PREFIX && id.present? && key.present?
    end

    def pending(device)
      p = state(device)["pending"].to_h
      return nil if p["key"].blank?

      cmd = ::Command.find_by(id: p["command_id"])
      { "key" => p["key"], "command" => cmd } if cmd
    end

    def waiting?(device) = WAITING.include?(pending(device)&.dig("command")&.status)

    def learn!(device, key, user:)
      raise Error, I18n.t("ir_learn.errors.unknown_key") unless keys(device).include?(key)
      raise Error, I18n.t("ir_learn.errors.busy") if waiting?(device)

      remote = transport(device) or raise Error, I18n.t("ir_climate.errors.invalid_transport")
      cmd = Points::Command.call(remote, "learn", name(device, key), source: "web", user: user)
      update_state!(device) { |s| s.merge("pending" => { "key" => key, "command_id" => cmd.id }) }
      cmd
    end

    def skip!(device, key)
      raise Error, I18n.t("ir_learn.errors.unknown_key") unless keys(device).include?(key)

      update_state!(device) { |s| s.merge("skipped" => (Array(s["skipped"]) | [ key ])) }
    end

    # Testar: manda o código aprendido pelo transporte (pela fila, como qualquer botão). Quem aperta é a pessoa.
    def test!(device, key, user:)
      raise Error, I18n.t("ir_learn.errors.not_learned") unless learned?(device, key)

      remote = transport(device) or raise Error, I18n.t("ir_climate.errors.invalid_transport")
      Points::Command.call(remote, "send", name(device, key), source: "web", user: user)
    end

    def finish!(device)
      raise Error, I18n.t("ir_learn.errors.no_off") unless learned?(device, "off")

      remote = transport(device) or raise Error, I18n.t("ir_climate.errors.invalid_transport")
      activate!(device, remote) { |s| s.merge("done" => true) }
      device
    end

    # Estado do passo na tela: waiting, received, no_code, failed, learned, skipped ou ready.
    def step_state(device, key)
      p = pending(device)
      if p && p["key"] == key
        cmd = p["command"]
        return :waiting if WAITING.include?(cmd.status)
        return :received if cmd.status == "confirmed" && learned?(device, key)
        return :no_code if cmd.status == "failed" && cmd.error.to_s.start_with?(Remotes::NO_CODE)
        return :failed if %w[failed expired].include?(cmd.status)
      end
      return :learned if learned?(device, key)
      return :skipped if skipped?(device, key)

      :ready
    end

    # --- o Remotes chama estes dois (aprender e mandar com nome "ar-ir:…") ---

    # Código recebido do transporte: vai para o aparelho de ar, nunca para os botões do controle.
    def capture(remote, name, code)
      parts = parse_name(name) or return false
      id, key = parts
      device = Device.find_by(id: id, site_id: remote.site_id)
      return true unless device && IrClimate.eligible?(device) && (p = path(key))

      activate = false
      device.with_lock do
        s = reencode(state(device.reload), format_of(remote)) # o código chega no formato deste transporte
        commands = s["commands"].is_a?(Hash) ? s["commands"].deep_dup : {}
        put(commands, p, code)
        s = s.merge("commands" => commands, "skipped" => Array(s["skipped"]) - [ key ])
        s = s.merge("transport" => remote.id.to_s) if s["transport"].blank?
        activate = commands["off"].present?
        device.update!(address: device.address.to_h.merge("ir_learn" => s))
      end
      activate ? activate!(device, remote) : sync_points!(device)
      true
    end

    def send_code(remote, name)
      parts = parse_name(name) or return nil
      id, key = parts
      device = Device.find_by(id: id, site_id: remote.site_id) or return nil
      code = code(device, key) or return nil
      IrCodes::Convert.call(code, from: state(device)["encoding"].presence || format_of(remote), to: format_of(remote))
    end

    def sendable?(remote, name)
      parts = parse_name(name) or return false
      id, key = parts
      device = Device.find_by(id: id, site_id: remote.site_id)
      device.present? && learned?(device, key)
    end

    # --- o ar com o conjunto aprendido (igual ao da biblioteca) ---

    def climate(device)
      s = state(device)
      entry = { "id" => SET_ID, "manufacturer" => I18n.t("ir_learn.manufacturer"), "models" => [], "encoding" => s["encoding"].to_s, "unit" => "C" }
      IrCodes::Climate.new(entry, { "commands" => chosen_commands(device) })
    end

    # Só os códigos do que está marcado no passo 1 (desmarcar um modo tira ele do ar sem apagar o código).
    def chosen_commands(device)
      out = {}
      keys(device).each { |k| (p = path(k)) && (c = code(device, k)) && put(out, p, c) }
      out
    end

    # Modos, ventilações e temperaturas que têm ao menos um código, na ordem do mapa.
    def available(device)
      combos = keys(device).drop(1).select { |k| learned?(device, k) }.map { |k| parse_key(k) }
      { "modes" => mode_values(device) & combos.map(&:first), "fans" => fan_values(device) & combos.map(&:second),
        "temps" => combos.map(&:third).uniq.sort }
    end

    # Os pontos do ar acompanham os códigos (com o aprendido valendo) ou voltam ao mapa.
    def sync_points!(device)
      c = conf(device)
      by_field = Tuya::IrAc.ir_points(device).index_by { |p| p.address["ir_ac"] }
      if active?(device)
        a = available(device)
        ch = choice(device)
        update_point(by_field["mode"], options: a["modes"].presence || ch["modes"])
        update_point(by_field["wind"], options: a["fans"].presence || ch["fans"])
        update_point(by_field["temp"], min: a["temps"].first || ch["temp_min"], max: a["temps"].last || ch["temp_max"])
      else
        update_point(by_field["mode"], options: Array(c.dig("mode", "values")).map(&:to_s))
        update_point(by_field["wind"], options: Array(c.dig("wind", "values")).map(&:to_s))
        update_point(by_field["temp"], min: c.dig("temp", "min"), max: c.dig("temp", "max"))
      end
    end

    def update_point(point, **attrs)
      return unless point

      attrs = attrs.reject { |k, v| v.nil? || (k == :options && v.empty?) }
      changed = attrs.reject { |k, v| k == :options ? point.option_values == v : point.public_send(k).to_d == v.to_d }
      point.update_columns(changed) if changed.any? # rubocop:disable Rails/SkipsModelValidations -- só a lista/faixa do ponto, sem mexer no valor
    end

    # Combinação pedida sem código: 422 antes de criar o Command (Points::Command#new_value).
    def check!(point, value)
      device = point.device
      return unless active?(device) && Tuya::IrAc.ir?(point)

      field = point.address["ir_ac"]
      return if field == "power" && value != true

      siblings = Tuya::IrAc.ir_points(device).index_by { |p| p.address["ir_ac"] }
      c = conf(device)
      values = Tuya::IrAc::FIELDS.to_h { |f| [ f, siblings[f]&.value.nil? ? c.dig(f, "default") : siblings[f].value ] }
      values[field] = value
      combo = key(values["mode"], values["wind"], values["temp"].to_f.round)
      return if keys(device).include?(combo) && learned?(device, combo)

      raise Points::Command::Error.new(:no_ir_code, I18n.t("ir_learn.errors.no_code", combo: label(combo)))
    end

    def summary(device)
      return nil unless started?(device) || active?(device)

      counts(device).merge("started" => started?(device), "done" => done?(device), "has_off" => learned?(device, "off"))
    end

    def put(hash, path, code)
      *dirs, leaf = path
      dirs.inject(hash) { |h, k| h[k] = h[k].is_a?(Hash) ? h[k] : {} }[leaf] = code
      hash
    end

    def update_state!(device)
      device.with_lock do
        device.reload
        device.update!(address: device.address.to_h.merge("ir_learn" => yield(state(device).dup)))
      end
      device
    end

    def activate!(device, remote)
      device.with_lock do
        device.reload
        s = state(device).dup
        s = yield(s) if block_given?
        device.update!(address: device.address.to_h.merge("ir_learn" => s, "ir_codes" => SET_ID, "ir_transport" => remote.id.to_s))
      end
      IrClimate.sync!(device, remote.quality)
      sync_points!(device)
    end
  end
end
