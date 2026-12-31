module Api
  module V1
    # Aparelho que recebe push: token FCM (`android`/`ios`) ou a TV (`tv`, id de
    # instalação gerado pelo app; o aviso vai pelo /cable, minha-automacao-app#30).
    # Mesmo token em outra conta (troca de login no aparelho) é reatribuído.
    class DeviceTokensController < BaseController
      # POST /device_tokens { token, platform? }
      def create
        token = params.require(:token).to_s
        record = DeviceToken.find_or_initialize_by(token: token)
        record.update!(user: current_user, platform: params[:platform].presence || "android", last_seen_at: Time.current)
        render_data({ token: record.token, platform: record.platform, show_on_tv: (record.show_on_tv if record.tv?) }, status: :created)
      rescue ActiveRecord::RecordInvalid => e
        render_error(:validation_failed, e.record.errors.full_messages.to_sentence, status: :unprocessable_content)
      end

      # DELETE /device_tokens/:token
      def destroy
        current_user.device_tokens.where(token: params[:token]).delete_all
        head :no_content
      end
    end
  end
end
