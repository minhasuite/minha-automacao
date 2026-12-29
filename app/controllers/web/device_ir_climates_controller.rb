module Web
  # Ar IR pela rede local (issues#414): grava ou tira o conjunto de códigos e o
  # transporte do ar `infrared_ac` (técnico ou dono). A escolha fica na página
  # do aparelho (`web/devices/_ir_climate`); regra toda no IrClimate.
  class DeviceIrClimatesController < ApplicationController
    def update
      load_device
      IrClimate.assign!(@device, set_id: params[:set_id], transport_id: params[:transport_id])
      redirect_to device_path(@device, anchor: "ar-ir"), notice: t("ir_climate.saved"), status: :see_other
    rescue IrClimate::Error => e
      redirect_to device_path(@device, anchor: "ar-ir", ir_q: params[:ir_q].presence), alert: e.message, status: :see_other
    end

    def destroy
      load_device
      IrClimate.clear!(@device)
      redirect_to device_path(@device, anchor: "ar-ir"), notice: t("ir_climate.removed"), status: :see_other
    end

    private

    def load_device
      @device = Device.find(params[:id])
      @site = @device.site
      authorize_site!(@site, :manage)
    end
  end
end
