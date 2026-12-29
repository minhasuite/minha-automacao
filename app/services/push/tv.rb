module Push
  # Transporte da TV (minha-automacao-app#30): Fire TV e Android TV com o app
  # aberto ou em segundo plano. O Fire TV não tem FCM e o Android TV não mostra
  # notificação por cima do que está passando, então o aviso vai pelo /cable ao
  # TvChannel do aparelho (`DeviceToken` com `platform: "tv"`, stream só dele) e o
  # app desenha o cartão por cima. Só transmite para aparelho com "Mostrar na TV"
  # ligado: pessoa sem TV não escreve nada no Solid Cable.
  #
  # Botões (minha-automacao-app#40) em `actions` e `alert_id`, fora do `Message#to_h`; o crítico leva o
  # `action_token` para o "Ciente" (`ma-read` em `POST /push/resposta`). Some da
  # TV sozinho em `display_s` (normal e importante) ou fica até o OK (crítico,
  # `display_s` nulo). Lido em outro aparelho: `read` manda o `clear`.
  #
  # Câmera ao vivo no cartão (minha-automacao-app#39): com `tv_camera` no aviso
  # (ação "Avisar"), o payload leva `camera: {point_id, name, open_s}` só se o
  # ponto existe, é `stream` e a pessoa tem papel no local dele (a regra da tela
  # de câmeras). O reenvio do crítico (Notifications::Repeat) não leva: a câmera
  # não reabre nem reinicia a cada repetição.
  module Tv
    DISPLAY_S = 8

    module_function

    def configured? = true
    def capabilities = %i[text image tag priority]

    def deliver(user, message) = deliver_some(user, message, nil)

    # `ids` = só esses aparelhos (nova tentativa). O broadcast não tem falha
    # passageira: nada a repetir.
    def deliver_some(user, message, ids)
      devices = user.device_tokens.showing_on_tv
      devices = devices.where(id: ids) if ids
      return [] unless devices.exists?

      payload = payload(message)
      devices.find_each { |device| broadcast(device, payload) }
      []
    end

    # O SendPushJob roda sem tenant (require_tenant): os botões e o alerta consultam Point e Alert, então o payload
    # é montado no tenant de quem recebe.
    def payload(message) = ActsAsTenant.with_tenant(message.user.tenant) { build_payload(message) }

    def build_payload(message)
      h = message.to_h(capabilities)
      priority = message.priority
      n = message.notification
      { "type" => "notification", "notification_id" => n.id, "title" => h["title"], "body" => h["body"],
        "image" => h["image"], "tag" => message.tag, "priority" => priority,
        "display_s" => (DISPLAY_S unless message.critical?),
        "action_token" => n.action_token(message.user),
        # minha-automacao-app#40: os botões próprios que a pessoa pode tocar (sem os ma-ia-*), com o confirm do risco
        # do ponto, e o alerta aberto sem ciente (o "Ciente" pelo POST /alerts/:id/ack). Aviso com botões fica na TV
        # até o OK ou o Voltar.
        "actions" => n.api_actions(message.user, evaluation: false).map { |a| a.transform_keys(&:to_s) },
        "alert_id" => open_alert_id(n) }.merge(camera(message))
    end

    # O alerta do aviso, se ainda aberto e sem ciente.
    def open_alert_id(notification)
      id = notification.data.to_h["alert_id"] or return
      alert = Alert.find_by(id: id)
      alert.id if alert && !alert.resolved? && !alert.acked?
    end

    def camera(message)
      id = message.data["tv_camera"]
      return {} if id.blank? || message.repeat?

      user = message.user
      ActsAsTenant.with_tenant(user.tenant) do
        point = Point.find_by(id: id)
        return {} unless point&.capability == "stream" && point.site.role_for(user)

        { "camera" => { "point_id" => point.id, "name" => point.name, "open_s" => message.data["tv_camera_s"].presence || Automations::ActionTypes::NotifyAction::TV_CAMERA_S } }
      end
    end

    # Apaga o aviso com a tag (ação "Avisar" com "só apagar").
    def clear(user, tag) = send_clear(user.device_tokens.showing_on_tv, "tag" => tag)

    # O aviso foi lido (em qualquer aparelho, na web ou no app): o cartão some da TV
    # de quem recebeu. Não mexe no Web Push nem no FCM.
    def read(notification)
      return if notification.nil?

      users = Push.recipients(notification).to_a
      devices = DeviceToken.showing_on_tv.where(user_id: users.map(&:id)).to_a
      devices.group_by(&:user_id).each do |user_id, list|
        user = users.find { |u| u.id == user_id }
        send_clear(list, "tag" => Message.new(notification, user).tag, "notification_id" => notification.id)
      end
    rescue StandardError => e
      Rails.error.report(e, handled: true) # o "marcar lido" não pode falhar pela TV
    end

    # Vários lidos de uma vez ("marcar todas"): ids gravados com update_all.
    def read_ids(ids)
      return if ids.blank? || !DeviceToken.showing_on_tv.exists?

      ActsAsTenant.without_tenant { Notification.where(id: ids).find_each { |n| read(n) } }
    end

    def send_clear(devices, data)
      payload = { "type" => "clear" }.merge(data)
      devices.each { |device| broadcast(device, payload) }
    end

    def broadcast(device, payload) = ActionCable.server.broadcast(device.tv_stream, payload)
  end
end
