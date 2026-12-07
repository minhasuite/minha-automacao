module Api
  module V1
    # Cofre de segredos (issues#146; docs/segredos.md): o inventário da instalação sem valores (nome, origem, dono,
    # idade, situação e rotated_at) e a troca automática das variáveis do servidor (issues#160). Só o dono, como a
    # Fila (mesmo 403); a chave de integração não entra (sem key_actions). Nenhum valor na resposta.
    class SystemSecretsController < BaseController
      before_action :require_visible!

      # GET /api/v1/system/secrets
      def show
        now = Time.current
        tenant = current_user.tenant
        Secrets::ServerRotation.sync_pending!(tenant)
        render_data(Secrets.inventory(tenant, now: now).map { |e| e.as_api(now) },
                    meta: { generated_at: now, max_age_days: Secrets.max_age_days(tenant), expiring_days: Secrets::EXPIRING_DAYS,
                            auto_available: Secrets::ServerRotation.available?,
                            rotation: Secrets::ServerRotation.as_api(Secrets::ServerRotation.last(tenant)) })
      end

      # POST /api/v1/system/secrets/:name/rotate → 202 com o andamento (o resultado sai no GET depois do reinício).
      def rotate
        op = Secrets::ServerRotation.start!(current_user.tenant, params[:name], user: current_user)
        render_data(Secrets::ServerRotation.as_api(op), status: :accepted)
      rescue Secrets::ServerRotation::Error => e
        render_error(e.code, e.message, status: e.status)
      end

      private

      def require_visible!
        render_error(:forbidden, I18n.t("secrets.api_forbidden"), status: :forbidden) unless Secrets.visible_to?(current_user)
      end
    end
  end
end
