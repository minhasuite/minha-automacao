require "rails_helper"

# Meu Gestor · Horário da loja (minhasuite/issues#329): técnico do local configura; a tela mostra a loja, a situação de
# agora, as próximas aberturas, os feriados e a última leitura, e os estados (sem lojas, sem horário, erro, sem conexão),
# na web e no app (AppScreen), nunca com a chave. A tela só lê o que está guardado: nenhum pedido ao Gestor.
RSpec.describe "Meu Gestor · Horário da loja na web e no app" do
  let(:owner) { create(:user) }
  let(:tenant) { owner.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Loja", timezone: "America/Sao_Paulo") } }
  let(:tech) do
    create(:user, tenant: tenant, role: "admin").tap { |u| within(tenant) { SiteMembership.create!(site: site, user: u, role: "technician") } }
  end
  let(:key) { "svc_chave_de_teste_horario" }

  def sign_in(u) = post("/entrar", params: { email: u.email, password: "12345678" })
  def at(text) = ActiveSupport::TimeZone["America/Sao_Paulo"].parse(text)

  def opening
    { "configured" => true, "read_at" => "2026-12-21T10:00:00-03:00", "valid_until" => "2027-01-21T00:00:00-03:00",
      "intervals" => [ %w[2026-12-21T08:00:00-03:00 2026-12-21T18:00:00-03:00], %w[2026-12-22T08:00:00-03:00 2026-12-22T18:00:00-03:00],
                       %w[2026-12-23T08:00:00-03:00 2026-12-23T18:00:00-03:00] ].map { |s, e| { "starts_at" => s, "ends_at" => e } },
      "holidays" => [ { "date" => "2026-12-25", "name" => "Natal" } ] }
  end

  def integration!(**settings)
    within(tenant) do
      i = site.integrations.create!(driver: "meu_gestor_hours", name: "Meu Gestor · Horário da loja", poll_s: 0,
                                    settings: { "url" => "https://gestor.exemplo.com", "stores" => [ { "id" => "s1", "name" => "Loja Centro" } ],
                                                "store_id" => "s1", "store_name" => "Loja Centro", "opening" => opening }.merge(settings),
                                    credentials: { "api_key" => key }.to_json)
      Integrations::MeuGestorHoursPlugin.device_for(i)
      i
    end
  end

  around { |ex| travel_to(at("2026-12-21 10:20")) { ex.run } }

  it "técnico abre o assistente com o endereço do Meu Gestor e o escopo da chave" do
    sign_in(tech)
    get "/locais/#{site.id}/integracoes/nova", params: { tipo: "meu_gestor_hours" }
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("https://meugestor.minhasuite.com", "integration[api_key]", "Ler a escala")
  end

  it "aberta: loja, até quando, próximas aberturas, feriados e última leitura, sem a chave e sem pedir nada ao Gestor" do
    i = integration!
    sign_in(tech)
    get "/integracoes/#{i.id}/conectar"
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Loja Centro", "Aberta agora até 18:00", "Amanhã", "Qua, 23/12", "08:00–18:00", "Natal", "Última leitura")
    expect(response.body).not_to include(key)
    expect(a_request(:any, /gestor/)).not_to have_been_made
  end

  it "fechada: abre amanhã; sem conexão segue o guardado e diz até quando" do
    i = integration!
    i.update_columns(status: "error", last_error: "Sem conexão com o Meu Gestor: connection refused")
    travel_to(at("2026-12-21 19:00"))
    sign_in(tech)
    get "/integracoes/#{i.id}/conectar"
    expect(response.body).to include("Fechada, abre amanhã às 08:00", "Sem conexão com o Meu Gestor", "seguindo o horário guardado")
  end

  it "estados: sem lojas, sem loja escolhida, horário não cadastrado, chave sem escopo, horário vencido" do
    sign_in(tech)
    i = integration!("stores" => [], "store_id" => nil, "opening" => nil)
    get "/integracoes/#{i.id}/conectar"
    expect(response.body).to include(I18n.t("meu_gestor_hours.form.no_stores"))

    i = integration!("store_id" => nil, "opening" => nil)
    get "/integracoes/#{i.id}/conectar"
    expect(response.body).to include(I18n.t("meu_gestor_hours.connect.no_store"))

    i = integration!("opening" => { "configured" => false, "read_at" => "2026-12-21T10:00:00-03:00" })
    get "/integracoes/#{i.id}/conectar"
    expect(response.body).to include("Horário da loja não cadastrado no Meu Gestor", "Indisponível")

    i = integration!
    i.update_columns(status: "error", last_error: I18n.t("meu_gestor_hours.errors.forbidden"))
    get "/integracoes/#{i.id}/conectar"
    expect(response.body).to include(CGI.escapeHTML(I18n.t("meu_gestor_hours.errors.forbidden")))

    travel_to(at("2027-01-22 09:00"))
    get "/integracoes/#{i.id}/conectar"
    expect(response.body).to include("Horário indisponível. O horário guardado valia até")
  end

  it "o app abre a mesma tela pelo AppScreen" do
    i = integration!
    get "/api/v1/screen", params: { path: "/integracoes/#{i.id}/conectar" }, headers: auth_headers(owner)
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig("meta", "status")).to eq(200)
    body = response.parsed_body.to_json
    # APPWEB_DUMP grava a página como fixture do app (minha-automacao-app/test/fixtures/screens).
    File.write("#{ENV['APPWEB_DUMP']}/horario_da_loja.json", JSON.pretty_generate(response.parsed_body)) if ENV["APPWEB_DUMP"].present? && FileUtils.mkdir_p(ENV["APPWEB_DUMP"])
    expect(body).to include("Loja Centro", "Aberta agora até 18:00", "Natal", "integration[store_id]")
    expect(body).not_to include(key)
  end
end
