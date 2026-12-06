require "rails_helper"

# issues#140: Saúde → "Câmeras e DVR" (só administradores, como as outras verificações).
RSpec.describe "Saúde: conexões com câmeras e DVR" do
  let(:owner) { create(:user, email: "teste-dono-cam@ex.com") }
  let(:tenant) { owner.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Teste Casa") } }
  let(:base) { "http://go2rtc:1984" }

  around do |ex|
    old = ENV.fetch("GO2RTC_URL", nil)
    ENV["GO2RTC_URL"] = "http://go2rtc:1984"
    ex.run
  ensure
    old ? ENV["GO2RTC_URL"] = old : ENV.delete("GO2RTC_URL")
  end

  before do
    within(tenant) do
      Drivers::Go2rtc.import!(site, [ { "name" => "Teste DVR", "host" => "192.168.0.20", "username" => "admin", "password" => "segredo-dvr",
                                        "streams" => [ { "name" => "Teste Garagem", "path" => "/cam/realmonitor?channel=3&subtype=1" } ] } ])
    end
  end

  def sign_in(u = owner) = post("/entrar", params: { email: u.email, password: "12345678" })

  it "o administrador vê as conexões por aparelho; membro não vê (404)" do
    garagem = within(tenant) { Point.find_by!(name: "Teste Garagem") }
    stub_request(:get, "#{base}/api/streams").to_return(body: {
      garagem.id => { "producers" => [ { "id" => 2, "format_name" => "rtsp", "remote_addr" => "192.168.0.20:554", "url" => "rtsp://admin:segredo-dvr@192.168.0.20/x" } ],
                      "consumers" => [ { "id" => 1, "format_name" => "webrtc/json", "user_agent" => "MA-Live", "remote_addr" => "172.18.0.5:1" } ] }
    }.to_json)
    sign_in
    get "/configuracoes/saude"
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Câmeras e DVR", "Conexões abertas agora", "1 com câmera ou DVR · 0 sem consumidor",
                                     "Teste DVR", "1 aberta(s): 1 pessoa(s) ao vivo")
    expect(response.body).not_to include("segredo-dvr", "192.168.0.20", "172.18.0.5")

    member = create(:user, tenant: tenant, role: "member", email: "teste-morador-cam@ex.com")
    within(tenant) { create(:site_membership, site: site, user: member, role: "resident") }
    modo_completo!(member)
    sign_in(member)
    get "/configuracoes/saude"
    expect(response).to have_http_status(:not_found)
  end

  it "go2rtc fora do ar vira item de erro curto sem quebrar a Saúde" do
    stub_request(:get, "#{base}/api/streams").to_raise(Errno::ECONNREFUSED)
    sign_in
    get "/configuracoes/saude"
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Câmeras e DVR", "go2rtc", "Fora do ar: sem leitura das conexões", "Integrações")
  end
end
