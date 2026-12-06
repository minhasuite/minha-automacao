# Modo cliente (issues#126, `ClientMode`): tela fora da lista de liberação fecha para quem está nele.
# Web: volta ao Início com aviso. API: 404 (não revela a tela). Vale também para o pedido interno da /screen.
module ClientModeGate
  extend ActiveSupport::Concern

  private

  def client_mode_gate!
    return unless current_user&.client_mode?

    if is_a?(Api::V1::BaseController)
      return if ClientMode.api_allowed?(controller_path)

      render_error(:not_found, "Recurso não encontrado.", status: :not_found)
    else
      return if ClientMode.web_allowed?(controller_path, action_name)

      redirect_to root_path, alert: t("flash.client_mode_only")
    end
  end
end
