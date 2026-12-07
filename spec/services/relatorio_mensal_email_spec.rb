require "rails_helper"

# Relatório mensal por e-mail (issues#152, docs/push.md "Relatório mensal"): o tick dos dias 1 a 3 depois da hora (um
# e-mail por instalação e por mês, marca em house_prefs antes de enfileirar, sombra e sem SMTP fora), o PDF de todos os
# locais (Prawn, acentos, nomes dos locais) e o e-mail no idioma do dono mais antigo, com falha de SMTP só no relatório.
RSpec.describe "Relatório mensal por e-mail" do
  let(:zone) { ActiveSupport::TimeZone["America/Sao_Paulo"] }
  let(:tenant) { create(:tenant, name: "Casa da Ana") }
  let!(:owner) { create(:user, tenant: tenant, role: "owner", name: "Dona") }
  let(:site) { within(tenant) { create(:site, name: "Casa", timezone: "America/Sao_Paulo") } }
  let(:shop) { within(tenant) { create(:site, name: "Loja São João", timezone: "America/Sao_Paulo") } }
  let(:monthly) { Notifications::Monthly }
  let(:mid) { zone.parse("2026-11-15 12:00") }

  def failed!(s, name)
    within(tenant) do
      point = create(:point, device: create(:device, site: s, name: name), site: s, name: name)
      Command.create!(site: s, point: point, command: "on", status: "failed", source: "automation", created_at: mid)
    end
  end

  def turn_on!(at: "08:00", to: [ "cliente@exemplo.com", "outra@exemplo.com" ], **extra)
    house = Notifications.house_prefs(tenant)
    Notifications.save_house!(tenant, house.merge("monthly_email" => { "enabled" => true, "at" => at, "to" => to }.merge(extra.stringify_keys)))
  end

  def sent = Notifications.house_prefs(tenant.reload).dig("monthly_email", "sent")

  def tick(at) = travel_to(zone.parse(at)) { monthly.email_tick }

  def pdf_text(bin) = PDF::Reader.new(StringIO.new(bin)).pages.map(&:text).join("\n")

  describe "tick" do
    before { site }

    it "devido: enfileira um e-mail do mês anterior e marca o mês antes" do
      turn_on!
      expect { tick("2026-12-01 08:05") }.to have_enqueued_mail(MonthlyReportMailer, :report).with(tenant, "2026-11", [ "cliente@exemplo.com", "outra@exemplo.com" ])
      expect(sent).to eq("2026-11")
    end

    it "antes da hora não sai" do
      turn_on!(at: "09:00")
      expect { tick("2026-12-01 08:59") }.not_to have_enqueued_mail(MonthlyReportMailer, :report)
      expect(sent).to be_nil
    end

    it "já enviado: ticks seguidos e reinício não reenviam" do
      turn_on!
      tick("2026-12-01 08:05")
      expect { tick("2026-12-01 08:06") }.not_to have_enqueued_mail(MonthlyReportMailer, :report)
      expect { tick("2026-12-02 10:00") }.not_to have_enqueued_mail(MonthlyReportMailer, :report)
    end

    it "servidor desligado no dia 1 manda no dia 3; passado o dia 3, aquele mês não vai" do
      turn_on!
      expect { tick("2026-12-04 08:05") }.not_to have_enqueued_mail(MonthlyReportMailer, :report)
      expect(sent).to be_nil
      expect { tick("2026-12-03 23:00") }.to have_enqueued_mail(MonthlyReportMailer, :report)
    end

    it "instalação em sombra não envia nem marca o mês" do
      turn_on!
      tenant.update!(settings: tenant.settings.merge("shadow" => true))
      expect { tick("2026-12-01 08:05") }.not_to have_enqueued_mail(MonthlyReportMailer, :report)
      expect(sent).to be_nil
    end

    it "sem SMTP não tenta nem marca o mês" do
      turn_on!
      allow(ApplicationMailer).to receive(:deliverable?).and_return(false)
      expect { tick("2026-12-01 08:05") }.not_to have_enqueued_mail(MonthlyReportMailer, :report)
      expect(sent).to be_nil
    end

    it "desligado ou sem destinatários não sai" do
      turn_on!(to: [])
      expect { tick("2026-12-01 08:05") }.not_to have_enqueued_mail(MonthlyReportMailer, :report)
      turn_on!(enabled: false)
      expect { tick("2026-12-01 08:05") }.not_to have_enqueued_mail(MonthlyReportMailer, :report)
    end

    it "erro numa instalação vai para o relatório e não para as outras" do
      other = create(:tenant)
      within(other) { create(:site, name: "Outra", timezone: "America/Sao_Paulo") }
      turn_on!
      Notifications.save_house!(other, Notifications.house_prefs(other).merge("monthly_email" => { "enabled" => true, "at" => "08:00", "to" => [ "x@exemplo.com" ] }))
      allow(monthly).to receive(:email_if_due).and_call_original
      allow(monthly).to receive(:email_if_due).with(having_attributes(id: tenant.id), anything).and_raise("quebrou")
      allow(Rails.error).to receive(:report)
      expect { tick("2026-12-01 08:05") }.to have_enqueued_mail(MonthlyReportMailer, :report).with(other, "2026-11", [ "x@exemplo.com" ])
      expect(Rails.error).to have_received(:report).with(an_instance_of(RuntimeError), hash_including(handled: true))
    end
  end

  describe "PDF" do
    it "traz o cabeçalho, as partes com dado e os nomes dos locais quando há dois, com acentos" do
      failed!(site, "Luz da sala")
      failed!(shop, "Vitrine ção")
      bin = within(tenant) { travel_to(zone.parse("2026-12-06 10:00")) { monthly::Pdf.render(tenant, Date.new(2026, 11, 1)) } }
      expect(bin).to start_with("%PDF")
      text = pdf_text(bin)
      # Título em negrito e maior: o pdf-reader junta as palavras (espaçamento da fonte), então compara sem espaços.
      expect(text.gsub(/\s+/, "")).to include("Relatóriodenovembrode2026·CasadaAna")
      expect(text).to include("Falhas", "Casa: 1 comando com falha: Luz da sala",
                              "Loja São João: 1 comando com falha: Vitrine ção")
      expect(text).not_to include("Alertas", "A casa fez sozinha")
    end

    it "um local só não leva o nome do local; mês vazio diz que não há nada" do
      failed!(site, "Luz da sala")
      text = pdf_text(within(tenant) { travel_to(zone.parse("2026-12-06 10:00")) { monthly::Pdf.render(tenant, Date.new(2026, 11, 1)) } })
      expect(text).to include("1 comando com falha: Luz da sala")
      expect(text).not_to include("Casa: 1 comando")
      empty = pdf_text(within(tenant) { travel_to(zone.parse("2026-12-06 10:00")) { monthly::Pdf.render(tenant, Date.new(2026, 8, 1)) } })
      expect(empty).to include("Nada a relatar neste mês.")
    end
  end

  describe "e-mail" do
    before do
      failed!(site, "Luz da sala")
      failed!(shop, "Vitrine")
    end

    def mail_for(to = [ "cliente@exemplo.com" ])
      travel_to(zone.parse("2026-12-06 10:00")) { MonthlyReportMailer.report(tenant, "2026-11", to).tap(&:deliver_now) }
    end

    it "assunto e corpo resumem o mês de todos os locais e o PDF vai anexo com o nome certo" do
      m = mail_for([ "cliente@exemplo.com", "outra@exemplo.com" ])
      expect(m.to).to eq([ "cliente@exemplo.com", "outra@exemplo.com" ])
      expect(m.subject).to eq("Relatório de novembro de 2026 · Casa da Ana")
      expect(m.text_part.body.decoded).to include("0 alertas · 2 falhas", "PDF anexo", "relatorio-2026-11.pdf")
      expect(m.html_part.body.decoded).to include("0 alertas · 2 falhas")
      pdf = m.attachments.first
      expect([ pdf.filename, pdf.mime_type ]).to eq([ "relatorio-2026-11.pdf", "application/pdf" ])
      expect(pdf.decoded).to start_with("%PDF")
      expect(ActionMailer::Base.deliveries.size).to eq(1)
    end

    it "no idioma do dono ativo mais antigo; sem dono, o padrão" do
      owner.update!(dashboard_prefs: { "locale" => "es" })
      create(:user, tenant: tenant, role: "owner", dashboard_prefs: { "locale" => "en" })
      m = mail_for
      expect(m.subject).to eq("Informe de noviembre de 2026 · Casa da Ana")
      expect(m.text_part.body.decoded).to include("PDF adjunto")
      owner.update!(disabled_at: Time.current)
      expect(mail_for.subject).to eq("November 2026 report · Casa da Ana")
      within(tenant) { User.where(tenant: tenant).update_all(role: "member") }
      expect(within(tenant) { monthly.house_locale(tenant) }).to eq(I18n.default_locale)
    end

    it "o push da parte 1 continua com os locais da pessoa" do
      travel_to(zone.parse("2026-12-06 10:00")) do
        within(tenant) { expect(monthly.body(Notifications::Digest.sites_for(owner), monthly.range(tenant, Date.new(2026, 11, 1)))).to eq("0 alertas · 2 falhas") }
      end
    end

    it "falha de SMTP vai para o relatório de erro e não repete sozinha" do
      allow(Rails.error).to receive(:report)
      allow_any_instance_of(Mail::Message).to receive(:deliver).and_raise(Net::SMTPFatalError.new("550 recusado")) # rubocop:disable RSpec/AnyInstance
      travel_to(zone.parse("2026-12-06 10:00")) do
        expect { ActionMailer::MailDeliveryJob.perform_now("MonthlyReportMailer", "report", "deliver_now", args: [ tenant, "2026-11", [ "a@exemplo.com" ] ]) }.not_to raise_error
      end
      expect(Rails.error).to have_received(:report).with(an_instance_of(Net::SMTPFatalError), hash_including(handled: true))
      expect(enqueued_jobs).to be_empty
    end
  end
end
