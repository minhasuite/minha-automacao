module Web
  # Dispositivos do local: lista no estilo do HA (filtros, busca, ações em
  # massa) e a página do dispositivo com pontos, diagnóstico e onde é usado.
  class DevicesController < ApplicationController
    include TableSort

    BULK = LocalizedLabel.for("labels.device_bulk", %w[area poll_on poll_off remove])

    def index
      @site = Site.find(params[:site_id])
      authorize_site!(@site, :view)
      scope = @site.devices.includes(:area, :integration, :points).in_situation(params[:situacao].presence).listed
      scope = scope.where(integration_id: params[:integracao]) if params[:integracao].present?
      scope = scope.where(area_id: params[:area].presence == "none" ? nil : params[:area]) if params[:area].present?
      if (q = params[:q].to_s.squish).present?
        like = "%#{Device.sanitize_sql_like(q)}%"
        scope = scope.left_joins(:area).where("devices.name ILIKE :q OR devices.model ILIKE :q OR devices.manufacturer ILIKE :q OR areas.name ILIKE :q", q: like)
      end
      @points = Point.where(device_id: scope.select(:id)).group(:device_id).count
      # Ordem sem acento e sem caixa ("Câmera" junto de "Casa", não depois de "COZ").
      order = table_sort({ "name" => 'devices.name COLLATE "und-x-icu"',
                           "area" => '(SELECT name FROM areas WHERE areas.id = devices.area_id) COLLATE "und-x-icu"',
                           "integration" => '(SELECT name FROM integrations WHERE integrations.id = devices.integration_id) COLLATE "und-x-icu"' },
                         default: "name")
      @pagy, @devices = pagy(scope.order(order), limit: 50)
      @integrations = @site.integrations.order(:name)
      @areas = @site.areas.order(:name)
    end

    # Ações em massa: mover de área, ligar/desligar a leitura e remover.
    def bulk
      @site = Site.find(params[:site_id])
      authorize_site!(@site, :manage)
      devices = @site.devices.where(id: Array(params[:ids]))
      back = site_devices_path(@site, **params.permit(:integracao, :area, :situacao, :q).to_h.symbolize_keys)
      return redirect_to(back, alert: t("notices.choose_device")) if devices.none?

      count = devices.count
      case params[:acao]
      when "area" then devices.update_all(area_id: @site.areas.find_by(id: params[:area_id])&.id, updated_at: Time.current)
      when "poll_on" then devices.update_all(poll_s: 1800)
      when "poll_off" then devices.update_all(poll_s: 0)
      when "remove" then devices.find_each(&:destroy!)
      else return redirect_to(back, alert: t("notices.choose_action"))
      end
      redirect_to back, notice: t("notices.bulk_done", action: BULK[params[:acao]], count: count)
    end

    def show
      load_for(:view)
      @points = @device.points.ordered
      @usages = @device.usages
      @replaced = Devices::Replace.last_event(@device) # "Substituído por…" com o desfazer
      @local_search = Tuya::GoLocal.search(@device) if Tuya::GoLocal.tuya?(@device)
      @problems = Event.where(point_id: @points.map(&:id), kind: "quality").where("payload->>'to' <> 'good'").order(at: :desc).limit(5)
      load_ir_climate
    end

    # "Reconectar": uma leitura pela fila; Tuya tenta as outras versões do protocolo.
    def reconnect
      load_for(:command, risk: "sensitive")
      return redirect_to(@device, alert: t("notices.no_reading")) unless Polling.supported?(@device)

      PollDeviceJob.perform_later(@device.id, reconnect: true)
      redirect_to @device, notice: t("notices.reconnecting")
    end

    # "Usar a rede local" (issues#416, técnico+): a mesma promoção da varredura, pela fila (GoLocalJob).
    def go_local
      load_for(:manage)
      return redirect_to(@device, alert: t("devices.go_local.not_eligible")) unless Tuya::GoLocal.eligible?(@device)
      return redirect_to(@device, alert: t("devices.go_local.busy")) unless Tuya::GoLocal.start_search!(@device, user: current_user)

      redirect_to @device, notice: t("devices.go_local.started")
    end

    def new
      @site = Site.find(params[:site_id])
      authorize_site!(@site, :manage)
      @device = @site.devices.new(area_id: params[:area_id].presence)
    end

    def create
      @site = Site.find(params[:site_id])
      authorize_site!(@site, :manage)
      @device = @site.devices.new(device_params)
      return render(:new, status: :unprocessable_content) unless @device.save

      redirect_to @device, notice: t("notices.device_created")
    end

    def edit = load_for(:manage)

    def update
      load_for(:manage)
      return render(:edit, status: :unprocessable_content) unless @device.update(device_params)

      redirect_to @device, notice: t("notices.device_updated")
    end

    def destroy
      load_for(:manage)
      @device.destroy!
      redirect_to(@device.area || @site, notice: t("notices.device_deleted"))
    end

    # "Ler agora" do log do DVR (issues#148): põe a leitura na fila, com o limite de 5 min e a pausa depois do 401.
    def read_log
      load_for(:manage)
      result = DvrLogs.request!(@device)
      return redirect_to(@device, notice: t("dvr_log.queued")) if result == :queued
      return redirect_to(@device, alert: t("dvr_log.off")) if result == :disabled

      at = l(DvrLogs.next_at(@device).in_time_zone(DvrLogs.zone(@device)), format: "%H:%M")
      redirect_to @device, alert: t(result == :paused ? "dvr_log.paused" : "dvr_log.limited", time: at)
    end

    # "Atualizar agora": uma leitura fora da vez, pela fila (só leitura).
    # Operador para cima (quem pode mandar comando sensível).
    def refresh
      load_for(:command, risk: "sensitive")
      return redirect_to(@device, alert: t("notices.no_reading")) unless Polling.supported?(@device)

      PollDeviceJob.perform_later(@device.id)
      redirect_to @device, notice: t("notices.read_requested")
    end

    private

    # Ar IR pela rede local (issues#414): o conjunto e o transporte escolhidos, a busca na biblioteca e os hubs do local.
    def load_ir_climate
      @ir_climate = IrClimate.summary(@device) or return
      @ir_query = params[:ir_q].to_s.squish.first(80)
      @ir_results = IrCodes.search(@ir_query)
      @ir_transports = IrClimate.transports(@site)
    end

    def load_for(action, **)
      @device = Device.find(params[:id])
      @site = @device.site
      authorize_site!(@site, action, **)
    end

    # Conta do log do DVR (issues#148): só no aparelho que lê o log; senha em branco mantém a guardada.
    def log_params = @device && DvrLogs.supported?(@device) ? %i[log_username log_password] : []

    def device_params = params.require(:device).permit(:name, :area_id, :driver, :manufacturer, :model, :serial, :disabled, :listen, :poll_min, :host, :protocol_version, :label_list, *log_params)
  end
end
