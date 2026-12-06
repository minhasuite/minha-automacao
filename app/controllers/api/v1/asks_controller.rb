module Api
  module V1
    # POST /sites/:id/ask {question} — card "Perguntar à casa" do app (widget `ask`), o mesmo da web
    # (Ai::Ask: estado atual e histórico do local, só leitura). → {answer, provider, model}: `answer` é o
    # texto final, `provider`/`model` os da última volta. O papel da pessoa decide que fontes do Diário a
    # IA vê; chave de integração usa o papel mínimo (guest), nunca o de quem a emitiu.
    class AsksController < BaseController
      self.key_actions = { create: "read" }
      KEY_ROLE = "guest".freeze

      def create
        site = Site.find(params[:id])
        authorize_site!(site, :view)
        question = params[:question].to_s.strip.truncate(1_000)
        return render_error(:invalid_value, I18n.t("ask.blank"), status: :unprocessable_content) if question.blank?

        role = @service_key ? KEY_ROLE : site.role_for(current_user)
        response = Ai::Ask.response(site: site, question: question, role: role)
        answer = response.data.is_a?(Hash) ? response.data.to_json : response.data.to_s
        render_data({ answer: answer, provider: Ai.provider(response.provider)&.label, model: response.model })
      rescue Ai::Client::Error => e
        render_error(:ai_unavailable, e.message.truncate(200), status: :service_unavailable)
      end
    end
  end
end
