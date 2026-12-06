module Health
  module Checks
    # Luzes com hora fixa (issues#124): automação publicada e ligada ou agenda
    # ligada que acende luz por horário fixo, com a sugestão do pôr do sol
    # (Automations::SunSuggestion, a mesma regra do editor). Só informa: `warn`,
    # sem aviso, com o link para o editor ou a edição da agenda. Leve (roda no
    # Integrator::Report a cada 5 min): o ano de sol sai uma vez por local, do cache.
    class SunLights < Check
      describe key: "sun_lights", label: "Luzes com hora fixa", icon: "sun", alerts: false
      texts "pt-BR" => { none: "Nenhuma luz por hora fixa", automation: "%{site}: automação %{name}", schedule: "%{site}: agenda %{name}",
                         suggest: "Liga às %{at}; %{when} acompanharia o sol (hoje acenderia às %{lit}).",
                         no_location: "Liga às %{at}. Cadastre a localização do local para usar o pôr do sol.",
                         edit: "Abrir no editor", edit_schedule: "Editar a agenda", add_location: "Cadastrar a localização" },
            en: { label: "Lights on a fixed time", none: "No lights on a fixed time", automation: "%{site}: automation %{name}", schedule: "%{site}: schedule %{name}",
                  suggest: "Turns on at %{at}; %{when} would follow the sun (today it would turn on at %{lit}).",
                  no_location: "Turns on at %{at}. Add the site's location to use sunset.",
                  edit: "Open in the editor", edit_schedule: "Edit the schedule", add_location: "Add the location" },
            es: { label: "Luces a hora fija", none: "Ninguna luz a hora fija", automation: "%{site}: automatización %{name}", schedule: "%{site}: agenda %{name}",
                  suggest: "Se enciende a las %{at}; %{when} seguiría al sol (hoy se encendería a las %{lit}).",
                  no_location: "Se enciende a las %{at}. Registra la ubicación del lugar para usar el atardecer.",
                  edit: "Abrir en el editor", edit_schedule: "Editar la agenda", add_location: "Registrar la ubicación" }

      def self.items(_tenant)
        list = automations + schedules
        list.empty? ? [ item(key: "none", status: "ok", title: text(:none)) ] : list
      end

      def self.automations
        Automation.where(kind: "automation", enabled: true).where("version > 0").includes(:site).order(:name).filter_map do |a|
          next unless Automations::SunSuggestion.automation_candidate?(a)

          s = Automations::SunSuggestion.for_definition(a.site, a.definition).first or next
          finding("automation:#{a.id}", text(:automation, site: a.site.name, name: a.name), s, a.site,
                  { label: text(:edit), url: routes.edit_automation_path(a) })
        end
      end

      def self.schedules
        Schedule.where(enabled: true, kind: "time").includes(:site, :scene, point: %i[device tags]).order(:name).filter_map do |sc|
          s = Automations::SunSuggestion.for_schedule(sc) or next
          finding("schedule:#{sc.id}", text(:schedule, site: sc.site.name, name: sc.name), s, sc.site,
                  { label: text(:edit_schedule), url: routes.edit_schedule_path(sc, **(s.location ? { sol: 1 } : {})) })
        end
      end

      def self.finding(key, title, s, site, fix)
        return item(key: key, status: "warn", title: title, detail: text(:no_location, at: s.at), fix: { label: text(:add_location), url: routes.edit_site_path(site) }) unless s.location

        item(key: key, status: "warn", title: title, fix: fix,
             detail: text(:suggest, at: s.at, when: s.when_label, lit: s.lit_today.strftime("%H:%M")))
      end

      def self.routes = Rails.application.routes.url_helpers
    end
  end
end
