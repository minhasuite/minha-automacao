module Api
  module V1
    # Dispositivos do local (?area_id= filtra). Ver: qualquer papel; cadastro: técnico ou dono.
    class DevicesController < BaseController
      self.key_actions = { index: "read", show: "read" }

      def index
        site = Site.find(params[:site_id])
        authorize_site!(site, :view)
        scope = site.devices.order(:name)
        scope = scope.where(area_id: params[:area_id]) if params[:area_id].present?
        records, meta = paginate(scope)
        render_data(DeviceSerializer.new(records, params: { reveal: reveal_sensitive? }).to_h, meta: meta)
      end

      def show
        device = Device.find(params[:id])
        authorize_site!(device.site, :view)
        render_data(DeviceSerializer.new(device, params: { reveal: reveal_sensitive?, manage: can_manage?(device), detail: true }).to_h)
      end

      # "Usar a rede local" (issues#416, técnico+): a busca (anúncio e sonda) roda no GoLocalJob;
      # o estado sai em `local_search` no GET do aparelho. 202; 409 com outra busca na instalação.
      def go_local
        device = Device.find(params[:id])
        authorize_site!(device.site, :manage)
        return render_error(:unprocessable_content, I18n.t("devices.go_local.not_tuya"), status: :unprocessable_content) unless Tuya::GoLocal.tuya?(device)
        return render_error(:unprocessable_content, I18n.t("devices.go_local.not_eligible"), status: :unprocessable_content) unless Tuya::GoLocal.eligible?(device)
        return render_error(:conflict, I18n.t("devices.go_local.busy"), status: :conflict) unless Tuya::GoLocal.start_search!(device, user: current_user)

        render_data(DeviceSerializer.new(device, params: { reveal: reveal_sensitive?, manage: true, detail: true }).to_h, status: :accepted)
      end

      def create
        site = Site.find(params[:site_id])
        authorize_site!(site, :manage)
        device = site.devices.create!(params.permit(*DeviceSerializer::EDITABLE))
        render_data(DeviceSerializer.new(device, params: { reveal: reveal_sensitive? }).to_h, status: :created)
      end

      def update
        device = Device.find(params[:id])
        authorize_site!(device.site, :manage)
        device.update!(params.permit(*DeviceSerializer::EDITABLE))
        render_data(DeviceSerializer.new(device, params: { reveal: reveal_sensitive? }).to_h)
      end

      def destroy
        device = Device.find(params[:id])
        authorize_site!(device.site, :manage)
        device.destroy!
        head :no_content
      end

      private

      def can_manage?(device) = SiteMembership.allowed?(device.site.role_for(current_user), :manage)
    end
  end
end
