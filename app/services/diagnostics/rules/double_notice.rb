module Diagnostics
  module Rules
    # Aviso e alerta no mesmo ponto, disparando na mesma mudança (issues#120, o portão com "Aviso" e
    # "ALERTA"): regra de aviso ativa e regra de alerta ativa sem espera (`for_s` nulo ou 0) em que o
    # `to_value` do aviso é nulo (qualquer mudança) ou satisfaz a condição do alerta. Alerta com espera
    # ("aberto há 5 min") é outro caso, legítimo, e não conta. Só informa e leva ao cadastro; nunca apaga.
    class DoubleNotice < Rule
      describe key: "double_notice", label: "Aviso em dobro", subject: :point, severity: "info", icon: "bell",
               description: "Aviso e alerta sem espera no mesmo ponto: cada mudança chega duas vezes."
      texts "pt-BR" => { reason: "Cada mudança deste ponto manda dois avisos ao mesmo tempo. Fique com um: o aviso para saber, o alerta para insistir até alguém ver.",
                         detail: "Aviso \"%{notice}\" e alerta \"%{alert}\"" },
            en: { label: "Double notice", description: "A notice and an alert with no wait on the same point: each change arrives twice.",
                  reason: "Each change of this point sends two notifications at once. Keep one: the notice to be informed, the alert to insist until someone sees it.",
                  detail: "Notice \"%{notice}\" and alert \"%{alert}\"" },
            es: { label: "Aviso doble", description: "Aviso y alerta sin espera en el mismo punto: cada cambio llega dos veces.",
                  reason: "Cada cambio de este punto manda dos avisos al mismo tiempo. Quédate con uno: el aviso para saber, la alerta para insistir hasta que alguien lo vea.",
                  detail: "Aviso \"%{notice}\" y alerta \"%{alert}\"" }

      def self.applies?(point, ctx) = pair(point, ctx).present?
      def self.fixes(_point, _ctx) = %w[open_rules]

      # [regra de aviso, regra de alerta] da primeira dupla, ou nil.
      def self.pair(point, ctx)
        alerts = ctx.alert_rules_of(point).select { |a| a.for_s.to_i.zero? }
        return if alerts.empty?

        ctx.notify_rules_of(point).each do |n|
          a = alerts.find { |r| n.to_value.nil? || r.match?(n.to_value) }
          return [ n, a ] if a
        end
        nil
      end

      def self.finding(point, ctx)
        notice, alert = pair(point, ctx)
        super(point, ctx, detail: text(:detail, notice: notice.title_for(point).truncate(60), alert: alert.name))
      end
    end
  end
end
