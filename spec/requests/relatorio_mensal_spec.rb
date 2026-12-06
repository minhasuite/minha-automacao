require "rails_helper"

# Relatório mensal na web e no app (issues#132): /notificacoes/resumo-mensal?mes=AAAA-MM com as partes do mês, o
# seletor de mês (anterior/próximo, corrente "até hoje", futuro cai no anterior fechado), estado vazio, a versão de
# impressão (cabeçalho só no papel) e a preferência na tela de avisos; pelo AppScreen, a mesma tela sem o botão de
# imprimir. Pessoa sem papel no local não vê os números dele.
RSpec.describe "Relatório mensal" do
  let(:zone) { ActiveSupport::TimeZone["America/Sao_Paulo"] }
  let(:owner) { create(:user, name: "Dona") }
  let(:tenant) { owner.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa", timezone: "America/Sao_Paulo") } }
  let!(:shop) { within(tenant) { create(:site, name: "Loja", timezone: "America/Sao_Paulo") } }
  let(:member) { create(:user, tenant: tenant, role: "member", name: "Morador") }
  let(:now) { zone.parse("2026-12-06 10:00") }

  def sign_in(u) = post("/entrar", params: { email: u.email, password: "12345678" })

  def failed!(s, name)
    within(tenant) do
      point = create(:point, device: create(:device, site: s, name: name), site: s, name: name)
      Command.create!(site: s, point: point, command: "on", status: "failed", source: "automation", created_at: zone.parse("2026-11-15 12:00"))
    end
  end

  around { |ex| travel_to(now) { ex.run } }

  before do
    failed!(site, "Luz da sala")
    failed!(shop, "Vitrine")
  end

  it "sem mês abre o mês anterior com as partes, o seletor e a versão de impressão" do
    sign_in(owner)
    get "/notificacoes/resumo-mensal"
    expect(response).to have_http_status(:ok)
    body = response.body
    expect(body).to include("Relatório mensal", "Novembro de 2026", "Casa: 1 comando com falha: Luz da sala", "Loja: 1 comando com falha: Vitrine",
                            "Imprimir / salvar PDF", "Relatório de novembro de 2026 · #{tenant.name}", "mes=2026-10", "mes=2026-12")
    expect(body).not_to include("Parcial, até hoje")
    expect(body).to include('data-action="print#print"', "print:hidden", "hidden print:block", "ss-print-title")
  end

  it "mes futuro ou inválido cai no anterior fechado; o corrente mostra \"até hoje\" e sem próximo" do
    sign_in(owner)
    get "/notificacoes/resumo-mensal", params: { mes: "2027-02" }
    expect(response.body).to include("Novembro de 2026")
    get "/notificacoes/resumo-mensal", params: { mes: "abc" }
    expect(response.body).to include("Novembro de 2026")
    get "/notificacoes/resumo-mensal", params: { mes: "2026-12" }
    expect(response.body).to include("Dezembro de 2026", "Parcial, até hoje", "Dezembro de 2026 até hoje")
    expect(response.body).not_to include("mes=2027-01")
  end

  it "mês sem dado mostra o estado vazio" do
    sign_in(owner)
    get "/notificacoes/resumo-mensal", params: { mes: "2026-08" }
    expect(response.body).to include("Agosto de 2026", "Nada a relatar neste mês.")
    expect(response.body).not_to include("Luz da sala")
  end

  it "pessoa sem papel no local não vê os números dele" do
    within(tenant) { create(:site_membership, site: site, user: member, role: "resident") }
    sign_in(member)
    get "/notificacoes/resumo-mensal", params: { mes: "2026-11" }
    expect(response.body).to include("1 comando com falha: Luz da sala")
    expect(response.body).not_to include("Vitrine", "Loja:")
  end

  it "preferência na tela de avisos, desligada por padrão, e grava ligado + hora" do
    sign_in(owner)
    get "/notificacoes/preferencias"
    expect(response.body).to include("Relatório mensal", "Mandar o relatório", 'name="prefs[monthly_at]"', "/notificacoes/resumo-mensal")
    patch "/notificacoes/preferencias", params: { prefs: { monthly_enabled: "1", monthly_at: "07:30", digest_enabled: "0" } }
    expect(Notifications.user_prefs(owner.reload)["monthly"]).to eq("enabled" => true, "at" => "07:30")
  end

  describe "app (AppScreen e API)" do
    def auth(u) = auth_headers(u)

    it "abre a mesma tela pelo /screen, sem o botão de imprimir nem o cabeçalho do papel" do
      get "/api/v1/screen", params: { path: "/notificacoes/resumo-mensal?mes=2026-11" }, headers: auth(owner)
      expect(response).to have_http_status(:ok)
      text = response.body
      expect(text).to include("Luz da sala", "Novembro de 2026", "Anterior")
      expect(text).not_to include("Imprimir / salvar PDF", "ss-print-title")
    end

    it "preferências pela API" do
      patch "/api/v1/notifications/preferences", params: { monthly_enabled: true, monthly_at: "08:15" }, headers: auth(owner), as: :json
      expect(response.parsed_body.dig("data", "monthly")).to eq("enabled" => true, "at" => "08:15")
    end
  end
end
