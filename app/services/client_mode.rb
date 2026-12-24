# Modo cliente (issues#126): quem mora ou comanda (`User#client_mode?`: viewer, guest, operator ou resident em todos
# os locais) usa a casca enxuta, só painéis, câmeras, cenas, assistente, avisos e conta. As telas técnicas (locais,
# aparelhos, integrações, automações, Saúde dos aparelhos, Sistema e o resto de Configurações) fecham: a web volta ao
# Início com aviso, a API e a `/api/v1/screen` dão 404 (`ClientModeGate`, `AppScreen.allowed!`).
#
# Lista de LIBERAÇÃO (o que não está aqui fecha), no espírito do `viewer_allowed?`: tela nova de cliente = uma linha.
# Dentro dos liberados o papel x risco de sempre continua valendo (editar painel e cadastrar cena pedem técnico).
module ClientMode
  # Web: controlador inteiro (nil) ou só as ações listadas.
  WEB = {
    # Sem pessoa logada, ou da própria sessão.
    "web/sessions" => nil, "web/passwords" => nil, "web/invites" => nil, "web/oauth" => nil, "web/onboarding" => nil,
    "web/locales" => nil, "web/pwa" => nil, "web/guest" => nil,
    # Entrar numa TV (minha-automacao-app#35): quem mora também põe a TV da sala na própria conta.
    "web/tv_logins" => nil,
    # Painéis, widgets e o ponto (comando pelo papel x risco).
    # Do `web/dashboards`, só o uso: a lista em `/locais/:id/paineis` é tela técnica (filha de Locais).
    "web/dashboard" => nil, "web/dashboards" => %w[show widget widget_points batch prefer kiosk_settings],
    "web/custom_panels" => nil, "web/points" => nil,
    "web/todo_lists" => nil, "web/agenda" => nil, "web/media" => nil, "web/ask" => nil,
    # Câmeras, cenas, assistente e falar.
    "web/cameras" => nil, "web/camera_hls" => nil, "web/scenes" => nil, "web/assist" => nil,
    # Etiquetas e-ink (issues#333): quem troca preço na loja costuma ser operador ou morador.
    "web/e_paper_tags" => nil,
    "web/talks" => nil, "web/talk_audios" => nil,
    # Avisos e alertas ("Ciente"); Energia e Pessoas/Mapa pelo papel (fora do menu, o painel leva por aba-link).
    "web/notifications" => nil, "web/notification_settings" => nil, "web/alerts" => nil,
    "web/energy" => nil, "web/maps" => nil, "web/presence" => nil, "web/since_last_visit" => nil, "web/search" => nil,
    # Conta, Segurança, Aparência e Notificações.
    "web/settings" => %w[show account update_account destroy_account],
    "web/security" => nil, "web/appearance" => nil, "web/push_subscriptions" => nil, "web/device_tokens" => nil,
    # Aprenda e Novidades do "?" (issues#166).
    "web/portal" => nil
  }.freeze

  # API: controladores do app que o cliente usa. Ler aparelhos e áreas é a tela Áreas do app (o cadastro pede técnico).
  API = %w[
    api/v1/auth api/v1/me api/v1/screens api/v1/companies api/v1/since_last_visit api/v1/notifications
    api/v1/device_tokens api/v1/mobile_devices api/v1/sites api/v1/areas api/v1/devices api/v1/points api/v1/commands
    api/v1/dashboards api/v1/cameras api/v1/talks api/v1/asks api/v1/assist api/v1/scenes api/v1/alerts
    api/v1/search api/v1/people api/v1/maps api/v1/portal api/v1/news api/v1/e_paper_tags api/v1/panel_devices
  ].to_set.freeze

  module_function

  def web_allowed?(controller, action)
    return false unless WEB.key?(controller)

    actions = WEB[controller]
    actions.nil? || actions.include?(action.to_s)
  end

  def api_allowed?(controller) = API.include?(controller)

  # Caminho da web que esta pessoa abre (menus, busca e a /screen do app).
  def path_allowed?(user, path, verb: "get")
    return true unless user&.client_mode?

    route = Rails.application.routes.recognize_path(path.to_s.split("?").first, method: verb.to_s.upcase)
    web_allowed?(route[:controller].to_s, route[:action])
  rescue ActionController::RoutingError
    false
  end
end
