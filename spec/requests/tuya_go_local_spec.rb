require "rails_helper"

# "Usar a rede local" (issues#416): API e web, selo "Rede local"/"Nuvem" para
# qualquer papel, o IP só para técnico+, ajustes da instalação (só administrador)
# e o anúncio UDP que agora casa também o tuya_cloud. Nada sai para a rede.
RSpec.describe "Tuya na rede local" do # rubocop:disable RSpec/DescribeClass
  include ActiveJob::TestHelper

  let(:owner) { create(:user, role: "owner", name: "Teste Dono") }
  let(:tenant) { owner.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Teste Casa") } }
  let(:integration) { within(tenant) { site.integrations.create!(driver: "tuya", name: "Smart Life", credentials: { "user_code" => "x" }.to_json) } }
  let!(:nuvem) do
    within(tenant) do
      d = create(:device, site: site, name: "Teste Interruptor", driver: "tuya_cloud", integration: integration, external_id: "sw-1", credential: "k" * 16, address: {})
      create(:point, device: d, site: site, name: "Teste Interruptor relé", capability: "onoff", address: { "dps" => "1", "code" => "switch_1" })
      d
    end
  end
  let(:cache) { ActiveSupport::Cache::MemoryStore.new }

  around { |ex| within(tenant) { ex.run } }

  before { allow(Rails).to receive(:cache).and_return(cache) }

  def member(role)
    create(:user, tenant: tenant, role: "member", password: "12345678").tap { |u| create(:site_membership, site: site, user: u, role: role) }
  end

  def login(user) = post("/entrar", params: { email: user.email, password: "12345678" })

  describe "API" do
    it "GET traz connection_mode para qualquer papel; can_go_local e o IP só para técnico+" do
      morador = member("resident")
      get "/api/v1/devices/#{nuvem.id}", headers: auth_headers(morador)
      expect(response.parsed_body["data"]).to include("connection_mode" => "cloud", "can_go_local" => false, "local_search" => nil)
      expect(response.parsed_body["data"]).not_to have_key("driver")

      get "/api/v1/devices/#{nuvem.id}", headers: auth_headers(member("technician"))
      expect(response.parsed_body["data"]).to include("connection_mode" => "cloud", "can_go_local" => true)

      get "/api/v1/sites/#{site.id}/devices", headers: auth_headers(morador) # na lista não lê o cache por aparelho
      expect(response.parsed_body["data"].first).to include("connection_mode" => "cloud")
      expect(response.parsed_body["data"].first).not_to have_key("local_search")

      other = within(tenant) { create(:device, site: site, name: "Teste Virtual", driver: "virtual") }
      get "/api/v1/devices/#{other.id}", headers: auth_headers(morador)
      expect(response.parsed_body["data"]["connection_mode"]).to be_nil
    end

    it "POST go_local: técnico enfileira (202) e o GET mostra procurando; segunda busca = 409" do
      tech = member("technician")
      post "/api/v1/devices/#{nuvem.id}/go_local", headers: auth_headers(tech)
      expect(response).to have_http_status(:accepted)
      expect(response.parsed_body.dig("data", "local_search", "status")).to eq("searching")
      expect(enqueued_jobs.map { |j| j["job_class"] }).to include("GoLocalJob")

      post "/api/v1/devices/#{nuvem.id}/go_local", headers: auth_headers(tech)
      expect(response).to have_http_status(:conflict)

      within(tenant) { GoLocalJob.perform_now([ -1 ], "manual", {}, tenant.id) } # aparelho apagado antes do job: solta a trava
      expect(Tuya::GoLocal.busy?(tenant.id)).to be(false)

      Tuya::GoLocal.store_search(nuvem, "ok", host: "192.168.68.142")
      get "/api/v1/devices/#{nuvem.id}", headers: auth_headers(tech)
      expect(response.parsed_body.dig("data", "local_search")).to include("status" => "ok", "host" => "192.168.68.142")
      get "/api/v1/devices/#{nuvem.id}", headers: auth_headers(member("resident"))
      expect(response.parsed_body.dig("data", "local_search")).to include("status" => "ok")
      expect(response.parsed_body.dig("data", "local_search")).not_to have_key("host")
    end

    it "papel abaixo de técnico = 403; sem papel = 404" do
      post "/api/v1/devices/#{nuvem.id}/go_local", headers: auth_headers(member("resident"))
      expect(response).to have_http_status(:forbidden)
      stranger = create(:user, tenant: tenant, role: "member", password: "12345678")
      post "/api/v1/devices/#{nuvem.id}/go_local", headers: auth_headers(stranger)
      expect(response.status).to be_in([ 403, 404 ])
      expect(enqueued_jobs).to be_empty
    end

    it "aparelho que não é Tuya ou sem local_key = 422" do
      virtual = within(tenant) { create(:device, site: site, name: "Teste Virtual", driver: "virtual") }
      post "/api/v1/devices/#{virtual.id}/go_local", headers: auth_headers(owner)
      expect(response).to have_http_status(:unprocessable_content)
      nuvem.update!(credential: nil)
      post "/api/v1/devices/#{nuvem.id}/go_local", headers: auth_headers(owner)
      expect(response).to have_http_status(:unprocessable_content)
      expect(enqueued_jobs).to be_empty
    end
  end

  describe "POST /api/v1/tuya/announces" do
    def key = { "X-Api-Key" => ServiceApiKey.issue(owner, name: "Teste UDP", scopes: %w[write], site_ids: [ site.id ]).last }

    it "grava o anúncio também no tuya_cloud e põe a promoção na fila (uma por hora); formato da resposta igual" do
      2.times { post("/api/v1/tuya/announces", params: { announces: [ { device_id: "sw-1", ip: "192.168.68.142", version: "3.5" } ] }, headers: key, as: :json) }
      expect(response.parsed_body["data"]).to eq("matched" => 1, "ignored" => 0)
      expect(nuvem.reload.announced_host).to eq("192.168.68.142")
      jobs = enqueued_jobs.select { |j| j["job_class"] == "GoLocalJob" }
      expect(jobs.size).to eq(1)
      expect(jobs.first["arguments"].first).to eq([ nuvem.id ])
    end

    it "com o levar sozinho desligado, grava o IP e não enfileira" do
      Tuya::GoLocal.configure!(tenant, "auto_local" => "0", "listen_on_local" => "1")
      post("/api/v1/tuya/announces", params: { announces: [ { device_id: "sw-1", ip: "192.168.68.142" } ] }, headers: key, as: :json)
      expect(nuvem.reload.announced_host).to eq("192.168.68.142")
      expect(enqueued_jobs).to be_empty
    end
  end

  describe "web" do
    it "técnico: botão, procurando, sucesso com o IP e Não achei na rede" do
      login(member("technician"))
      get "/dispositivos/#{nuvem.id}"
      expect(response.body).to include("Usar a rede local", "Nuvem")
      nuvem.update!(address: { "via" => "hub-1" }) # sub-dispositivo do hub: sem o botão
      get "/dispositivos/#{nuvem.id}"
      expect(response.body).not_to include("Usar a rede local")
      nuvem.update!(address: {})
      post "/dispositivos/#{nuvem.id}/rede-local"
      expect(response).to redirect_to("/dispositivos/#{nuvem.id}")
      follow_redirect!
      expect(response.body).to include("Procurando o aparelho na rede", "ss-reload")
      expect(response.body).not_to include(">Usar a rede local<")

      nuvem.update!(driver: "tuya_local", address: { "host" => "192.168.68.142", "version" => "3.5" })
      Tuya::GoLocal.store_search(nuvem, "ok", host: "192.168.68.142")
      get "/dispositivos/#{nuvem.id}"
      expect(response.body).to include("Rede local", "Agora pela rede local", "192.168.68.142")
      Tuya::GoLocal.store_search(nuvem, "not_found")
      get "/dispositivos/#{nuvem.id}"
      expect(response.body).to include("Não achei na rede")
    end

    it "Configurações → Sistema: administrador muda os dois ajustes; os dois ligados por padrão" do
      login(owner)
      get "/configuracoes/sistema"
      expect(response.body).to include("Tuya na rede local", "Levar para a rede local sozinho", "Ligar o ouvinte ao levar")
      expect(Tuya::GoLocal.settings(tenant)).to eq("auto_local" => true, "listen_on_local" => true)
      patch "/configuracoes/sistema/tuya", params: { auto_local: "1", listen_on_local: "0" }
      expect(Tuya::GoLocal.settings(tenant.reload)).to eq("auto_local" => true, "listen_on_local" => false)
    end

    it "quem não é administrador não muda" do
      tech = member("technician")
      login(tech)
      patch "/configuracoes/sistema/tuya", params: { auto_local: "0", listen_on_local: "0" }
      expect(Tuya::GoLocal.settings(tenant.reload)).to eq("auto_local" => true, "listen_on_local" => true)
    end
  end
end
