# Relatório mensal da casa por e-mail (issues#152; docs/push.md, "Relatório mensal"): resumo do mês em até 3 números
# no corpo e o PDF com todas as partes anexo, no idioma da instalação (`Monthly.house_locale`). Enfileirado pelo
# `Monthly.email_tick` (dias 1 a 3) ou pelo "Enviar agora" das preferências; o PDF só é gerado aqui, no job.
# Falha (montar ou SMTP) vai para o relatório de erro e não se repete sozinha: quem reenvia é o "Enviar agora".
class MonthlyReportMailer < ApplicationMailer
  rescue_from StandardError do |e|
    Rails.error.report(e, handled: true, context: { mailer: "MonthlyReportMailer" })
  end

  def report(tenant, ym, to)
    ActsAsTenant.with_tenant(tenant) do
      I18n.with_locale(Notifications::Monthly.house_locale(tenant)) do
        month = Date.strptime(ym.to_s, "%Y-%m")
        range = Notifications::Monthly.range(tenant, month)
        @installation = Notifications::Monthly.installation_name(tenant)
        @month_name = Notifications::Monthly.month_name(month)
        @summary = Notifications::Monthly.body(Notifications::Monthly.house_sites, range)
        @filename = Notifications::Monthly::Pdf.filename(month)
        attachments[@filename] = { mime_type: "application/pdf", content: Notifications::Monthly::Pdf.render(tenant, month) }
        mail(to: Array(to), subject: t("notifications.monthly_email.subject", month: @month_name, installation: @installation))
      end
    end
  end
end
