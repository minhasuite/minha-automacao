module Api
  module V1
    # Ar IR pela rede local (issues#414): o conjunto de códigos e o transporte do
    # ar `infrared_ac`. GET = estado, hubs do local e a busca na biblioteca
    # (?q= marca/modelo; ver: qualquer papel do local); PUT grava e DELETE tira
    # (técnico ou dono). Aparelho que não é ar IR = 404.
    class DeviceIrClimatesController < BaseController
      self.key_actions = { show: "read" }

      rescue_from IrClimate::Error do |e|
        render_error(:invalid_ir_climate, e.message, status: :unprocessable_content)
      end

      def show
        load_device(:view)
        q = params[:q].to_s.squish.first(80)
        render_data(body.merge("query" => q, "sets" => IrCodes.search(q).map { |e| set_json(e) }))
      end

      def update
        load_device(:manage)
        IrClimate.assign!(@device, set_id: params.require(:set_id), transport_id: params.require(:transport_point_id))
        render_data(body)
      end

      def destroy
        load_device(:manage)
        IrClimate.clear!(@device)
        render_data(body)
      end

      private

      def load_device(action)
        @device = Device.find(params[:id])
        authorize_site!(@device.site, action)
        raise ActiveRecord::RecordNotFound unless IrClimate.eligible?(@device)
      end

      def body
        IrClimate.summary(@device).merge("transports" => IrClimate.transports(@device.site).map do |p|
          { "id" => p.id, "label" => IrClimate.transport_label(p), "available" => p.quality != "unavailable" }
        end)
      end

      def set_json(e) = { "id" => e["id"], "manufacturer" => e["manufacturer"], "models" => e["models"], "label" => IrCodes.label(e) }
    end
  end
end
