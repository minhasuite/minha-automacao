module HelperTypes
  # Presença simulada (modo férias, issues#131): com a casa vazia, acende e
  # apaga as luzes escolhidas como a família costuma fazer. O padrão de cada
  # luz sai do histórico (`readings`) do mesmo dia da semana nas últimas N
  # semanas, no fuso do local: um minuto entra no plano se a luz estava acesa
  # nele em pelo menos metade das semanas com dado. O plano do dia é feito ao
  # ligar, ao salvar e na virada do dia local, e fica em `address.state`; o
  # relógio (a cada minuto) só lê o plano, nunca as semanas de leitura (o
  # servidor da casa esquenta; o HistoryStats lê a cada minuto e não é modelo
  # aqui).
  #
  # Regras: só age dentro da janela (padrão: do pôr ao nascer do sol); a
  # variação aleatória é sorteada uma vez por intervalo, no plano; não manda
  # comando para luz que já está no valor; apaga só o que ele mesmo acendeu
  # (`state.lit`); ponto crítico nunca (recusado no cadastro e pulado de novo
  # na hora). Automático: liga quando a zona da casa chega a 0 (a tolerância
  # de saída já está em cada pessoa) e desliga quando alguém volta; desligado
  # à mão com a casa vazia, fica desligado até a próxima saída.
  #
  # Comando: `source: "automation"`, `origin:` o próprio helper
  # (`origin_point_id`) e `origin_kind: "helper"` (o "Por que isso aconteceu?").
  # Em sombra o comando não sai e o Shadow registra o "teria feito".
  class PresenceSim < Plugin
    ACTIVATIONS = %w[manual auto].freeze
    WEEKS = (1..8)
    JITTER = (0..30)
    DEFAULTS = { "activation" => "manual", "weeks" => 4, "jitter_min" => 15 }.freeze
    LIGHT_CAPS = %w[onoff dimmer].freeze
    MAX_LIGHTS = 40
    MAX_LOG = 20
    MIN_RUN = 5 # minutos: aceso por menos que isso não entra no plano
    DAY = 1440
    STATUSES = %w[sent shadow failed skipped].freeze

    describe key: "presence_sim", title: "Presença simulada", icon: "light-bulb", capability: "onoff",
             description: "Modo férias: com a casa vazia, acende e apaga as luzes no horário de costume, aprendido do histórico. Nunca aciona ponto crítico."
    fields [ :activation, :weeks, :jitter_min, :after, :before, { lights: [] } ]
    texts "pt-BR" => {
            no_lights: "Escolha ao menos uma luz.", critical: "Ponto crítico não entra na presença simulada: %{names}.",
            not_light: "Só luzes que recebem comando (liga/desliga ou dimmer): %{names}.", too_many: "No máximo %{max} luzes.",
            weeks: "Semanas de histórico de 1 a 8.", jitter: "Variação de 0 a 30 minutos.",
            window: "Janela: use HH:MM, sunrise ou sunset (com deslocamento opcional, ex.: sunset-30m).",
            sun: "O local precisa de latitude e longitude para usar o pôr e o nascer do sol.",
            no_people: "O modo automático precisa de ao menos uma pessoa cadastrada no local.",
            "activation.manual" => "Manual", "activation.auto" => "Automático (casa vazia)",
            summary: "%{lights} · %{activation} · %{window}", lights: { one: "1 luz", other: "%{count} luzes" },
            sunset: "pôr do sol", sunrise: "nascer do sol",
            next_on: "Ativo · %{light} acende às %{time}", next_off: "Ativo · %{light} apaga às %{time}", idle: "Ativo · nada mais hoje",
            "reason.no_history" => "Sem histórico suficiente: dado em %{have} de %{need} semanas.",
            "reason.never_on" => "Não costuma ficar acesa neste dia da semana dentro da janela.",
            "reason.critical" => "Ponto crítico: nunca comandado.", "reason.gone" => "Ponto removido ou sem comando.",
            "log.on" => "Acender", "log.off" => "Apagar", "log.start" => "Modo ligado", "log.stop" => "Modo desligado",
            "why.empty" => "A casa ficou vazia.", "why.back" => "Alguém voltou.", "why.manual" => "À mão.",
            "status.sent" => "Enviado", "status.shadow" => "Teria feito (sombra)", "status.failed" => "Falhou", "status.skipped" => "Não enviado"
          },
          en: {
            title: "Simulated presence", description: "Vacation mode: when nobody is home, turns the lights on and off at the usual times, learned from the history. Never touches a critical point.",
            no_lights: "Choose at least one light.", critical: "A critical point can't be part of simulated presence: %{names}.",
            not_light: "Only lights that accept commands (on/off or dimmer): %{names}.", too_many: "At most %{max} lights.",
            weeks: "History weeks from 1 to 8.", jitter: "Variation from 0 to 30 minutes.",
            window: "Window: use HH:MM, sunrise or sunset (optional offset, e.g. sunset-30m).",
            sun: "The site needs latitude and longitude to use sunset and sunrise.",
            no_people: "Automatic mode needs at least one person registered at the site.",
            "activation.manual" => "Manual", "activation.auto" => "Automatic (empty home)",
            summary: "%{lights} · %{activation} · %{window}", lights: { one: "1 light", other: "%{count} lights" },
            sunset: "sunset", sunrise: "sunrise",
            next_on: "On · %{light} turns on at %{time}", next_off: "On · %{light} turns off at %{time}", idle: "On · nothing else today",
            "reason.no_history" => "Not enough history: data in %{have} of %{need} weeks.",
            "reason.never_on" => "Usually not on this weekday within the window.",
            "reason.critical" => "Critical point: never commanded.", "reason.gone" => "Point removed or not commandable.",
            "log.on" => "Turn on", "log.off" => "Turn off", "log.start" => "Mode on", "log.stop" => "Mode off",
            "why.empty" => "The home became empty.", "why.back" => "Someone came back.", "why.manual" => "By hand.",
            "status.sent" => "Sent", "status.shadow" => "Would have done (shadow)", "status.failed" => "Failed", "status.skipped" => "Not sent"
          },
          es: {
            title: "Presencia simulada", description: "Modo vacaciones: con la casa vacía, enciende y apaga las luces en el horario de costumbre, aprendido del historial. Nunca acciona un punto crítico.",
            no_lights: "Elige al menos una luz.", critical: "Un punto crítico no entra en la presencia simulada: %{names}.",
            not_light: "Solo luces que reciben comandos (encendido/apagado o dimmer): %{names}.", too_many: "Como máximo %{max} luces.",
            weeks: "Semanas de historial de 1 a 8.", jitter: "Variación de 0 a 30 minutos.",
            window: "Ventana: usa HH:MM, sunrise o sunset (desplazamiento opcional, ej.: sunset-30m).",
            sun: "El sitio necesita latitud y longitud para usar la puesta y la salida del sol.",
            no_people: "El modo automático necesita al menos una persona registrada en el sitio.",
            "activation.manual" => "Manual", "activation.auto" => "Automático (casa vacía)",
            summary: "%{lights} · %{activation} · %{window}", lights: { one: "1 luz", other: "%{count} luces" },
            sunset: "puesta del sol", sunrise: "salida del sol",
            next_on: "Activo · %{light} se enciende a las %{time}", next_off: "Activo · %{light} se apaga a las %{time}", idle: "Activo · nada más hoy",
            "reason.no_history" => "Historial insuficiente: datos en %{have} de %{need} semanas.",
            "reason.never_on" => "No suele estar encendida este día de la semana dentro de la ventana.",
            "reason.critical" => "Punto crítico: nunca se acciona.", "reason.gone" => "Punto eliminado o sin comandos.",
            "log.on" => "Encender", "log.off" => "Apagar", "log.start" => "Modo encendido", "log.stop" => "Modo apagado",
            "why.empty" => "La casa quedó vacía.", "why.back" => "Alguien volvió.", "why.manual" => "A mano.",
            "status.sent" => "Enviado", "status.shadow" => "Habría hecho (sombra)", "status.failed" => "Falló", "status.skipped" => "No enviado"
          }

    class << self
      # ---- cadastro ----------------------------------------------------------

      # Luzes que o formulário oferece: liga/desliga ou dimmer que recebem
      # comando, fora helpers (menos "mudar o tipo de um interruptor") e o
      # liga/desliga de automação. Inclui as críticas (a tela mostra, travadas).
      def candidates(site)
        site.points.includes(:device, :area).where(capability: LIGHT_CAPS, writable: true, disabled: false)
            .where("points.helper IS NULL OR points.helper = 'switch_as_x'").ordered
            .reject { |p| AutomationPoints.automation?(p) }
      end

      def light?(point) = LIGHT_CAPS.include?(point.capability) && point.writable && (point.helper.nil? || point.helper == "switch_as_x") && !AutomationPoints.automation?(point)
      def critical?(point) = point.risk == "critical"
      def people?(site) = People.persons(site).exists?

      # Janela padrão: do pôr ao nascer do sol; sem coordenadas no local, 18:00 a 06:00.
      def default_window(site) = site.latitude && site.longitude ? %w[sunset sunrise] : %w[18:00 06:00]

      def assign(point, form)
        a = point.address
        point.writable = true
        point.data_type = "bool"
        ids = (form.key?("lights") ? Array(form["lights"]) : Array(a["lights"])).map(&:to_s).compact_blank.uniq
        found = point.site.points.where(id: ids).index_by { |p| p.id.to_s }
        chosen = ids.filter_map { |id| found[id] }
        crit = chosen.select { |p| critical?(p) }
        bad = chosen.reject { |p| light?(p) && p.id != point.id }
        point.errors.add(:base, text(:no_lights)) if chosen.empty?
        point.errors.add(:base, text(:too_many, max: MAX_LIGHTS)) if chosen.size > MAX_LIGHTS
        point.errors.add(:base, text(:critical, names: crit.map(&:name).join(", "))) if crit.any?
        point.errors.add(:base, text(:not_light, names: bad.map(&:name).join(", "))) if bad.any?

        activation = form.fetch("activation", a["activation"]).to_s.presence_in(ACTIVATIONS) || DEFAULTS["activation"]
        weeks = int(form, a, "weeks")
        jitter = int(form, a, "jitter_min")
        point.errors.add(:base, text(:weeks)) unless WEEKS.cover?(weeks)
        point.errors.add(:base, text(:jitter)) unless JITTER.cover?(jitter)
        after, before = window_fields(point, form)
        if [ after, before ].all? { |s| s.match?(TimesOfDay::SPEC) }
          point.errors.add(:base, text(:sun)) if "#{after}#{before}".include?("sun") && !(point.site.latitude && point.site.longitude)
        else
          point.errors.add(:base, text(:window))
        end
        point.errors.add(:base, text(:no_people)) if activation == "auto" && !people?(point.site)
        home = activation == "auto" && point.errors.empty? ? Zone.home(point.site) : nil

        point.address = a.merge("lights" => chosen.map(&:id), "activation" => activation, "weeks" => weeks, "jitter_min" => jitter,
                                "after" => after, "before" => before, "sources" => [ home&.id ].compact)
      end

      # Inteiro do formulário (vazio = padrão; texto ou fração = -1, que a validação recusa).
      def int(form, address, key)
        raw = (form.key?(key) ? form[key] : address.fetch(key, DEFAULTS[key])).to_s.strip
        raw.empty? ? DEFAULTS[key] : Integer(raw, 10, exception: false) || -1
      end

      def window_fields(point, form)
        defaults = default_window(point.site)
        %w[after before].each_with_index.map do |k, i|
          form.fetch(k, point.address[k]).to_s.strip.delete(" ").presence || defaults[i]
        end
      end

      def initial_value(_point) = false
      def drives_points? = true
      def clocked? = true

      # Salvou (novo ou editado): refaz o plano (a tela mostra o motivo de cada luz) e confere a presença.
      def saved(point, _fresh)
        now = Time.current
        st = state(point).deep_dup
        plan!(point, now, st)
        was_on = point.value == true
        presence!(point, now, st) # se ligar agora, o start! já roda o plano
        run!(point, now, st) if was_on && point.value == true
        save_state!(point, st)
      end

      # Zona da casa mudou (ela está em `sources` no automático).
      def refresh!(point, now = Time.current) = tick(point, now)

      def tick(point, now)
        before = state(point)
        st = before.deep_dup
        presence!(point, now, st)
        if point.value == true
          plan!(point, now, st) if st["day"] != local(point, now).to_date.iso8601
          run!(point, now, st)
        end
        save_state!(point, st) if st != before
      end

      # Liga/desliga à mão (painel, web, app, automação).
      def execute(point, command, value)
        want = Points::Command.new(point, command, value).new_value
        now = Time.current
        st = state(point).deep_dup
        if want && point.value != true
          start!(point, now, "manual", st)
        elsif !want && point.value == true
          stop!(point, now, "manual", st)
          st["manual_off"] = true if auto?(point) && home_count(point) == 0
        else
          point.report!(want)
        end
        save_state!(point, st)
      end

      def reset!(point)
        st = state(point).deep_dup
        point.value == true ? stop!(point, Time.current, "manual", st) : point.report!(false)
        save_state!(point, st)
      end

      # ---- presença ----------------------------------------------------------

      def auto?(point) = point.address["activation"] == "auto"
      def home_zone(site) = site.points.where(helper: Zone.key).find_by("address->>'home' = 'true'")

      def home_count(point)
        z = home_zone(point.site)
        z&.quality == "good" && z.value.is_a?(Numeric) ? z.value.to_i : nil
      end

      # Liga com a casa vazia (a menos que tenha sido desligado à mão nesta
      # saída); desliga quando a zona passa de 0 para 1 ou mais.
      def presence!(point, now, st)
        return unless auto?(point) && people?(point.site)

        n = home_count(point) or return
        was = st["zone_was"]
        if n >= 1
          st["manual_off"] = false
          stop!(point, now, "back", st) if point.value == true && was == 0
        elsif point.value != true && !st["manual_off"]
          start!(point, now, "empty", st)
        end
        st["zone_was"] = n
      end

      # O plano vai para o banco antes do report!: o aviso ao vivo da lista já lê a próxima ação.
      def start!(point, now, why, st)
        st["manual_off"] = false
        st["lit"] = []
        log!(st, now, nil, "start", "sent", text("why.#{why}"))
        plan!(point, now, st)
        save_state!(point, st)
        point.report!(true)
        run!(point, now, st)
      end

      # Desliga o modo e depois apaga só as luzes que ele acendeu.
      def stop!(point, now, why, st)
        point.report!(false)
        log!(st, now, nil, "stop", "sent", text("why.#{why}"))
        ids = Array(st["lit"]).dup # turn! tira do st["lit"]: iterar sobre a cópia
        lights = lights_by_id(point, ids)
        ids.each { |id| (l = lights[id]) && turn!(point, l, false, st, now) }
        st["lit"] = []
      end

      # ---- plano -------------------------------------------------------------

      def zone(point) = ActiveSupport::TimeZone[point.site.timezone] || Time.zone
      def local(point, now) = now.in_time_zone(zone(point))
      def day_start(point, day) = zone(point).local(day.year, day.month, day.day)

      # Trechos da janela no dia, em minutos desde a meia-noite local ([[de, até]]).
      def window_segments(point, day)
        z = zone(point)
        s = TimesOfDay.at(point.address["after"], point.site, day, z)
        e = TimesOfDay.at(point.address["before"], point.site, day, z)
        return [] unless s && e

        base = day_start(point, day)
        a = ((s - base) / 60).round.clamp(0, DAY)
        b = ((e - base) / 60).round.clamp(0, DAY)
        a <= b ? [ [ a, b ] ] : [ [ 0, b ], [ a, DAY ] ].reject { |x, y| x == y }
      end

      # Plano do dia local de `now` para cada luz, com a variação já sorteada.
      def plan!(point, now, st)
        day = local(point, now).to_date
        segments = window_segments(point, day)
        inside = Array.new(DAY, false)
        segments.each { |a, b| (a...b).each { |m| inside[m] = true } }
        found = lights_by_id(point, Array(point.address["lights"]))
        plan = {}
        skipped = {}
        Array(point.address["lights"]).each do |id|
          light = found[id]
          next skipped[id] = { "reason" => "gone" } unless light && light?(light)
          next skipped[id] = { "reason" => "critical" } if critical?(light)

          runs, have = learn(point, light, day, inside)
          need = (point.address["weeks"].to_i / 2.0).ceil
          next skipped[id] = { "reason" => "no_history", "have" => have, "need" => need } if have < need
          next skipped[id] = { "reason" => "never_on" } if runs.empty?

          plan[id] = runs.filter_map { |a, b| item(point, day, a, b, segments) }
        end
        st.merge!("day" => day.iso8601, "plan" => plan, "skipped" => skipped)
      end

      # Histórico do mesmo dia da semana nas últimas N semanas → [trechos acesos típicos, semanas com dado].
      def learn(point, light, day, inside)
        counts = Array.new(DAY, 0)
        have = 0
        (1..point.address["weeks"].to_i).each do |k|
          start = day_start(point, day - (7 * k))
          stop = start + 1.day
          list = Reading.where(point_id: light.id, at: start...stop).order(:at).pluck(:at, :value)
          before = Reading.where(point_id: light.id, at: (start - 7.days)...start).order(at: :desc).limit(1).pluck(:value).first
          next if list.empty? && before.nil?

          have += 1
          on = lit_value?(before)
          cursor = 0
          list.each do |at, v|
            m = ((at - start) / 60).floor.clamp(0, DAY)
            (cursor...m).each { |i| counts[i] += 1 } if on
            cursor = m
            on = lit_value?(v)
          end
          (cursor...DAY).each { |i| counts[i] += 1 } if on
        end
        return [ [], have ] if have.zero?

        need = (have / 2.0).ceil
        [ runs(Array.new(DAY) { |m| inside[m] && counts[m] >= need }), have ]
      end

      def lit_value?(v) = v.to_f.positive?

      # Minutos marcados → [[de, até]], fora os curtos demais.
      def runs(marks)
        out = []
        start = nil
        (0..DAY).each do |m|
          if m < DAY && marks[m]
            start ||= m
          elsif start
            out << [ start, m ] if m - start >= MIN_RUN || start.zero? || m == DAY
            start = nil
          end
        end
        out
      end

      # Um intervalo do plano: acende e apaga com variação, sem sair do trecho da janela.
      # Termina na meia-noite = sem "apagar" (o plano do dia seguinte continua ou apaga).
      def item(point, day, a, b, segments)
        sa, sb = segments.find { |x, y| a >= x && b <= y } || [ a, b ]
        j = point.address["jitter_min"].to_i
        on = a.zero? ? 0 : (a + jitter(j)).clamp(sa, sb)
        off = b == DAY ? nil : (b + jitter(j)).clamp(sa, sb)
        return if off && off - on < 1

        base = day_start(point, day)
        { "on" => (base + on.minutes).iso8601, "off" => off && (base + off.minutes).iso8601 }
      end

      def jitter(max) = max.positive? ? rand(-max..max) : 0

      # ---- execução ----------------------------------------------------------

      # Minuto a minuto, só pelo plano: acende no começo de cada intervalo (uma
      # vez) e apaga as que ele acendeu quando nenhum intervalo delas está valendo.
      def run!(point, now, st)
        plan = st["plan"].to_h
        lit = Array(st["lit"])
        lights = lights_by_id(point, plan.keys | lit)
        covered = []
        plan.each do |id, items|
          items.each do |it|
            on = Time.zone.parse(it["on"])
            off = it["off"] && Time.zone.parse(it["off"])
            next if now < on

            if off && now >= off
              it["done"] = true
              next
            end
            covered << id
            next if it["done"]

            it["done"] = true
            (light = lights[id]) && turn!(point, light, true, st, now)
          end
        end
        Array(st["lit"]).reject { |id| covered.include?(id) }.each do |id|
          (light = lights[id]) ? turn!(point, light, false, st, now) : st["lit"].delete(id)
        end
      end

      def lights_by_id(point, ids) = point.site.points.where(id: ids).index_by { |p| p.id.to_s }
      def lit_now?(light) = light.value == true || (light.value.is_a?(Numeric) && light.value.positive?)

      # Um comando numa luz (nunca crítica; nada se já está no valor, menos o
      # apagar em sombra, que registra o "teria feito"). Erro numa luz não para as outras.
      def turn!(point, light, on, st, now)
        st["lit"] = Array(st["lit"])
        if critical?(light)
          st["lit"].delete(light.id.to_s)
          return
        end
        return if on && lit_now?(light) # já acesa (por alguém, ou por nós na véspera): nada a mandar
        if !on && !lit_now?(light) && !Shadow.site?(light.site)
          st["lit"].delete(light.id.to_s)
          return
        end

        cmd, val = light.capability == "dimmer" ? [ "set", on ? (light.max || 100).to_f : (light.min || 0).to_f ] : [ on ? "on" : "off", nil ]
        status, detail = send!(point, light, cmd, val)
        if on
          st["lit"] |= [ light.id.to_s ] if %w[sent shadow].include?(status)
        else
          st["lit"].delete(light.id.to_s)
        end
        log!(st, now, light, on ? "on" : "off", status, detail)
      end

      def send!(point, light, cmd, val)
        c = Points::Command.call(light, cmd, val, source: "automation", user: nil, origin: point, origin_kind: "helper", origin_id: point.id)
        return [ "skipped", c.error ] if c.status == "skipped"
        return [ "failed", c.error ] if c.status == "failed" || c.error.present?

        [ "sent", nil ]
      rescue Shadow::Blocked => e
        [ "shadow", e.message ]
      rescue Points::Command::Error => e
        [ "failed", e.message ]
      rescue StandardError => e
        Rails.error.report(e, handled: true)
        [ "failed", e.message ]
      end

      def log!(st, now, light, action, status, detail)
        entry = { "at" => now.iso8601, "point_id" => light&.id, "name" => light&.name, "action" => action, "status" => status, "detail" => detail&.to_s&.truncate(200) }
        st["log"] = ([ entry.compact ] + Array(st["log"])).first(MAX_LOG)
      end

      # ---- tela --------------------------------------------------------------

      def log(point) = Array(state(point)["log"])
      def plan(point) = state(point)["plan"].to_h
      def skipped(point) = state(point)["skipped"].to_h

      def reason_text(info)
        text("reason.#{info['reason']}", have: info["have"].to_i, need: info["need"].to_i)
      end

      # Próxima ação do plano: [luz, :on/:off, hora] (nil = nada mais hoje).
      def next_action(point, now = Time.current)
        st = state(point)
        lit = Array(st["lit"])
        names = lights_by_id(point, st["plan"].to_h.keys)
        events = st["plan"].to_h.flat_map do |id, items|
          items.flat_map do |it|
            on = Time.zone.parse(it["on"])
            off = it["off"] && Time.zone.parse(it["off"])
            list = []
            list << [ id, :on, on ] if on > now && !it["done"]
            list << [ id, :off, off ] if off && off > now && (on > now || lit.include?(id))
            list
          end
        end
        id, kind, at = events.min_by(&:last)
        id && names[id] ? [ names[id], kind, at ] : nil
      end

      def value_text(point)
        return unless point.value == true

        light, kind, at = next_action(point)
        return text(:idle) unless light

        text(kind == :on ? :next_on : :next_off, light: light.name, time: I18n.l(at.in_time_zone(zone(point)), format: "%H:%M"))
      end

      def window_label(point)
        label = ->(s) { s.to_s.sub("sunset", text(:sunset)).sub("sunrise", text(:sunrise)) }
        "#{label.(point.address['after'])} → #{label.(point.address['before'])}"
      end

      def summary(point)
        n = Array(point.address["lights"]).size
        text(:summary, lights: text(n == 1 ? "lights.one" : "lights.other", count: n),
                       activation: text("activation.#{point.address['activation'] || 'manual'}"), window: window_label(point))
      end
    end
  end
end
