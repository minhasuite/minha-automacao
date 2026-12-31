module Notifications
  # O aviso crítico insiste (issues#120, docs/push.md "Menos ruído"): sem leitura nem resposta, o push da
  # MESMA notificação sai de novo a cada `critical_repeat_s` (preferências da central), até
  # `critical_repeat_max` vezes (0 = desliga). Não cria registro, não volta a não lido e não passa pela
  # fala nem pelos mensageiros: só o push (mesma tag, `renotify`).
  #
  # Fica de fora: o alerta (kind `alerta` ou `data["alert_id"]`, que já repete pela escalada do Alert),
  # aviso com progresso e o "só apagar". Para ao ler (inclusive pelo toque no push, `ma-read`), responder,
  # arquivar, apagar o aviso ou no limite. O número da repetição fica em `data["repeat"]` (a próxima
  # esperada): job com outro número (atrasado, repetido) não age, como o AlertStepJob.
  module Repeat
    KEY = "repeat".freeze

    module_function

    def eligible?(notification)
      data = notification.data.to_h
      notification.critical? && notification.kind != "alerta" && data["alert_id"].blank? && data["progress"].blank?
    end

    # Depois do primeiro push: agenda a repetição 1 (se a casa não desligou).
    def start(notification)
      return unless eligible?(notification)

      schedule(notification, 1, from: nil)
    end

    # Grava `step` como a próxima esperada (só se a atual for `from`) e agenda o job.
    def schedule(notification, step, from:)
      tenant = ActsAsTenant.without_tenant { Tenant.find_by(id: notification.tenant_id) }
      return if step > Notifications.repeat_max(tenant)

      current = from.nil? ? "notifications.data->'#{KEY}' IS NULL" : [ "notifications.data->>'#{KEY}' = ?", from.to_s ]
      taken = ActsAsTenant.without_tenant do
        Notification.where(id: notification.id).where(current)
                    .update_all([ "data = jsonb_set(data, '{#{KEY}}', to_jsonb(?::int))", step ]) # rubocop:disable Rails/SkipsModelValidations
      end
      return unless taken == 1

      CriticalRepeatJob.set(wait: Notifications.repeat_interval(tenant).seconds).perform_later(notification.id, step)
    end

    # Repetição `step`: reenvia o push e agenda a próxima.
    def run(notification_id, step)
      n = ActsAsTenant.without_tenant { Notification.find_by(id: notification_id) } or return
      return unless n.data.to_h[KEY].to_i == step && pending?(n)

      SendPushJob.perform_later(n.id, repeat: step) if FeatureFlag.on?("push") # a TV não reabre a câmera no reenvio
      schedule(n, step + 1, from: step)
    end

    # Ainda ninguém viu nem respondeu, e não foi arquivado nem apagado da tela ("só apagar" marca lido).
    def pending?(n) = n.read_at.nil? && n.responded_at.nil? && n.archived_at.nil?
  end
end
