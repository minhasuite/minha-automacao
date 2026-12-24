require "rails_helper"

# minhasuite/issues#398: o h1 das telas do layout "auth" (próprio, sem o Ss::AuthLayoutComponent) se decifra uma vez ao
# abrir, como nos outros produtos: Ss::ScrambleTextComponent(mono: false, once: true) dentro do h1 que já existia.
# O texto final fica no .ss-sr (o que o leitor de tela lê) e a camada animada é aria-hidden; com Reduzir movimento a gem
# mostra a frase pronta (prefers-reduced-motion / .ss-reduce-motion).
RSpec.describe "Título que se decifra nas telas de entrada" do
  # Instalação já configurada (sem usuário o /entrar vai ao onboarding).
  let!(:user) { create(:user) }

  def doc = Nokogiri::HTML5(response.body)

  def expect_scramble_title(text)
    h1 = doc.at_css("h1")
    expect(h1).to be_present
    expect(h1["class"]).to include("text-2xl")
    scramble = h1.at_css(".ss-scramble.ss-scramble--inherit[data-controller=ss-scramble-text]")
    expect(scramble).to be_present
    expect(scramble["data-ss-scramble-text-mono-value"]).to eq("false")
    expect(scramble["data-ss-scramble-text-once-value"]).to eq("true")
    expect(scramble.at_css(".ss-sr").text).to eq(text)
    expect(scramble.at_css(".ss-scramble-out")["aria-hidden"]).to eq("true")
  end

  it "Entrar" do
    get "/entrar"
    expect(response).to have_http_status(:ok)
    expect_scramble_title(I18n.t("sessions.heading"))
  end

  it "Entrar com a senha errada (422) mantém o título com once: a gem mostra a frase pronta" do
    post "/entrar", params: { email: user.email, password: "errada-123" }
    expect(response).to have_http_status(:unprocessable_content)
    expect_scramble_title(I18n.t("sessions.heading"))
  end

  it "Criar conta (cadastro aberto)" do
    allow(Signup).to receive(:open?).and_return(true)
    get "/criar-conta"
    expect(response).to have_http_status(:ok)
    expect_scramble_title(I18n.t("signup.heading"))
  end

  it "Esqueci a senha" do
    get "/esqueci-a-senha"
    expect(response).to have_http_status(:ok)
    expect_scramble_title(I18n.t("passwords.heading"))
  end

  it "Convite inválido" do
    get "/convite/nao-existe"
    expect(response).to have_http_status(:not_found)
    expect_scramble_title(I18n.t("invites.invalid"))
  end
end
