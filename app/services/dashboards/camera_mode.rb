module Dashboards
  # Modo das câmeras (minha-automacao-app#29): `live` (padrão, ao vivo como sempre) ou `still` (foto que se
  # atualiza; só a câmera tocada abre o ao vivo, uma por vez, sem WebRTC). O modo efetivo é `still` quando o
  # widget pede (`mode: "still"`) ou quando o aparelho do pedido (PanelDevice) tem o modo leve
  # (`camera_lite`). A troca vem depois do `Resolver.cached` (o cache é por papel, nunca por aparelho), no
  # payload já copiado, como o `Personal.apply!`. Sem aparelho em modo leve e sem widget `still`, o payload
  # sai idêntico.
  module CameraMode
    LIVE = "live".freeze
    STILL = "still".freeze
    MODES = [ LIVE, STILL ].freeze
    STILL_INTERVAL = 5 # s, quando o widget `still` não tem `snapshot_interval`

    module_function

    def lite?(device) = device&.camera_lite == true

    # Todos os widgets `camera` do payload (badges, seções e os de dentro de pilha/seção).
    def apply!(payload, device:)
      lite = lite?(device)
      Array(payload["views"]).each do |view|
        list = [ *Array(view["badges"]), *Array(view["sections"]).flat_map { |s| Array(s["widgets"]) } ]
        Resolver.flatten(list).each { |w| widget!(w, lite: lite) }
      end
      payload
    end

    # Um widget só (o quadro do tempo real na web).
    def widget!(w, device: nil, lite: lite?(device))
      return w unless w.is_a?(Hash) && w["type"] == "camera" && (lite || w["mode"] == STILL)

      w["mode"] = STILL
      w["snapshot_interval"] ||= STILL_INTERVAL
      w
    end

    # A tela de Câmeras (API `meta` e web): o modo do aparelho do pedido. nil = `live` (a resposta de hoje,
    # sem `meta`; cliente sem `meta` fica no ao vivo).
    def meta(device)
      { camera_mode: STILL, snapshot_interval: STILL_INTERVAL } if lite?(device)
    end
  end
end
