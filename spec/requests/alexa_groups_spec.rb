require "rails_helper"

# issues#305: página "Grupos da Alexa" da integração (web e app pelo AppScreen).
# Só o dono do local; a prévia só lê; aplicar vai para o job com o digest da prévia.
RSpec.describe "Grupos da Alexa (tela)" do
  include ActiveJob::TestHelper

  let(:user) { create(:user, name: "Teste Dono") }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let(:base) { "https://alexa.amazon.com.br" }
  let!(:integration) do
    within(tenant) do
      site.integrations.create!(driver: "alexa", name: "Alexa", status: "ok", settings: { "host" => "alexa.amazon.com.br" },
                                credentials: { "cookies" => { "session-id" => "S1", "csrf" => "C1" } }.to_json)
    end
  end
  let!(:echo) do
    within(tenant) do
      area = create(:area, site: site, name: "Sala")
      d = create(:device, site: site, area: area, name: "Echo da sala", driver: "alexa", external_id: "G0C", integration: integration)
      create(:point, device: d, site: site, name: "Falar", capability: "speaker", history: "none")
      d
    end
  end
  let(:path) { "/integracoes/#{integration.id}/grupos-alexa" }

  def sign_in(who = user) = post("/entrar", params: { email: who.email, password: "12345678" })

  def stub_reads
    appliances = { "locationDetails" => { "L" => { "amazonBridgeDetails" => { "amazonBridgeDetails" => { "B" => { "applianceDetails" => { "applianceDetails" => {
      "E" => { "applianceId" => "AlexaBridge_G0C", "friendlyName" => "Echo da sala", "alexaDeviceIdentifierList" => [ { "dmsDeviceSerialNumber" => "G0C" } ] }
    } } } } } } } }
    stub_request(:get, "#{base}/api/phoenix").to_return(body: { "networkDetail" => appliances.to_json }.to_json)
    stub_request(:get, "#{base}/api/phoenix/group").to_return(body: { "applianceGroups" => [] }.to_json)
  end

  it "dono: abre, vê a prévia (só leitura), sincroniza pelo job com o digest e liga a automática" do
    sign_in
    get path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Grupos da Alexa", "Ver prévia", "Ainda não sincronizou", "A ponte Matter está desligada")

    stub_reads
    get path, params: { previa: 1 }
    expect(response.body).to include("Criar 1 grupo", "Sala", "Echo da sala", "Sincronizar agora")
    expect(a_request(:post, /alexa/)).not_to have_been_made
    digest = within(tenant) { Alexa::GroupsSync.new(integration.reload).plan.digest }

    expect { post path, params: { digest: digest } }.to have_enqueued_job(AlexaGroupsSyncJob).with(integration.id, digest, user.id)
    expect(response).to redirect_to(path)
    follow_redirect!
    expect(response.body).to include("Sincronizando")

    patch path, params: { auto: "1" }
    expect(integration.reload.settings["groups_auto"]).to be(true)
    get "/locais/#{site.id}/integracoes"
    expect(response.body).to include(path)
  end

  it "erro de sessão: avisa e manda reconfigurar, sem chamar a Amazon" do
    within(tenant) { integration.error!(Integrations.auth(Alexa::Client::Error.new("Sessão recusada"))) }
    sign_in
    get path, params: { previa: 1 }
    expect(response.body).to include("A conta Alexa está sem sessão", "/conectar")
    expect(a_request(:any, /alexa\.amazon/)).not_to have_been_made
  end

  it "técnico do local não abre nem aplica (só o dono)" do
    tec = create(:user, tenant: tenant, role: "member")
    within(tenant) { SiteMembership.create!(site: site, user: tec, role: "technician") }
    sign_in(tec)
    get path
    expect(response).to have_http_status(:forbidden).or redirect_to(%r{/})
    expect { post path, params: { digest: "x" } }.not_to have_enqueued_job(AlexaGroupsSyncJob)
    expect(integration.reload.settings["groups_running"]).to be_nil
  end

  it "app: a mesma tela pelo AppScreen, com o formulário da automática" do
    get "/api/v1/screen", params: { path: path }, headers: auth_headers(user)
    expect(response).to have_http_status(:ok)
    page = response.parsed_body.dig("data", "page")
    expect(page["title"]).to eq("Grupos da Alexa")
    expect(page.to_json).to include("auto", "Ver prévia")
  end
end
