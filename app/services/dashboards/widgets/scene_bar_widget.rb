module Dashboards
  module Widgets
    # Cenas (F5): botões das cenas marcadas (nenhuma = todas). `size: "large"` (issues#126, painel "Casa do cliente"):
    # botões grandes, área de toque de 48 px no mínimo e dois por linha no celular; sem `size`, a faixa de fichas de sempre.
    class SceneBarWidget < Base
      describe type: "scene_bar", label: "Cenas", icon: "sparkles"
      texts en: { label: "Scenes", size: "Size", sizes: { normal: "Chips (normal)", large: "Large buttons" }, bad_size: "size must be large or empty" },
            es: { label: "Escenas", size: "Tamaño", sizes: { normal: "Fichas (normal)", large: "Botones grandes" }, bad_size: "el tamaño debe ser large o vacío" },
            "pt-BR" => { size: "Tamanho", sizes: { normal: "Fichas (normal)", large: "Botões grandes" }, bad_size: "o tamanho é large ou vazio" }

      SIZES = %w[large].freeze

      def self.errors(w) = w.key?("size") && !SIZES.include?(w["size"]) ? [ text(:bad_size) ] : []

      def self.data(r, w, _binds)
        list = r.site.scenes.order(:name)
        list = list.where(id: w["scenes"]) if w["scenes"].present?
        scenes = list.map do |s|
          risk = Scene.max_risk(Array(s.items).filter_map { |i| r.point(i["point_id"].to_s)&.risk }) # sem uma consulta por cena
          { "id" => s.id, "name" => s.name, "icon" => s.icon, "confirm" => risk != "normal", "can_activate" => SiteMembership.allowed?(r.role, :command, risk: risk) }
        end
        [ { "scenes" => scenes }, [] ]
      end

      def self.permit = [ "size", { "scenes" => [] } ]
      def self.attrs(p, _site = nil) = { "scenes" => Array(p[:scenes]).compact_blank.presence, "size" => p[:size].presence_in(SIZES) }.compact
      def self.form = "web/dashboards/widget_forms/scene_bar"
    end
  end
end
