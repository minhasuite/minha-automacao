module Notifications
  module Digest
    # "Aparelhos instáveis: DVR caiu 3 vezes, Roteador reiniciou 1 vez": quem caiu e voltou ou reiniciou no
    # período, pela mesma contagem da Saúde dos aparelhos (Diagnostics::Drops, com os cortes de queda curta e
    # de queda em massa), com uma ocorrência ou mais (não o limiar da regra). Quem reiniciou não repete a queda.
    class Unstable < Section
      MAX_NAMES = 4
      describe key: "unstable", icon: "status-offline"

      def self.lines(_user, sites, range)
        items = sites.flat_map { |site| items(site, range) }.sort_by { |name, n, _| [ -n, name ] }
        return [] if items.empty?

        names = items.first(MAX_NAMES).map { |name, n, kind| I18n.t("notifications.digest.unstable_#{kind}", name: name, count: n) }
        rest = items.size - MAX_NAMES
        text = names.join(", ")
        text += " #{I18n.t('notifications.digest.unstable_more', count: rest)}" if rest.positive?
        [ I18n.t("notifications.digest.unstable", names: text) ]
      end

      # [[nome, vezes, :rebooted|:dropped], ...] de um local.
      def self.items(site, range)
        ctx = Diagnostics::Context.new(site, now: range.end)
        reboots = Diagnostics::Drops.reboots(ctx, range)
        drops = Diagnostics::Drops.drops(ctx, range)
        ctx.active_devices.filter_map do |d|
          if (n = reboots[d.id].to_a.size).positive? then [ d.name, n, :rebooted ]
          elsif (n = drops[d.id].to_a.size).positive? then [ d.name, n, :dropped ]
          end
        end
      end
    end
  end
end
