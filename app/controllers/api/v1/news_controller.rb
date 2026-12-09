module Api
  module V1
    # Novidades no app (issues#166): o modal ao abrir o shell, com o que saiu no site desde a última vez
    # (Portal::News, fonte única = o manifesto do site). Filtro pela plataforma pedida e pelo papel da conta.
    #   GET  /api/v1/news?platform=app|web   → { items: [até 3], more, total, all_url }
    #   POST /api/v1/news/seen {platform, ids?} → marca como vistas (sem ids: todas as não vistas daquela plataforma)
    #                                             e devolve o mesmo formato
    # O site fora do ar nunca vira erro: lista vazia. Só com o token do app (chave de integração = 403).
    class NewsController < BaseController
      def index = render_data(payload)

      def seen
        Portal::News.mark_dialog_seen!(current_user, platform:, ids: params[:ids])
        render_data(payload)
      end

      private

      def platform = Portal::News.platform(params[:platform])

      def payload
        d = Portal::News.dialog_for(current_user, platform:)
        d.merge(items: d[:items].map(&:as_json))
      end
    end
  end
end
