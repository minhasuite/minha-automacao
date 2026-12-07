module Ai
  module Ask
    class Tools
      # O Diário aberto na tela de quem pergunta (issues#153): o Logbook::Filter da web ou do app vira o padrão
      # do `diario` e da `conexao` e uma frase no prompt. Só o que é do local entra (área, aparelho, ponto e
      # pessoa de outro local são ignorados) e só as fontes do papel, sem as HIDDEN. A janela padrão é a da
      # tela cortada nos últimos DAYS dias dela.
      class Scope
        attr_reader :from, :to, :area, :device, :point, :user, :q, :keys

        def initialize(tools, filter)
          @tools = tools
          site = tools.site
          @to = [ filter.to, tools.now ].min
          @from = [ filter.from, @to - DAYS.days ].max
          @cut = filter.from < @from
          @area = site.areas.find_by(id: filter.area_id) if filter.area_id
          @device = site.devices.find_by(id: filter.device_id) if filter.device_id
          @point = site.points.includes(:device).find_by(id: filter.point_id) if filter.point_id
          @user = Logbook.people(site).find_by(id: filter.user_id) if filter.user_id
          @q = filter.q
          visible = tools.sources
          # nil = todas as fontes (a tela não escolheu tipos); lista (pode ficar vazia) = os tipos escolhidos.
          @keys = (filter.keys & visible.map(&:key) if filter.keys.size < Logbook.sources_for(tools.role).size)
          @labels = visible.select { |s| @keys&.include?(s.key) }.map(&:label)
        end

        def cut? = @cut
        # Há um ponto na tela (busca, ponto ou aparelho) para a `conexao` usar sem q.
        def point? = [ q, point, device ].any?

        # Parâmetros do Logbook::Filter com os filtros da tela por baixo dos da IA. Se a IA escolheu o
        # alvo (q ou área), o ponto, o aparelho e a busca da tela saem; a pessoa fica (menos na conexão,
        # que não tem pessoa).
        def params(base, connection: false)
          own = base[:q].present? || base[:area_id].present?
          extra = own ? {} : { q: q, area_id: area&.id, device_id: device&.id, point_id: point&.id }
          extra[:user_id] = user&.id unless connection
          base.merge(extra.compact)
        end

        # A frase do prompt: a janela e os filtros da tela, no fuso do local.
        def sentence
          parts = [ ("área #{area.name}" if area), ("aparelho #{device.name}" if device), ("ponto #{Logbook.point_title(point)}" if point),
                    ("pessoa #{user.name}" if user), ("tipos #{@labels.join(', ')}" if keys&.any?), ("busca \"#{q}\"" if q) ].compact
          text = "A pessoa está vendo o Diário de #{@tools.fmt(from)} a #{@tools.fmt(to)}"
          text += ", filtrado por #{parts.join(', ')}" if parts.any?
          text += ". Use essa janela e esses filtros como padrão; consulte fora deles só se a pergunta pedir."
          text += " A janela aberta na tela é maior que #{DAYS} dias: por padrão as ferramentas olham só os últimos #{DAYS} dias dela; diga isso na resposta." if cut?
          text
        end

        def catalog_line
          "- Sem from/to/period, diario e conexao usam a janela do Diário aberto na tela (#{@tools.fmt(from)} a #{@tools.fmt(to)}); " \
            "sem q/area/sources, os filtros dele (conexao sem q usa o ponto da tela). {\"filtros\": false} consulta sem os filtros da tela."
        end
      end
    end
  end
end
