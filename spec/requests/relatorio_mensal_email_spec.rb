require "rails_helper"

# E-mail mensal da casa nas preferências (issues#152): administrador liga, escolhe a hora e de 1 a 5 destinatários
# (web e API), não administrador não vê nem altera, e-mail inválido/repetido/mais de 5 = 422 sem salvar nada, PATCH sem
# os campos novos não apaga, aviso sem SMTP e o "Enviar agora" (enfileira sem marcar o mês).
RSpec.describe "Relatório mensal por e-mail nas preferências" do
  let(:zone) { ActiveSupport::TimeZone["America/Sao_Paulo"] }
  let(:owner) { create(:user, name: "Dona") }
  let(:tenant) { owner.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa", timezone: "America/Sao_Paulo") } }
  let(:member) { create(:user, tenant: tenant, role: "member", name: "Morador") }

  def sign_in(u) = post("/entrar", params: { email: u.email, password: "12345678" })
  def email_prefs = Notifications.house_prefs(tenant.reload)["monthly_email"]
  def quiet = Notifications.user_prefs(owner.reload).dig("quiet", "enabled")

  around { |ex| travel_to(zone.parse("2026-12-06 10:00")) { ex.run } }

  describe "API" do
    it "administrador salva e lê house.monthly_email; PATCH sem os campos não apaga" do
      patch "/api/v1/notifications/preferences", headers: auth_headers(owner),
                                                 params: { monthly_email_enabled: true, monthly_email_at: "07:30", monthly_email_to: [ "a@exemplo.com", "b@exemplo.com" ] }, as: :json
      expect(response).to have_http_status(:ok)
      expect(data.dig("house", "monthly_email")).to eq("enabled" => true, "at" => "07:30", "to" => [ "a@exemplo.com", "b@exemplo.com" ], "deliverable" => true)
      patch "/api/v1/notifications/preferences", headers: auth_headers(owner), params: { quiet_enabled: true, house_quiet_enabled: false }, as: :json
      expect(email_prefs).to include("enabled" => true, "at" => "07:30", "to" => [ "a@exemplo.com", "b@exemplo.com" ])
      get "/api/v1/notifications/preferences", headers: auth_headers(owner)
      expect(data.dig("house", "monthly_email", "to")).to eq([ "a@exemplo.com", "b@exemplo.com" ])
    end

    it "não administrador não vê e o PATCH ignora os campos" do
      get "/api/v1/notifications/preferences", headers: auth_headers(member)
      expect(data).not_to have_key("house")
      patch "/api/v1/notifications/preferences", headers: auth_headers(member),
                                                 params: { monthly_email_enabled: true, monthly_email_to: "x@exemplo.com" }, as: :json
      expect(response).to have_http_status(:ok)
      expect(email_prefs).to include("enabled" => false, "to" => [])
    end

    it "e-mail inválido, repetido, mais de 5 ou ligado sem ninguém: 422 por campo e nada salvo, nem o da pessoa" do
      [ "a@exemplo.com, nao-e-email", "A@exemplo.com, a@EXEMPLO.com", (1..6).map { |i| "p#{i}@exemplo.com" }.join(","), "" ].each do |to|
        patch "/api/v1/notifications/preferences", headers: auth_headers(owner),
                                                   params: { quiet_enabled: true, monthly_email_enabled: true, monthly_email_to: to }, as: :json
        expect(response).to have_http_status(:unprocessable_content)
        expect(json.dig("error", "code")).to eq("validation_failed")
        expect(json.dig("error", "details", "monthly_email_to")).to be_present
      end
      expect(quiet).to be(false)
      expect(email_prefs).to include("enabled" => false, "to" => [])
    end
  end

  describe "web" do
    it "administrador vê a seção, salva e a tela mostra os destinatários" do
      sign_in(owner)
      get "/notificacoes/preferencias"
      expect(response.body).to include("Relatório mensal por e-mail", "Destinatários", "Enviar agora", 'id="enviar-relatorio"')
      expect(response.body).not_to include("E-mail não configurado neste servidor")
      patch "/notificacoes/preferencias", params: { prefs: { monthly_email_enabled: "1", monthly_email_at: "09:00", monthly_email_to: "cliente@exemplo.com; outra@exemplo.com" } }
      expect(response).to redirect_to("/notificacoes/preferencias")
      expect(email_prefs).to include("enabled" => true, "at" => "09:00", "to" => [ "cliente@exemplo.com", "outra@exemplo.com" ])
      get "/notificacoes/preferencias"
      expect(response.body).to include("cliente@exemplo.com, outra@exemplo.com")
    end

    it "e-mail repetido volta com 422, o erro embaixo do campo e nada salvo" do
      sign_in(owner)
      patch "/notificacoes/preferencias", params: { prefs: { quiet_enabled: "1", monthly_email_enabled: "1", monthly_email_to: "a@exemplo.com, A@exemplo.com" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Há endereço repetido", "ss-field-error", "is-invalid", "a@exemplo.com, A@exemplo.com")
      expect(quiet).to be(false)
      expect(email_prefs["to"]).to eq([])
    end

    it "não administrador não vê a seção, não altera e não envia" do
      sign_in(member)
      get "/notificacoes/preferencias"
      expect(response.body).not_to include("Relatório mensal por e-mail")
      patch "/notificacoes/preferencias", params: { prefs: { monthly_email_enabled: "1", monthly_email_to: "x@exemplo.com" } }
      expect(email_prefs["to"]).to eq([])
      Notifications.save_house!(tenant, Notifications.house_prefs(tenant).merge("monthly_email" => { "enabled" => true, "at" => "08:00", "to" => [ "x@exemplo.com" ] }))
      expect { post "/notificacoes/preferencias/enviar-relatorio" }.not_to have_enqueued_mail(MonthlyReportMailer, :report)
      expect(response).to have_http_status(:not_found)
    end

    it "sem SMTP a tela avisa, o botão fica indisponível e os campos salvam" do
      allow(ApplicationMailer).to receive(:deliverable?).and_return(false)
      sign_in(owner)
      get "/notificacoes/preferencias"
      expect(response.body).to include("E-mail não configurado neste servidor")
      expect(response.body).to match(/<button[^>]*form="enviar-relatorio"[^>]*disabled|<button[^>]*disabled[^>]*form="enviar-relatorio"/)
      patch "/notificacoes/preferencias", params: { prefs: { monthly_email_enabled: "1", monthly_email_to: "a@exemplo.com" } }
      expect(email_prefs["to"]).to eq([ "a@exemplo.com" ])
      expect { post "/notificacoes/preferencias/enviar-relatorio" }.not_to have_enqueued_mail(MonthlyReportMailer, :report)
      expect(flash[:alert]).to eq("E-mail não configurado neste servidor: nada foi enviado.")
      get "/api/v1/notifications/preferences", headers: auth_headers(owner)
      expect(data.dig("house", "monthly_email", "deliverable")).to be(false)
    end

    it "Enviar agora: administrador enfileira o mês anterior sem marcar o mês; sem destinatários avisa" do
      sign_in(owner)
      expect { post "/notificacoes/preferencias/enviar-relatorio" }.not_to have_enqueued_mail(MonthlyReportMailer, :report)
      expect(flash[:alert]).to eq("Salve ao menos um destinatário antes de enviar.")
      Notifications.save_house!(tenant, Notifications.house_prefs(tenant).merge("monthly_email" => { "enabled" => false, "at" => "08:00", "to" => [ "a@exemplo.com", "b@exemplo.com" ] }))
      expect { post "/notificacoes/preferencias/enviar-relatorio" }
        .to have_enqueued_mail(MonthlyReportMailer, :report).with(tenant, "2026-11", [ "a@exemplo.com", "b@exemplo.com" ])
      expect(response).to redirect_to("/notificacoes/preferencias#relatorio-email")
      expect(flash[:notice]).to eq("Relatório enviado para 2 endereços.")
      expect(email_prefs).not_to have_key("sent")
    end
  end
end
