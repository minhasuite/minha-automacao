module Onboarding
  module Steps
    # Central do integrador (issues#142, opcional): o código de registro que o integrador passou liga a instalação
    # à central dele (`Integrator.register!`), sem ninguém editar o .env. Já ligada (pelo .env ou pelo install.sh
    # com MA_CODIGO): só mostra e segue. Erro (código, rede): fica no passo com a mensagem e o que foi digitado.
    class IntegratorStep < Step
      describe key: "integrator", icon: "link", art: "radar"

      # Só na instalação nova (logo depois de criar o dono aqui) e só para quem manda no servidor: a ligação é do
      # servidor inteiro (storage/integrator.json), então quem cria conta numa VPS com várias empresas não vê.
      def self.skip?(ctx) = ctx.user.present? && (!Onboarding.done?(ctx, "account") || !Integrator.manageable_by?(ctx.user))
      def self.needs_site? = false
      def self.locals(_ctx) = { source: Integrator.source, name: Integrator.name, url: Integrator.url }

      def self.save(ctx, params)
        return nil if Integrator.reporting? || !Integrator.manageable_by?(ctx.user)

        code = params[:code].to_s.strip
        ctx.data[:code] = code
        ctx.data[:url] = params[:url].to_s.strip
        return I18n.t("onboarding.integrator.blank") if code.blank?

        name = Integrator.register!(ctx.data[:url], code, user: ctx.user)
        ctx.data.clear
        ctx.notice = I18n.t("onboarding.integrator.linked", name: name)
        nil
      rescue Integrator::Error => e
        e.message
      end
    end
  end
end
