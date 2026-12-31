module Web
  # Configurações → Painéis → Aparelhos (ideia 10): "neste aparelho abre o
  # painel X". A web identifica o navegador pelo cookie assinado `ma_device`
  # (criado ao dar nome ao aparelho); o app manda `X-MA-Device` (também pelas
  # telas do servidor). Cada pessoa gerencia os aparelhos que nomeou;
  # dono e administrador gerenciam todos (o tablet da parede é da casa).
  class PanelDevicesController < ApplicationController
    before_action :load_device, only: %i[update destroy rotation jumps]

    def index
      load_index
    end

    # Dá nome a ESTE aparelho (e escolhe o painel). Na web, cria o cookie se ainda não houver.
    def create
      key = PanelDevice.key_for(request, cookies) || new_web_key
      device = PanelDevice.find_or_initialize_by(key: key)
      raise ActiveRecord::RecordNotFound unless device.new_record? || can_manage?(device)

      device.assign_attributes(device_params.merge(kind: key.split(":").first, user: device.user || current_user, last_seen_at: Time.current,
                                                   user_agent: request.user_agent.to_s.first(200)))
      device.save!
      redirect_to settings_panel_devices_path, notice: t("panel_devices.saved", name: device.name)
    end

    def update
      @device.update!(device_params)
      redirect_to settings_panel_devices_path, notice: t("panel_devices.saved", name: @device.name)
    end

    # Rodízio do aparelho (minhasuite/issues#409): um formulário do servidor (sem JS, para o AppScreen) com os passos,
    # o efeito e a pausa; os botões de cada passo mandam `op` (up-<i>, down-<i>, remove-<i>), "add" acrescenta um
    # passo e "save" (o padrão do Enter) só salva. Passo em painel que a pessoa não vê é descartado, como o painel fixo.
    def rotation
      rot = rotation_params
      steps = rot["steps"]
      case params[:op].to_s
      when "add"
        if steps.size >= PanelDevice::ROTATION_MAX_STEPS
          flash.now[:alert] = t("panel_devices.rotation.full", max: PanelDevice::ROTATION_MAX_STEPS)
        elsif (first = visible_dashboards.first)
          steps << { "dashboard_id" => first[1].id, "view" => nil, "seconds" => 30 }
        end
      when /\Aup-(\d+)\z/ then move(steps, $1.to_i, -1)
      when /\Adown-(\d+)\z/ then move(steps, $1.to_i, 1)
      when /\Aremove-(\d+)\z/ then steps.delete_at($1.to_i)
      end
      @device.rotation = rot
      if flash.now[:alert].nil? && @device.save
        return redirect_to(settings_panel_devices_path(anchor: "pd-#{@device.id}-rot"), notice: t("panel_devices.rotation.saved", name: @device.name)) if params[:op].to_s == "save"

        redirect_to settings_panel_devices_path(anchor: "pd-#{@device.id}-rot")
      else
        flash.now[:alert] ||= t("panel_devices.rotation.invalid")
        load_index(@device)
        render :index, status: :unprocessable_content
      end
    end

    # Pontos que chamam um painel (minhasuite/issues#411): o mesmo formulário do servidor sem JS do rodízio, com uma
    # linha por ponto (ponto, painel e visão, tempo). `op`: "add" acrescenta uma linha, remove-<i> tira, "save" (o
    # padrão do Enter) só salva. Ponto fora dos locais dos painéis que a pessoa vê, painel que ela não vê e tempo fora
    # de 5 a 600 voltam com o erro embaixo do campo (422). Quem edita é o de sempre (quem gerencia o aparelho).
    def jumps
      lines = jumps_params
      case params[:op].to_s
      when "add"
        if lines.size >= PanelDevice::JUMP_MAX
          flash.now[:alert] = t("panel_devices.jumps.full", max: PanelDevice::JUMP_MAX)
        elsif (line = new_jump_line)
          lines << line
        else
          flash.now[:alert] = t("panel_devices.jumps.no_points")
        end
      when /\Aremove-(\d+)\z/ then lines.delete_at($1.to_i)
      end
      @device.jumps = lines
      @device.jump_access = jump_access
      if flash.now[:alert].nil? && @device.save
        notice = (t("panel_devices.jumps.saved", name: @device.name) if params[:op].to_s == "save")
        redirect_to settings_panel_devices_path(anchor: "pd-#{@device.id}-jumps"), notice: notice
      else
        flash.now[:alert] ||= t("panel_devices.jumps.invalid")
        load_index(@device)
        render :index, status: :unprocessable_content
      end
    end

    def destroy
      @device.destroy!
      redirect_to settings_panel_devices_path, notice: t("panel_devices.removed", name: @device.name)
    end

    private

    def load_index(invalid = nil)
      @current_key = PanelDevice.key_for(request, cookies)
      @current = PanelDevice.find_by(key: @current_key) if @current_key
      @devices = manageable.includes(:dashboard, :user).order(:name).to_a
      @devices.map! { |d| invalid && d.id == invalid.id ? invalid : d }
      @dashboards = dashboards
      @rotation_targets = rotation_targets
      # Painéis dos passos com visão de todos os aparelhos numa consulta (a conferência de visão que sumiu).
      ids = @devices.flat_map { |d| d.rotation_steps.select { |st| st["view"].present? }.map { |st| st["dashboard_id"] } }
      @rotation_dashboards = ids.empty? ? {} : Dashboard.where(id: ids.uniq).index_by(&:id)
      @jump_points = jump_points
      # Pontos e painéis das linhas de todos os aparelhos numa consulta (a marca de "não existe mais").
      lines = @devices.flat_map { |d| Array(d.jumps) }
      @jump_known = { points: Point.where(id: lines.filter_map { _1["point_id"] }).pluck(:id).to_set,
                      dashboards: Dashboard.where(id: lines.filter_map { _1["dashboard_id"] }).pluck(:id).to_set }
    end

    def manageable = current_user.admin? ? PanelDevice.all : PanelDevice.where(user: current_user)
    def can_manage?(device) = current_user.admin? || device.user_id == current_user.id

    def load_device
      @device = manageable.find(params[:id])
    end

    # Painéis que a pessoa vê (o aparelho só abre painel que quem está nele vê).
    def dashboards = visible_dashboards.map { |s, d, _| [ "#{s.name} · #{d.name}", d.id ] }

    # [[local, painel, papel]] dos painéis que a pessoa vê.
    def visible_dashboards
      @visible_dashboards ||= Site.visible_to(current_user).order(:name).to_a.flat_map do |s|
        role = s.role_for(current_user)
        Dashboard.ensure_for(s).select { |d| d.visible_to?(role, current_user) }.map { |d| [ s, d, role ] }
      end
    end

    # O select de cada passo: um grupo por painel, com a visão que abre e as visões publicadas (sem aba-link).
    def rotation_targets
      visible_dashboards.map do |s, d, role|
        views = Dashboards::Rotation.views_of(d, role).map { |v| [ "#{d.name} · #{v["title"].presence || v["id"]}", "#{d.id}|#{v["id"]}" ] }
        [ "#{s.name} · #{d.name}", [ [ "#{d.name} · #{t("panel_devices.rotation.open_view")}", d.id ], *views ] ]
      end
    end

    # O rodízio do formulário: cada passo vem com `target` ("<painel>" ou "<painel>|<visão>") e `seconds`; o efeito e
    # a pausa como vieram (o model valida). Painel fora dos que a pessoa vê sai.
    def rotation_params
      raw = params.fetch(:rotation, {}).permit(:effect, :resume_s, steps: %i[target seconds])
      ids = visible_dashboards.map { |_, d, _| d.id }
      list = raw[:steps].is_a?(ActionController::Parameters) ? raw[:steps].values : Array(raw[:steps])
      steps = list.filter_map do |st|
        dash, view = st[:target].to_s.split("|", 2)
        { "dashboard_id" => dash, "view" => view.presence, "seconds" => st[:seconds] } if ids.include?(dash)
      end
      { "steps" => steps, "effect" => raw[:effect], "resume_s" => raw[:resume_s] }
    end

    # Os pontos que podem chamar um painel: liga, movimento, porta e evento dos locais dos painéis que a pessoa vê,
    # um grupo por local ([[local, [[rótulo, id]]]]).
    def jump_points
      @jump_points ||= visible_dashboards.map(&:first).uniq.filter_map do |site|
        points = site.points.where(capability: PanelDevice::JUMP_CAPABILITIES, disabled: false).includes(:device, :area).order(:name).to_a
        next if points.empty?

        [ site.name, points.map { |p| [ [ p.area&.name || p.device&.name, p.name ].compact.uniq.join(" · "), p.id ] }.sort_by(&:first) ]
      end
    end

    def jump_access
      { dashboards: visible_dashboards.map { |_, d, _| d.id }, sites: visible_dashboards.map { |s, _, _| s.id }.uniq }
    end

    # Linha nova: o primeiro ponto da lista e o primeiro painel do local dele.
    def new_jump_line
      point_id = jump_points.first&.last&.first&.last or return
      site_id = Point.where(id: point_id).pick(:site_id)
      dash = visible_dashboards.find { |s, _, _| s.id == site_id }&.dig(1) or return
      { "point_id" => point_id, "dashboard_id" => dash.id, "view" => nil, "seconds" => PanelDevice::JUMP_SECONDS_DEFAULT }
    end

    # As linhas do formulário: `point_id`, `target` ("<painel>" ou "<painel>|<visão>") e `seconds`, como vieram (o model
    # valida e confere o acesso pelo `jump_access`).
    def jumps_params
      raw = params.fetch(:jumps, {}).permit(lines: %i[point_id target seconds])
      list = raw[:lines].is_a?(ActionController::Parameters) ? raw[:lines].values : Array(raw[:lines])
      list.map do |l|
        dash, view = l[:target].to_s.split("|", 2)
        { "point_id" => l[:point_id], "dashboard_id" => dash, "view" => view.presence, "seconds" => l[:seconds] }
      end
    end

    def move(steps, index, delta)
      other = index + delta
      return if index.negative? || other.negative? || index >= steps.size || other >= steps.size

      steps[index], steps[other] = steps[other], steps[index]
    end

    def device_params
      p = params.require(:panel_device).permit(:name, :dashboard_id, :view, :camera_lite)
      p[:dashboard_id] = p[:dashboard_id].presence
      p[:dashboard_id] = nil if p[:dashboard_id] && dashboards.none? { |_, id| id == p[:dashboard_id] }
      p
    end

    def new_web_key
      id = SecureRandom.urlsafe_base64(18)
      cookies.permanent.signed[PanelDevice::COOKIE] = { value: id, httponly: true, same_site: :lax }
      "web:#{id}"
    end
  end
end
