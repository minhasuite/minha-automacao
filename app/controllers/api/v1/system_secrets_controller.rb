module Api
  module V1
    # Cofre de segredos (issues#146; docs/segredos.md): o inventário da instalação sem valores (nome, origem, dono,
    # idade, situação e rotated_at). Só o dono, como a Fila (mesmo 403); a chave de integração não entra (sem key_actions).
    class SystemSecretsController < BaseController
      # GET /api/v1/system/secrets
      def show
        unless Secrets.visible_to?(current_user)
          return render_error(:forbidden, I18n.t("secrets.api_forbidden"), status: :forbidden)
        end

        now = Time.current
        render_data(Secrets.inventory(current_user.tenant, now: now).map { |e| e.as_api(now) },
                    meta: { generated_at: now, max_age_days: Secrets.max_age_days(current_user.tenant), expiring_days: Secrets::EXPIRING_DAYS })
      end
    end
  end
end
