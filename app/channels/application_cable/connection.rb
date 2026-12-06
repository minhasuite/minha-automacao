module ApplicationCable
  # WebSocket da web: mesma sessão em cookie do ApplicationController (id +
  # pedaço do digest da senha + sessão web no servidor, WebSession). O app (F7) entra com o access token da API em
  # `?access_token=` (o mesmo Bearer; vence em 30 min, o app reconecta com o
  # novo). Sem login, ou com a pessoa desativada, a conexão é recusada. Chave
  # de integração (X-Api-Key) e token da Alexa/Google/MCP não abrem o /cable.
  class Connection < ActionCable::Connection::Base
    identified_by :current_user

    def connect
      self.current_user = app_user || web_user || reject_unauthorized_connection
    end

    private

    # Sessão web revogada (Sair, desativar, trocar a senha) não abre o /cable. Cookie de antes do WebSession
    # (sem o token) segue na janela de transição; a próxima página já grava o token.
    def web_user
      user = User.find_by(id: request.session[:user_id])
      return unless user && !user.disabled? && request.session[:pwd] == user.password_digest.to_s.last(10)

      token = request.session[:sid]
      user if token.present? ? WebSession.find_active(user, token) : WebSession.legacy_open?
    end

    def app_user
      token = request.params[:access_token].presence or return
      user = ApiToken.find_by_access(token)&.user
      user unless user.nil? || user.disabled?
    end
  end
end
