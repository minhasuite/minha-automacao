require "rails_helper"

# Aparelhos homologados (issues#130): GET /integrador/aparelhos, só leitura, só o dono e só na central
# (INTEGRATOR_HUB=1), com filtro de status e busca pelo servidor.
RSpec.describe "Integrador: aparelhos homologados" do
  let(:owner) { create(:user) }

  around do |ex|
    old = ENV.fetch("INTEGRATOR_HUB", nil)
    ex.run
  ensure
    ENV["INTEGRATOR_HUB"] = old
  end

  def sign_in(u = owner) = post("/entrar", params: { email: u.email, password: "12345678" })
  def badges = Nokogiri::HTML(response.body).css("#homologados .ss-badge").map { |b| b.text.strip }.uniq

  it "404 sem INTEGRATOR_HUB=1" do
    ENV["INTEGRATOR_HUB"] = nil
    sign_in
    get "/integrador/aparelhos"
    expect(response).to have_http_status(:not_found)
  end

  it "não dono é barrado como no resto da central" do
    ENV["INTEGRATOR_HUB"] = "1"
    member = create(:user, tenant: owner.tenant, role: "member", email: "membro.homolog@ex.com")
    sign_in(member)
    get "/integrador/aparelhos"
    expect(response).to redirect_to("/")
  end

  it "o dono vê a lista inteira, com o link a partir da central" do
    ENV["INTEGRATOR_HUB"] = "1"
    sign_in
    get "/integrador"
    expect(response.body).to include("/integrador/aparelhos", "Aparelhos homologados")
    get "/integrador/aparelhos"
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Aparelhos homologados", "xiaomi.vacuum.d109gl", "zigbee2mqtt")
    expect(badges).to include("Testado em casa", "Só simulador", "Não testado")
  end

  it "?status=so_simulador só traz esse status, e a busca combina com o filtro" do
    ENV["INTEGRATOR_HUB"] = "1"
    sign_in
    get "/integrador/aparelhos", params: { status: "so_simulador" }
    expect(badges).to eq([ "Só simulador" ])
    get "/integrador/aparelhos", params: { status: "testado_em_casa", q: "xiaomi" }
    expect(badges).to eq([ "Testado em casa" ])
    expect(response.body).to include("xiaomi.vacuum.d109gl")
  end

  it "busca sem resultado mostra o estado vazio com 'Limpar filtro' para a lista inteira" do
    ENV["INTEGRATOR_HUB"] = "1"
    sign_in
    get "/integrador/aparelhos", params: { q: "nada-com-esse-nome" }
    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    expect(page.css("#homologados")).to be_empty
    expect(response.body).to include("Nenhum aparelho com esse filtro")
    expect(page.css("a").find { |a| a.text.strip == "Limpar filtro" }&.[]("href")).to eq("/integrador/aparelhos")
  end

  it "YAML com erro quebra a tela com a mensagem clara" do
    ENV["INTEGRATOR_HUB"] = "1"
    allow(Homologacao).to receive(:read).and_return([ { "chave" => "nao_existe", "modelo" => "x", "status" => "nao_testado" } ])
    sign_in
    expect { get "/integrador/aparelhos" }.to raise_error(Homologacao::Error, /nao_existe/)
  end
end
