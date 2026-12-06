module Automations
  # Sugestão do pôr do sol para luz por hora fixa (issues#124): automação
  # (gatilho `time` com `at`) ou agenda (`Schedule` `kind: "time"`) que acende
  # luz recebe a proposta de trocar a hora por "ao pôr do sol (±min)". Só
  # propõe: a troca vai para o rascunho da automação (ou para o formulário da
  # agenda) e quem edita publica.
  #
  # Deslocamento = hora fixa − pôr do sol mais cedo do ano, arredondado a 5 min:
  # no dia mais escuro acende como hoje e no verão acompanha o sol. Mais de 2 h
  # de distância não é "acender ao escurecer" e não sugere; círculo polar (dia
  # sem pôr do sol) também não. "Acende luz" = comando `on` (ou `set` > 0 num
  # dimmer) num ponto de luz (`Assist::Kinds`, ajustável por local) ou cena que
  # liga um. Usado pelo editor, pelas regras simples e pela Saúde.
  module SunSuggestion
    STEP = 5
    MAX_MIN = 120

    # `location: false` = local sem latitude/longitude (só a nota pedindo a localização).
    Result = Data.define(:path, :at, :offset_min, :location, :today_sunset, :lit_today, :earliest, :latest) do
      # "ao pôr do sol -30 min" (ou só "ao pôr do sol" sem deslocamento).
      def when_label
        return I18n.t("automations.sun_suggestion.at_sunset") if offset_min.to_i.zero?

        I18n.t("automations.sun_suggestion.at_sunset_offset", offset: format("%+d", offset_min))
      end
    end

    module_function

    # Sugestões do editor: uma por gatilho de horário que acende luz (`triggers.N`).
    def for_definition(site, definition, today: nil)
      return [] unless lights_on?(site, definition["actions"])

      Array(definition["triggers"]).each_with_index.filter_map do |tr, i|
        build(site, tr["at"], "triggers.#{i}", today) if fixed_time?(tr)
      end
    end

    def for_automation(automation, definition = automation.working_draft, today: nil)
      return [] if automation.script?

      for_definition(automation.site, definition, today: today)
    end

    def for_schedule(schedule, today: nil)
      build(schedule.site, schedule.time_of_day, nil, today) if schedule_candidate?(schedule)
    end

    # Sem o cálculo do sol: só "acende luz por hora fixa" (a Saúde filtra pelo limite depois).
    def automation_candidate?(automation, definition = automation.definition)
      !automation.script? && Array(definition["triggers"]).any? { |tr| fixed_time?(tr) } && lights_on?(automation.site, definition["actions"])
    end

    def schedule_candidate?(schedule)
      schedule.kind == "time" && schedule.time_of_day.present? &&
        (schedule.scene ? scene_lights_on?(schedule.site, schedule.scene) : light_on?(schedule.site, schedule.point, schedule.command, schedule.value))
    end

    def fixed_time?(tr) = tr.is_a?(Hash) && tr["type"] == "time" && tr["enabled"] != false && tr["at"].present? && tr["every"].blank? && tr["at_point"].blank?

    def located?(site) = site.latitude.present? && site.longitude.present?

    # Gatilho novo do rascunho: mesmo id e dias, offset sugerido.
    def sun_trigger(trigger, offset_min)
      { "type" => "sun", "event" => "sunset", "offset" => (offset_min.zero? ? nil : "#{offset_min}m"),
        "days" => trigger["days"], "id" => trigger["id"], "enabled" => trigger["enabled"] }.compact
    end

    def build(site, at, path, today)
      minutes = hhmm(at) or return nil
      return Result.new(path: path, at: at, offset_min: nil, location: false, today_sunset: nil, lit_today: nil, earliest: nil, latest: nil) unless located?(site)

      zone = ActiveSupport::TimeZone[site.timezone] || Time.zone
      today ||= Time.current.in_time_zone(zone).to_date
      year = sunsets(site, today.year) or return nil
      offset = ((minutes - year[:earliest]) / STEP.to_f).round * STEP
      return nil if offset.abs > MAX_MIN

      sunset = Sun.at("sunset", today, site.latitude, site.longitude, zone) or return nil
      sunset = sunset.in_time_zone(zone)
      Result.new(path: path, at: at, offset_min: offset, location: true, today_sunset: sunset, lit_today: sunset + offset.minutes,
                 earliest: clock(year[:earliest]), latest: clock(year[:latest]))
    end

    # Pôr do sol mais cedo e mais tarde do ano (minutos do dia, hora local), uma vez por local e ano.
    def sunsets(site, year)
      key = [ "sun_suggestion", site.latitude.to_s, site.longitude.to_s, site.timezone, year ]
      Rails.cache.fetch(key, expires_in: 1.day) do
        zone = ActiveSupport::TimeZone[site.timezone] || Time.zone
        days = (Date.new(year, 1, 1)..Date.new(year, 12, 31)).map { |d| Sun.at("sunset", d, site.latitude, site.longitude, zone) }
        next nil if days.any?(&:nil?) # círculo polar

        mins = days.map { |t| t = t.in_time_zone(zone); (t.hour * 60) + t.min }
        { earliest: mins.min, latest: mins.max }
      end
    end

    def lights_on?(site, actions)
      walk(actions).any? do |node|
        case node["type"]
        when "command" then light_on?(site, site.points.find_by(id: node["point"]), node["command"], node["value"])
        when "scene" then (scene = site.scenes.find_by(id: node["scene"])) && scene_lights_on?(site, scene)
        else false
        end
      end
    end

    def scene_lights_on?(site, scene)
      points = scene.points
      scene.items.any? { |i| light_on?(site, points[i["point_id"]], i["command"], i["value"]) }
    end

    def light_on?(site, point, command, value)
      return false unless point && Assist::Kinds.match?(site, "light", point)

      command.to_s == "on" || (command.to_s == "set" && point.capability == "dimmer" && value.to_s.tr(",", ".").to_f.positive?)
    end

    # Todas as ações, inclusive as de dentro (então/senão, opções, paralelo); bloco desligado não conta.
    def walk(list)
      Array(list).flat_map do |node|
        next [] unless node.is_a?(Hash) && node["enabled"] != false

        [ node ] + node.values.flat_map { |v| v.is_a?(Array) ? walk(v) : [] }
      end
    end

    def hhmm(at)
      h, m = at.to_s.match(/\A(\d{1,2}):(\d{2})/)&.captures&.map(&:to_i)
      (h * 60) + m if h&.between?(0, 23) && m&.between?(0, 59)
    end

    def clock(minutes) = format("%<h>02d:%<m>02d", h: minutes / 60, m: minutes % 60)
  end
end
