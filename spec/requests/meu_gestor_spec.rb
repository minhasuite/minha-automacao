require "rails_helper"

# Meu Gestor (minhasuite/issues#319): só o Dono conecta, edita e desconecta (o técnico do local não), e a opção da
# regra de alerta só aparece com a integração conectada; pela API, a opção entra e sai no JSON.
RSpec.describe "Meu Gestor na web" do
  let(:owner) { create(:user) }
  let(:tenant) { owner.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Loja") } }
  let(:point) { within(tenant) { create(:point, site: site, device: create(:device, site: site), name: "Temperatura", capability: "measure", value: -18) } }

  def sign_in(u) = post("/entrar", params: { email: u.email, password: "12345678" })

  def integration!
    within(tenant) do
      site.integrations.create!(driver: "meu_gestor", name: "Meu Gestor", poll_s: 0,
                                settings: { "url" => "https://gestor.exemplo.com", "instance_ref" => "inst-1", "account" => "Mercado" },
                                credentials: { "api_key" => "svc_chave_de_teste" }.to_json)
    end
  end

  it "técnico com :manage no local não conecta, não edita nem desconecta; o Dono sim, sem a chave na tela" do
    tech = create(:user, tenant: tenant, role: "admin")
    within(tenant) { SiteMembership.create!(site: site, user: tech, role: "technician") }
    i = integration!
    sign_in(tech)
    get "/locais/#{site.id}/integracoes/nova", params: { tipo: "meu_gestor" }
    expect(flash[:alert]).to eq(I18n.t("flash.owner_only"))
    post "/locais/#{site.id}/integracoes", params: { tipo: "meu_gestor", integration: { url: "https://gestor.exemplo.com", api_key: "x" } }
    expect(flash[:alert]).to eq(I18n.t("flash.owner_only"))
    get "/integracoes/#{i.id}/conectar"
    expect(flash[:alert]).to eq(I18n.t("flash.owner_only"))
    delete "/integracoes/#{i.id}"
    expect(within(tenant) { Integration.exists?(i.id) }).to be(true)

    sign_in(owner)
    get "/locais/#{site.id}/integracoes/nova", params: { tipo: "meu_gestor" }
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("integration[url]", "integration[api_key]")
    get "/integracoes/#{i.id}/conectar"
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Mercado", "Abrir chamado no Meu Gestor")
    expect(response.body).not_to include("svc_chave_de_teste")
    delete "/integracoes/#{i.id}"
    expect(within(tenant) { Integration.exists?(i.id) }).to be(false)
  end

  it "a opção da regra só aparece com a integração conectada e é desligada por padrão; a API lê e grava" do
    sign_in(owner)
    get new_site_alert_rule_path(site)
    expect(response.body).not_to include("alert_rule[maintenance_call]")
    expect(response.body).to include("conecte o Meu Gestor")

    integration!
    get new_site_alert_rule_path(site)
    expect(response.body).to include("alert_rule[maintenance_call]", "Abrir chamado no Meu Gestor")
    expect(within(tenant) { AlertRule.new.maintenance_call }).to be(false)

    post "/api/v1/sites/#{site.id}/alert_rules", params: { name: "Quente", point_id: point.id, operator: "gt", value: -15, maintenance_call: true },
                                                 headers: auth_headers(owner), as: :json
    expect(response).to have_http_status(:created)
    expect(JSON.parse(response.body).dig("data", "maintenance_call")).to be(true)
  end

  # A volta (issues#327): a central de alertas, o diário e a API dizem que o fechamento veio do Meu Gestor.
  it "fechado pelo Meu Gestor aparece na central, no diário e na API, com e sem ciente dado aqui" do
    integration!
    tech = create(:user, tenant: tenant, name: "Ana Técnica")
    sign_in(owner)
    rule = within(tenant) { AlertRule.create!(site: site, point: point, name: "Freezer quente", operator: "gt", value: "-15", maintenance_call: true) }
    other_rule = within(tenant) { AlertRule.create!(site: site, point: point, name: "Freezer muito quente", operator: "gt", value: "-10", maintenance_call: true) }
    done, cancelled = within(tenant) do
      [ Alert.create!(site: site, alert_rule: rule, point: point, opened_at: 1.hour.ago),
        Alert.create!(site: site, alert_rule: other_rule, point: point, opened_at: 1.hour.ago, acked_by: tech, acked_at: 30.minutes.ago) ]
    end
    within(tenant) do
      done.close_from_gestor!(outcome: "done", by: "Seu Zé")
      cancelled.close_from_gestor!(outcome: "cancelled")
    end

    get "/alertas"
    expect(response.body).to include("Fechado pelo Meu Gestor (concluído por Seu Zé)", "Fechado pelo Meu Gestor (cancelado)",
                                     "ciente por Ana Técnica")
    expect(response.body).not_to include("ciente por alguém")

    get "/api/v1/sites/#{site.id}/logbook", params: { sources: [ "alerts" ] }, headers: auth_headers(owner)
    rows = JSON.parse(response.body)["data"]
    acked = rows.select { _1["state"] == "Ciente" }.to_h { [ _1["title"], _1["user"] ] }
    expect(acked).to eq("Freezer quente" => "Meu Gestor", "Freezer muito quente" => "Ana Técnica")
    expect(rows.select { _1["state"] == "Fechou" }.map { _1["user"] }).to eq([ "Meu Gestor", "Meu Gestor" ])

    get "/api/v1/alerts/#{done.id}", headers: auth_headers(owner)
    expect(JSON.parse(response.body)["data"]).to include("closed_source" => "meu_gestor", "closed_outcome" => "done",
                                                         "closed_by_name" => "Seu Zé", "acked_by_id" => nil)
    get "/api/v1/alerts", params: { status: "all" }, headers: auth_headers(owner)
    expect(JSON.parse(response.body)["data"].find { _1["id"] == cancelled.id })
      .to include("closed_source" => "meu_gestor", "closed_outcome" => "cancelled", "closed_by_name" => nil, "acked_by_id" => tech.id)
  end
end
