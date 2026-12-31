module Api
  module V1
    # O aparelho deste pedido (cabeçalho X-MA-Device do app, minhasuite/issues#409): o rodízio de painéis do quiosque
    # já filtrado pelo papel da pessoa em cada local (Dashboards::Rotation), para o app só obedecer. Aparelho
    # desconhecido ou sem passos = rodízio vazio (200). Só o token do app: chave de integração não lê (key_actions
    # vazio → 403 no check_service_key!). `jump_stream` (minhasuite/issues#411) = o nome assinado do stream só deste
    # aparelho, que o app assina pelo PointsCable para receber o `panel_jump`; nulo para aparelho desconhecido.
    class PanelDevicesController < BaseController
      def current
        device = PanelDevice.current(request)
        rotation = Dashboards::Rotation.for(device, current_user)
        render_data({ "id" => device&.id, "name" => device&.name, "jump_stream" => (device.jump_stream if device&.jumps?) }.merge(rotation.as_json))
      end
    end
  end
end
