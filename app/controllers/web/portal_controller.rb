module Web
  # Ajuda da moldura (Ss::HelpMenuComponent, issues#166): "Aprenda" e "Novidades" levam ao portal de aulas do site (em
  # outra aba). Novidades passa por aqui para gravar o visto da pessoa antes de seguir. Para todo papel.
  class PortalController < ApplicationController
    def learn = redirect_to(Portal::News.learn_url, allow_other_host: true)

    def news
      Portal::News.mark_seen!(current_user)
      redirect_to Portal::News.news_url, allow_other_host: true
    end
  end
end
