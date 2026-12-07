module Notifier
  module Channels
    # "Push no celular": os aparelhos de cada pessoa, por todos os transportes
    # ligados (Push::TRANSPORTS: Web Push da PWA e FCM do app). O que cada
    # transporte suporta está em `capabilities` dele (Push::Message corta o resto).
    module Push
      KEY = "push".freeze
      extend PluginTexts
      texts "pt-BR" => { label: "Push no celular" }, en: { label: "Phone push" }, es: { label: "Push en el celular" }

      module_function

      # Horário de silêncio (Notifications): :person = o de cada pessoa; :house = o da casa.
      def quiet_scope = :person

      def default = KEY
      def owns?(channel) = channel == KEY
      def choices(_site) = [ [ KEY, text(:label) ] ]
      def label(_channel) = text(:label)
      def capabilities = ::Push::TRANSPORTS.flat_map { |t| ::Push.const_get(t).capabilities }.uniq

      def deliver(_channel, notifications)
        return unless FeatureFlag.on?("push")

        notifications.each do |n|
          SendPushJob.perform_later(n.id)
          Notifications::Repeat.start(n) # crítico insiste até ser visto (issues#120)
        end
      end

      def clear(notification, tag)
        SendPushJob.perform_later(notification.id, clear_tag: tag) if FeatureFlag.on?("push")
      end
    end
  end
end
