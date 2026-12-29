require "rails_helper"

# Relatório de aparelhos sem sinal (issues#115) na web, no app (AppScreen) e o
# endpoint do anúncio UDP (bin/tuya-udp-watch). Só leitura: nada é comandado.
RSpec.describe "Relatório de aparelhos sem sinal" do # rubocop:disable RSpec/DescribeClass
  let(:owner) { create(:user, role: "owner", name: "Teste Dono") }
  let(:tenant) { owner.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Teste Casa") } }
  let!(:portao) do
    within(tenant) do
      d = create(:device, site: site, name: "Teste Portão", driver: "tuya_local", status: "offline", external_id: "gate-1",
                          last_seen_at: 3.hours.ago, address: { "host" => "192.168.68.102", "version" => "3.3" })
      create(:point, device: d, site: site, name: "Teste Portão relé", capability: "gate", address: { "dps" => "1" })
      d
    end
  end

  around { |ex| within(tenant) { ex.run } }

  def login(user) = post("/entrar", params: { email: user.email, password: "12345678" })

  def member(role)
    create(:user, tenant: tenant, role: "member", password: "12345678").tap { |u| create(:site_membership, site: site, user: u, role: role) }
  end

  describe "página web" do
    it "o técnico vê crítico, desde quando, causa, o que tentou e o que precisa dele; o IP aparece" do
      DeviceRepair.create!(device: portao, site: site, day: SignalReport.local(tenant, Time.current).to_date,
                           steps: [ { "step" => "reconnect", "result" => "failed" }, { "step" => "apply_ip", "result" => "ok", "detail" => "192.168.68.9 → 192.168.68.102" } ])
      login(member("technician"))
      get "/saude-aparelhos/relatorio"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Teste Portão", "Portão, fechadura e sirene", "Crítico", "Novo", "Sem sinal desde",
                                       "Reconectar: não respondeu", "192.168.68.9 → 192.168.68.102", "Confira a tomada e o Wi-Fi do aparelho")
    end

    it "estado vazio e rotina que ainda não rodou hoje" do
      portao.update!(status: "online")
      login(owner)
      get "/saude-aparelhos/relatorio"
      expect(response.body).to include("Tudo em dia", "A rotina de hoje ainda não rodou")
      expect(response.body).to include('data-signal-report="empty"')
    end

    it "reparado hoje aparece à parte; a Saúde dos aparelhos leva ao relatório" do
      portao.update!(status: "online", last_seen_at: 1.minute.ago)
      DeviceRepair.create!(device: portao, site: site, day: SignalReport.local(tenant, Time.current).to_date, recovered: true,
                           steps: [ { "step" => "reconnect", "result" => "ok" } ])
      login(owner)
      get "/saude-aparelhos/relatorio"
      expect(response.body).to include("Reparados hoje", "Voltou", "Reconectou")
      get "/saude-aparelhos"
      expect(response.body).to include("/saude-aparelhos/relatorio")
    end

    it "membro sem papel técnico não vê (nem o IP)" do
      login(member("resident"))
      get "/saude-aparelhos/relatorio"
      expect(response).to redirect_to("/") # issues#126: morador está no modo cliente (a tela é do técnico)
      follow_redirect!
      expect(response.body).not_to include("192.168.68.102")
    end

    it "IP escondido para quem não cadastra, mesmo no texto do que foi tentado" do
      DeviceRepair.create!(device: portao, site: site, day: SignalReport.local(tenant, Time.current).to_date,
                           steps: [ { "step" => "apply_ip", "result" => "ok", "detail" => "192.168.68.9 → 192.168.68.102" } ])
      allow(Sensitive).to receive(:reveal?).and_return(false)
      login(owner)
      get "/saude-aparelhos/relatorio"
      expect(response.body).to include("Teste Portão")
      expect(response.body).not_to include("192.168.68.9")
    end
  end

  it "abre no app pelo AppScreen" do
    get "/api/v1/screen", params: { path: "/saude-aparelhos/relatorio" }, headers: auth_headers(owner)
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig("data", "page").to_json).to include("Teste Portão", "Portão, fechadura e sirene")
  end

  describe "POST /api/v1/tuya/announces" do
    let(:other) { within(tenant) { create(:site, name: "Teste Loja") } }

    def key(scopes, sites = [ site.id ]) = { "X-Api-Key" => within(tenant) { ServiceApiKey.issue(owner, name: "Teste UDP", scopes: scopes, site_ids: sites).last } }
    def announce(headers, list) = post("/api/v1/tuya/announces", params: { announces: list }, headers: headers, as: :json)

    it "grava o IP visto e quando, sem trocar o endereço; device_id desconhecido é ignorado" do
      announce(key(%w[write]), [ { device_id: "gate-1", ip: "192.168.68.77", version: "3.3" }, { device_id: "nao-existe", ip: "192.168.68.5" } ])
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["data"]).to eq("matched" => 1, "ignored" => 1)
      expect(portao.reload).to have_attributes(announced_host: "192.168.68.77", announced_at: be_within(5.seconds).of(Time.current))
      expect(portao.address["host"]).to eq("192.168.68.102")
      expect(Device.count).to eq(1)
      expect(Diagnostics::Fixes::ApplyIp.candidate(portao)).to eq([ "192.168.68.77", "udp" ])
    end

    it "chave sem write = 403" do
      announce(key(%w[read command]), [ { device_id: "gate-1", ip: "192.168.68.77" } ])
      expect(response).to have_http_status(:forbidden)
      expect(portao.reload.announced_host).to be_nil
    end

    it "local fora da chave não casa; só driver tuya_local ou tuya_cloud (issues#416)" do
      announce(key(%w[write], [ other.id ]), [ { device_id: "gate-1", ip: "192.168.68.77" } ])
      expect(response.parsed_body["data"]).to eq("matched" => 0, "ignored" => 1)
      portao.update_columns(driver: "virtual")
      announce(key(%w[write]), [ { device_id: "gate-1", ip: "192.168.68.77" } ])
      expect(portao.reload.announced_host).to be_nil
    end
  end
end
