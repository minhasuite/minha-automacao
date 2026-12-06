module Dashboards
  module Presets
    # "Casa do cliente" (issues#126): o painel de quem mora na casa do integrador. A primeira visão, "Casa", traz as
    # cenas em botões grandes (`scene_bar` com `size: "large"`); depois uma visão por área do local que tenha ao menos
    # um ponto que se comanda (luz, dimmer, cor, cortina/portão, clima/setpoint, mídia), com o ícone da área.
    #
    # Cada aba de cômodo é uma lista automática em tiles (`query_list` com `display: "tiles"`) sobre o `Points::Query`:
    # aparelho novo da área entra sozinho, sem refazer o painel (área nova pede aplicar de novo). Sem sensores de
    # serviço (bateria, sinal, Wi-Fi: não estão nas capacidades), sem automações (`automation=false`) e sem os pontos
    # da integração Sistema (`system=false`); o tile mostra o nome do ponto e do aparelho, nunca a chave nem a
    # integração. O técnico aplica em Painéis prontos e escolhe quem vê em "Quem vê" (`roles`).
    class ClientHomePreset < Base
      # O que se comanda no dia a dia (a cortina e o portão são `gate`; o dimmer também é a cortina com posição).
      CONTROLS = %w[onoff dimmer color gate setpoint climate media].freeze

      describe key: "client_home", title: "Casa do cliente", icon: "home",
               description: "Para quem mora na casa: cenas grandes no topo e uma aba por cômodo só com o que se comanda, sem nada técnico."
      texts en: { title: "Client home", description: "For the people who live in the house: big scenes on top and one tab per room with only what they control, nothing technical.",
                  gen: { home: "Home", scenes: "Scenes", empty: "Nothing to control in this room yet" } },
            es: { title: "Casa del cliente", description: "Para quien vive en la casa: escenas grandes arriba y una pestaña por ambiente solo con lo que se controla, nada técnico.",
                  gen: { home: "Casa", scenes: "Escenas", empty: "Nada para controlar en este ambiente todavía" } },
            "pt-BR" => { gen: { home: "Casa", scenes: "Cenas", empty: "Nada para comandar neste cômodo ainda" } }

      def self.query(area_id) = { "area" => area_id, "capability" => CONTROLS.join(","), "commandable" => "true", "automation" => "false", "system" => "false", "sort" => "name" }

      # Áreas (não andares) com ao menos um ponto que se comanda, na ordem do local.
      def self.rooms(site)
        q = Points::Query.new(site)
        site.areas.order(:position, :name).reject(&:floor?).select { |a| q.call(query(a.id)).any? }
      end

      def self.build(site, _form)
        list = rooms(site)
        # Sem cena, sem a faixa: o painel abre no primeiro cômodo. Sem cena e sem cômodo, a "Casa" fica vazia e a tela
        # mostra o vazio ilustrado de sempre (Ss::EmptyStateComponent na web, SsEmptyState no app).
        home = []
        home << section("cl-scenes", text("gen.scenes"), "sparkles", [ widget("cl-scene-bar", "scene_bar", desktop: 12, size: "large") ]) if site.scenes.exists?
        views = home.any? || list.empty? ? [ { "id" => "casa", "title" => text("gen.home"), "icon" => "home", "sections" => home } ] : []
        list.each do |area|
          slug = "c-#{area.name.parameterize.presence || area.id.first(8)}".first(40)
          slug = "#{slug}-#{area.id.first(4)}" if views.any? { |v| v["id"] == slug }
          views << { "id" => slug, "title" => area.name, "icon" => area.icon.presence || "view-boards", "area" => area.id,
                     "sections" => [ section("#{slug}-s", area.name, area.icon.presence || "view-boards",
                                             [ widget("#{slug}-list", "query_list", desktop: 12, query: query(area.id), display: "tiles", empty_text: text("gen.empty")) ]) ] }
        end
        { "schema_version" => 1, "favorites" => false, "views" => views }
      end
    end
  end
end
