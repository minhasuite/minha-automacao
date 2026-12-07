module Web
  # Configurações → Notificações: horário de silêncio, resumo diário, relatório mensal, tempo do
  # "silenciar" e o que está silenciado (de cada pessoa); silêncio dos canais
  # da casa, janela de juntar avisos e o relatório mensal por e-mail (administradores). docs/push.md.
  class NotificationSettingsController < ApplicationController
    def show
      load_prefs
    end

    def update
      Notifications::Settings.update(current_user, params.require(:prefs).permit(
        :quiet_enabled, :quiet_from, :quiet_to, :digest_enabled, :digest_at, :monthly_enabled, :monthly_at, :mute_hours,
        :house_quiet_enabled, :house_quiet_from, :house_quiet_to, :merge_s, :informative, :critical_repeat_s, :critical_repeat_max, :monthly_email_enabled, :monthly_email_at, :monthly_email_to,
        monthly_email_to: []
      ))
      redirect_to settings_notifications_path, notice: t("notifications.settings.saved")
    rescue Notifications::Settings::Invalid => e
      load_prefs
      # O que a pessoa digitou volta no campo, com o erro embaixo; nada foi salvo.
      @email = Notifications::MonthlyEmail.from_params(@house, params.require(:prefs).permit(:monthly_email_enabled, :monthly_email_at, :monthly_email_to, monthly_email_to: []).to_h)
      e.errors.each { |err| @email.errors.add(err.attribute, err.message) }
      flash.now[:alert] = t("notifications.monthly_email.errors.not_saved")
      render :show, status: :unprocessable_content
    end

    # POST /notificacoes/preferencias/enviar-relatorio — o relatório do mês anterior agora, aos destinatários salvos,
    # para testar. Não marca o mês do envio automático. Só administrador.
    def send_report
      raise ActiveRecord::RecordNotFound unless current_user.admin?

      tenant = current_user.tenant
      to = Array(Notifications.house_prefs(tenant).dig("monthly_email", "to"))
      return redirect_to(email_anchor, alert: t("notifications.monthly_email.no_smtp")) unless ApplicationMailer.deliverable?
      return redirect_to(email_anchor, alert: t("notifications.monthly_email.no_recipients")) if to.empty?

      month = Notifications::Monthly.month_for(tenant, nil)
      MonthlyReportMailer.report(tenant, month.strftime("%Y-%m"), to).deliver_later
      redirect_to email_anchor, notice: t("notifications.monthly_email.sent", count: to.size)
    end

    private

    def load_prefs
      @prefs = Notifications.user_prefs(current_user)
      @mutes = Notifications.mute_list(current_user)
      return unless current_user.admin?

      @house = Notifications.house_prefs(current_user.tenant)
      @email = Notifications::MonthlyEmail.from_house(@house)
      @email_month = Notifications::Monthly.month_name(Notifications::Monthly.month_for(current_user.tenant, nil))
    end

    def email_anchor = settings_notifications_path(anchor: "relatorio-email")
  end
end
