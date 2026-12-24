module Web
  # Confirmar a entrada da TV (minha-automacao-app#35): a TV mostra o código e o QR de /tv?codigo=ABCD-1234. Sem login,
  # o require_login! leva a /entrar e volta para cá (return_to). O GET só mostra (nome da TV, código e os botões); quem
  # aprova ou recusa é o POST com CSRF, depois de a pessoa ver o nome da TV (contra o QR mandado por outro).
  # Código desconhecido, vencido ou já decidido: o mesmo erro, sem dizer se existiu. Limite no Rack::Attack.
  class TvLoginsController < ApplicationController
    # O campo do código (o erro sai embaixo dele, como no formulário de modelo).
    class CodeForm
      include ActiveModel::Model
      attr_accessor :codigo

      def self.model_name = ActiveModel::Name.new(self, nil, "tv")
    end

    def show
      @result = flash[:tv_result].presence_in(%w[approved denied])
      @form = CodeForm.new(codigo: code_param)
      return if @result || @form.codigo.blank?

      @login = TvLogin.find_pending(@form.codigo)
      invalid! unless @login
    end

    def create
      @form = CodeForm.new(codigo: code_param)
      decision = params[:decision].to_s
      login = TvLogin.decide!(@form.codigo, current_user, approve: decision == "approve") if %w[approve deny].include?(decision)
      return invalid!(:unprocessable_content) unless login

      redirect_to tv_login_path, flash: { tv_result: login.status }
    end

    private

    def code_param = (params[:codigo].presence || params.dig(:tv, :codigo)).to_s.squish.first(20)

    def invalid!(status = :ok)
      @login = nil
      @form.errors.add(:codigo, t("tv_logins.invalid"))
      render :show, status: status
    end
  end
end
