module Api
  module V1
    # Ajuda do app (SsHelpMenu no menu): as páginas do portal de aulas e quantas novidades a pessoa não viu (issues#166).
    #   GET  /api/v1/portal?platform=app|web  → { learn_url, news_url (nulo sem novidade publicada), latest_news_on, unseen_news }
    #   POST /api/v1/portal/news_seen         → marca todas as publicadas como vistas (o app chama ao abrir Novidades)
    # Só com o token do app: a chave de integração não entra (fora do key_actions = 403).
    class PortalController < BaseController
      def show = render_data(summary)

      def news_seen
        Portal::News.mark_seen!(current_user)
        render_data(summary)
      end

      private

      def summary = Portal::News.summary_for(current_user, platform: Portal::News.platform(params[:platform]))
    end
  end
end
