module Api
  module V1
    # Central do integrador (issues#144): `GET /api/v1/integrador/promocao` diz a beta apta à estável mais nova
    # (`Integrator::Promotion`, todas as instalações da central). Lido pelo promover-estavel.yml do GitHub com
    # `Authorization: Bearer <INTEGRATOR_PROMOTION_TOKEN>` (token próprio, só no .env da central e no secret do repo).
    # 404 fora da central; token ausente, errado ou a variável vazia = 401.
    class IntegratorPromotionsController < ActionController::API
      rate_limit to: 30, within: 1.minute

      def show
        return render(json: { error: { code: "not_found" } }, status: :not_found) unless Integrator.hub?
        return render(json: { error: { code: "unauthorized" } }, status: :unauthorized) unless authorized?

        render json: Integrator::Promotion.as_api(Integrator::Promotion.evaluate_all)
      end

      private

      def authorized?
        want = ENV["INTEGRATOR_PROMOTION_TOKEN"].to_s
        got = request.authorization.to_s[/\ABearer\s+(\S+)\z/i, 1].to_s
        want.present? && got.present? && ActiveSupport::SecurityUtils.secure_compare(got, want)
      end
    end
  end
end
