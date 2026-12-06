require "rails_helper"

# Contato local × nuvem (issues#114) nas telas e na API: a Saúde dos aparelhos
# conta o "sem sinal desde" pelo contato local, a página do aparelho (web e app
# pelo AppScreen) e o DeviceSerializer mostram os dois contatos. Só leitura.
RSpec.describe "Contato local × nuvem (web, app e API)" do # rubocop:disable RSpec/DescribeClass
  let(:user) { create(:user, role: "owner") }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Teste Casa") } }
  let(:local_at) { 7.days.ago }
  let(:cloud_at) { 20.minutes.ago }
  let!(:portao) do
    within(tenant) do
      d = create(:device, site: site, name: "Teste Portão", driver: "tuya_local", status: "offline", external_id: "gate",
                          last_seen_at: local_at, cloud_seen_at: cloud_at, address: { "host" => "192.168.68.102", "version" => "3.3" })
      create(:point, device: d, site: site, name: "Teste Portão relé", capability: "onoff", address: { "dps" => "1" })
      d
    end
  end

  around { |ex| within(tenant) { ex.run } }

  before { post("/entrar", params: { email: user.email, password: "12345678" }) }

  it "a Saúde dos aparelhos mostra o contato local de 7 dias, a nuvem e a causa" do
    get "/saude-aparelhos"
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Teste Portão", "A nuvem ainda vê o aparelho, mas a rede local não", "Último contato local há 7 dias · pela nuvem há 1 h")
    expect(response.body).not_to include("provavelmente queimado")
  end

  it "a página do aparelho mostra os dois contatos; sem nuvem, a linha de sempre" do
    get "/dispositivos/#{portao.id}"
    expect(response.body).to include("Último contato local", I18n.l(local_at, format: :short), "Último contato pela nuvem", I18n.l(cloud_at, format: :short))

    portao.update!(cloud_seen_at: nil)
    get "/dispositivos/#{portao.id}"
    expect(response.body).to include("Último contato")
    expect(response.body).not_to include("Último contato pela nuvem", "Último contato local")
  end

  it "no aparelho sem IP, o contato da nuvem não aparece rotulado como local" do
    portao.update!(address: {}, cloud_seen_at: cloud_at, last_seen_at: cloud_at)
    get "/dispositivos/#{portao.id}"
    expect(response.body).to include("Último contato pela nuvem")
    expect(response.body).not_to include("Último contato local")
  end

  it "o app lê a mesma página pelo AppScreen e a API traz cloud_seen_at" do
    h = auth_headers(user)
    get "/api/v1/screen", params: { path: "/dispositivos/#{portao.id}" }, headers: h
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Último contato pela nuvem")

    get "/api/v1/devices/#{portao.id}", headers: h
    expect(Time.zone.parse(data["cloud_seen_at"])).to be_within(1.second).of(portao.cloud_seen_at)
    expect(data["last_seen_at"]).to be_present
  end
end
