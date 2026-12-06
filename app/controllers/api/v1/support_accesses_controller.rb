module Api
  module V1
    # Acesso técnico temporário (issues#133), com as regras da web (SupportAccesses): só o dono da instalação lista,
    # libera e encerra. Chave de integração não entra (sem `key_actions`). O /sites/:site_id/members não muda.
    #   GET    /support_accesses?status=active&user_id=
    #   POST   /support_accesses { user_id, site_ids: [], hours: 1|4|24|72 } ou { ..., expires_at: ISO 8601 }
    #   DELETE /support_accesses/:id
    class SupportAccessesController < BaseController
      before_action :require_owner!

      rescue_from SupportAccesses::Error do |e|
        render_error(:validation_failed, e.message, status: :unprocessable_content)
      end

      def index
        scope = SupportAccess.includes(:user, :granted_by, :revoked_by).recent
        scope = scope.active if params[:status] == "active"
        scope = scope.where(user_id: params[:user_id]) if params[:user_id].present?
        records, meta = paginate(scope)
        render_data(SupportAccessSerializer.new(records).to_h, meta: meta)
      end

      def create
        user = current_tenant_record.users.find(params.require(:user_id))
        access = SupportAccesses.grant!(by: current_user, user: user, site_ids: Array(params[:site_ids]), hours: params[:hours].presence,
                                        until_at: (expires_at if params[:hours].blank?))
        render_data(SupportAccessSerializer.new(access).to_h, status: :created)
      end

      def destroy
        access = SupportAccess.find(params[:id])
        render_data(SupportAccessSerializer.new(SupportAccesses.revoke!(access, by: current_user)).to_h)
      end

      private

      def expires_at
        Time.iso8601(params[:expires_at].to_s).in_time_zone if params[:expires_at].present?
      rescue ArgumentError
        raise SupportAccesses::Error, I18n.t("support_access.errors.duration")
      end
    end
  end
end
