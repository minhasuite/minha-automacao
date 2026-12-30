module Dashboards
  # Rodízio de painéis no aparelho (minhasuite/issues#409): os passos do PanelDevice que valem para a pessoa agora.
  # Passo cujo painel sumiu, que está num local que ela não vê, num painel que o papel dela não vê ou numa visão que
  # sumiu (ou que o papel não vê, ou que virou aba-link) é pulado sem erro. A web (quiosque, `?rodizio=<n>`, n = a
  # posição na lista válida) e o app (GET /api/v1/panel_devices/current) leem daqui, e o app só obedece.
  class Rotation
    Step = Data.define(:dashboard, :site, :view, :seconds) do
      def as_json(*) = { "dashboard_id" => dashboard.id, "site_id" => site.id, "view" => view, "seconds" => seconds }
    end

    # As visões do painel publicado que podem ser passo (sem aba-link), com o papel (nil = todas).
    def self.views_of(dashboard, role = nil)
      Array(dashboard.published["views"]).reject { |v| Dashboards.link?(v) }
                                         .select { |v| role.nil? || Dashboards.role_ok?(v["visible_if"], role) }
    end

    def self.for(device, user) = new(device, user)

    attr_reader :device

    def initialize(device, user)
      @device = device
      @user = user
    end

    def steps
      @steps ||= device&.rotation? && @user ? device.rotation_steps.filter_map { |st| step(st) } : []
    end

    def any? = steps.any?
    def effect = device&.rotation_effect || PanelDevice::ROTATION_EFFECT_DEFAULT
    def resume_s = device&.rotation_resume_s || PanelDevice::ROTATION_RESUME_DEFAULT

    # O passo n (laço: passa do fim volta ao começo).
    def at(n) = steps.empty? ? nil : steps[n.to_i % steps.size]

    def as_json(*) = { "steps" => steps.map(&:as_json), "effect" => effect, "resume_s" => resume_s }

    private

    def sites = @sites ||= Site.visible_to(@user).to_a.index_by(&:id)
    def dashboards = @dashboards ||= Dashboard.where(id: device.rotation_steps.filter_map { _1["dashboard_id"] }).to_a.index_by(&:id)

    def step(st)
      d = dashboards[st["dashboard_id"]] or return
      site = sites[d.site_id] or return
      role = site.role_for(@user)
      return unless role && d.visible_to?(role, @user)

      view = st["view"].presence
      if view
        found = self.class.views_of(d, role).find { |v| v["id"] == view || v["path"] == view } or return
        view = found["id"]
      end
      sec = st["seconds"]
      return unless sec.is_a?(Integer) && PanelDevice::ROTATION_SECONDS.cover?(sec)

      Step.new(dashboard: d, site: site, view: view, seconds: sec)
    end
  end
end
