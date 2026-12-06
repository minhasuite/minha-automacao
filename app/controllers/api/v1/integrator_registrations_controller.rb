module Api
  module V1
    # Central do integrador (issues#142): `POST /api/v1/integrador/registro` com `{ "code": "ABCD-2345" }`, sem login.
    # Troca o código de registro (uso único, 7 dias) por um token novo da instalação (a central só guarda o digest,
    # então gera outro na troca) e responde `{ token, name }`. Código errado, usado ou vencido = 422 com a mesma
    # mensagem (não diz qual). 404 fora da central (sem INTEGRATOR_HUB=1). Limite por IP contra tentativa e erro.
    class IntegratorRegistrationsController < ActionController::API
      rate_limit to: 10, within: 1.minute, with: -> { render json: { error: { code: "too_many_requests" } }, status: :too_many_requests }

      def create
        return render(json: { error: { code: "not_found" } }, status: :not_found) unless Integrator.hub?

        installation, token = Installation.redeem!(params[:code])
        return render(json: { error: { code: "invalid_code", message: I18n.t("integrator.link.invalid_code") } }, status: :unprocessable_content) unless installation

        render json: { token: token, name: installation.name }
      end
    end
  end
end
