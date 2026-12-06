require "rails_helper"

# Diagnóstico com IA no resumo diário (issues#137): a API e a tela do resumo trazem a parte "diagnosis" lida do
# guardado (sem chamar a IA), e a caixa em Configurações → IA liga e desliga (só o Dono muda).
RSpec.describe "Diagnóstico no resumo diário (telas e API)" do
  let(:user) { create(:user, name: "Dona") }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let(:point) { within(tenant) { create(:point, site: site, device: create(:device, site: site, name: "DVR"), name: "Canal 19") } }
  let(:text) { "Canal 19 do DVR caiu 6 vezes, sempre entre 05h-09h: provável sol ou fonte" }

  def sign_in(u = user) = post("/entrar", params: { email: u.email, password: "12345678" })

  def guardar!(date = Date.current)
    within(tenant) do
      DigestDiagnosis.create!(site: site, date: date, readings: [ { "text" => text, "subject_type" => "point", "subject_id" => point.id, "confidence" => "alta" } ])
    end
  end

  def ligar! = tenant.update!(settings: { "ai" => { "diagnosis_enabled" => true } })

  it "GET /api/v1/notifications/digest traz a seção diagnosis com as leituras guardadas, sem chamar a IA" do
    ligar!
    guardar!
    get "/api/v1/notifications/digest", headers: auth_headers(user)
    part = data["sections"].find { |s| s["key"] == "diagnosis" }
    expect(part).to include("label" => "Diagnóstico", "icon" => "light-bulb", "lines" => [ text ])
    expect(within(tenant) { AiCall.count }).to eq(0)
  end

  it "desligado, a seção não vem; quem não tem papel no local não vê" do
    guardar!
    get "/api/v1/notifications/digest", headers: auth_headers(user)
    expect(data["sections"].map { |s| s["key"] }).not_to include("diagnosis")

    ligar!
    membro = create(:user, tenant: tenant, role: "member")
    get "/api/v1/notifications/digest", headers: auth_headers(membro)
    expect(data["sections"].map { |s| s["key"] }).not_to include("diagnosis")
  end

  it "a tela do resumo mostra a parte Diagnóstico" do
    ligar!
    guardar!(Date.yesterday)
    sign_in
    get "/notificacoes/resumo"
    expect(response.body).to include("Diagnóstico", text)
  end

  it "Configurações → IA: o Dono liga e desliga com o aviso; administrador vê mas não muda" do
    sign_in
    get "/configuracoes/ia"
    expect(response.body).to include("Diagnóstico no resumo diário", "Desligado", "IP, MAC", "Nenhum provedor de IA configurado")

    patch "/configuracoes/ia", params: { ai: { diagnosis_enabled: "1" } }
    expect(response).to redirect_to("/configuracoes/ia#diagnostico")
    expect(flash[:notice]).to include("Diagnóstico ligado")
    expect(tenant.reload.settings.dig("ai", "diagnosis_enabled")).to be(true)

    patch "/configuracoes/ia", params: { ai: { limit_calls: "10" } }
    expect(tenant.reload.settings["ai"]).to include("diagnosis_enabled" => true, "limit_calls" => 10)

    patch "/configuracoes/ia", params: { ai: { diagnosis_enabled: "0" } }
    expect(flash[:notice]).to include("desligado")
    expect(tenant.reload.settings["ai"]).to include("diagnosis_enabled" => false, "limit_calls" => 10)

    admin = create(:user, tenant: tenant, role: "admin")
    delete "/sair"
    sign_in(admin)
    get "/configuracoes/ia"
    expect(response.body).to include("Diagnóstico no resumo diário")
    expect(response.body).not_to include('name="ai[diagnosis_enabled]"')
    patch "/configuracoes/ia", params: { ai: { diagnosis_enabled: "1" } }
    expect(tenant.reload.settings.dig("ai", "diagnosis_enabled")).to be(false)
  end
end
