require "rails_helper"

# issues#122: o botão do aviso de aparelho novo adota ou ignora sem abrir a
# tela, pelo service worker (token) e pela API do app; nunca aciona o aparelho.
RSpec.describe "Aviso de aparelho novo com adotar e ignorar" do
  let(:owner) { create(:user, name: "Dona") }
  let(:tenant) { owner.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let!(:sala) { within(tenant) { create(:area, site: site, name: "Sala") } }
  let(:inventory) do
    [ entry("b2", "name" => "Pisca"), entry("c3", "name" => "Luz"), entry("d4", "name" => "Tomada"), entry("p1", "name" => "Portão", "category" => "Portão") ]
  end
  let!(:integration) do
    within(tenant) { site.integrations.create!(driver: "tuya", name: "Smart Life", status: "ok", credentials: "{}", inventory: inventory.to_json) }
  end

  before { allow(Integrations::TuyaPlugin).to receive(:refresh) }

  def entry(id, **extra)
    { "id" => id, "kind" => "tuya_local", "name" => "Aparelho #{id}", "secret" => "key-#{id}", "address" => {},
      "points" => [ { "name" => "Liga/desliga", "capability" => "onoff", "address" => { "dps" => "1" } } ] }.merge(extra)
  end

  def member(role)
    user = create(:user, tenant: tenant, role: "member")
    within(tenant) { create(:site_membership, site: site, user: user, role: role) }
    user
  end

  def notice(entries, user: nil)
    within(tenant) do
      Integrations::NewDevices.notify(integration, entries)
      n = Notification.where(user_id: nil).order(:created_at).last
      n.update!(user: user) if user
      n
    end
  end

  def press(n, action_id, user = owner)
    post "/push/resposta", params: { token: within(tenant) { n.action_token(user) }, action_id: action_id }, as: :json
  end

  def sign_in_web(u) = post("/entrar", params: { email: u.email, password: "12345678" })

  def devices = within(tenant) { site.devices.where(integration_id: integration.id).to_a }

  it "Adicionar pelo push adota na área sugerida, avisa quem tocou e não manda comando" do
    n = notice([ inventory.first.merge("room" => "Sala") ])
    expect do
      press(n, "adotar")
    end.not_to(change { within(tenant) { Command.count } })
    expect(response).to have_http_status(:no_content)
    expect(devices.sole).to have_attributes(external_id: "b2", area_id: sala.id, name: "Pisca")
    confirm = within(tenant) { Notification.where(user: owner).sole }
    expect(confirm.title).to eq("Pisca adicionado em Sala")
    expect(within(tenant) { n.reload.response }).to include("action" => "adotar")
  end

  it "Adicionar pela API do app; área que sumiu vira sem cômodo" do
    n = notice([ inventory.first.merge("room" => "Sala") ])
    within(tenant) { sala.destroy! }
    expect do
      post "/api/v1/notifications/#{n.id}/respond", params: { action_id: "adotar" }, headers: auth_headers(owner)
    end.not_to(change { within(tenant) { Command.count } })
    expect(response).to have_http_status(:ok)
    expect(devices.sole.area_id).to be_nil
    expect(within(tenant) { Notification.where(user: owner).sole.title }).to eq("Pisca adicionado sem cômodo")
  end

  it "o app e o push só recebem id e título dos botões (e o confirm nulo, sem ponto: minha-automacao-app#40)" do
    n = notice([ inventory.first ])
    get "/api/v1/notifications", headers: auth_headers(owner)
    expect(data.first["actions"]).to eq([ { "id" => "adotar", "title" => "Adicionar sem cômodo", "confirm" => nil, "confirm_title" => nil },
                                          { "id" => "ignorar", "title" => "Ignorar", "confirm" => nil, "confirm_title" => nil } ])
    payload = within(tenant) { Push::Message.new(n, owner).to_h }
    expect(payload["actions"]).to eq([ { "action" => "adotar", "title" => "Adicionar sem cômodo" }, { "action" => "ignorar", "title" => "Ignorar" } ])
    expect(payload.dig("data", "url")).to eq("/integracoes/#{integration.id}/encontrados")
  end

  it "sem papel de gerenciar o local: responde e nada é criado nem ignorado" do
    viewer = member("viewer")
    n = notice([ inventory.first ], user: viewer)
    press(n, "adotar", viewer)
    expect(response).to have_http_status(:no_content)
    expect(devices).to be_empty

    n2 = within(tenant) { Notification.create!(kind: "integracao", title: "x", user: viewer, data: { "actions" => n.data["actions"] }) }
    press(n2, "ignorar", viewer)
    expect(within(tenant) { integration.reload.ignored_ids }).to eq([])
  end

  it "já adotado (pela tela ou outro aviso) não duplica" do
    n = notice([ inventory.first ])
    within(tenant) { Integrations.adopt!(integration, "b2" => "") }
    press(n, "adotar")
    expect(devices.size).to eq(1)
    expect(within(tenant) { Notification.where(user: owner).sole.title }).to eq("Pisca já estava no local")
  end

  it "Ignorar tira dos pendentes, mostra o selo nos encontrados e adotar tira o selo" do
    n = notice([ inventory.first ])
    press(n, "ignorar")
    expect(response).to have_http_status(:no_content)
    within(tenant) do
      expect(integration.reload.ignored_ids).to eq([ "b2" ])
      expect(Integrations.pending(integration).map { |e| e["id"] }).not_to include("b2")
    end
    sign_in_web(owner)
    get "/integracoes/#{integration.id}/encontrados"
    expect(response.body).to include("Ignorado", "Ignorado não avisa de novo")
    post "/integracoes/#{integration.id}/adicionar", params: { pick: [ "b2" ] }
    expect(within(tenant) { integration.reload.ignored_ids }).to eq([])
  end

  it "crítico: sem botão de adotar e action forjada não cria nada" do
    n = notice([ inventory.last ])
    expect(n.actions.map { |a| a["id"] }).to eq([ "ignorar" ])
    forged = within(tenant) do
      Notification.create!(kind: "integracao", title: "x", data: { "actions" => [
        { "id" => "adotar", "title" => "Adicionar", "adopt" => { "integration_id" => integration.id, "entry_ids" => [ "p1" ], "picks" => { "p1" => "" } } }
      ] })
    end
    press(forged, "adotar")
    expect(devices).to be_empty
  end

  it "Adicionar todos pula o crítico e diz quantos ficaram para revisar; Ignorar todos" do
    big = inventory + [ entry("e5", "name" => "Lâmpada") ]
    within(tenant) { integration.update!(inventory: big.to_json) }
    n = notice(big)
    expect do
      post "/api/v1/notifications/#{n.id}/respond", params: { action_id: "adotar" }, headers: auth_headers(owner)
    end.not_to(change { within(tenant) { Command.count } })
    expect(devices.map(&:external_id)).to contain_exactly("b2", "c3", "d4", "e5")
    confirm = within(tenant) { Notification.where(user: owner).sole }
    expect(confirm).to have_attributes(title: "4 dispositivos adicionados", body: "1 ficou para revisar na tela de encontrados.")

    within(tenant) { Notification.where(user: owner).delete_all }
    n2 = within(tenant) { Notification.create!(kind: "integracao", title: "x", data: { "actions" => n.data["actions"] }) }
    press(n2, "ignorar")
    expect(within(tenant) { integration.reload.ignored_ids }).to contain_exactly("b2", "c3", "d4", "p1", "e5")
    expect(within(tenant) { Integrations.pending(integration) }).to eq([])
  end

  it "erro no gancho não desfaz a resposta" do
    n = notice([ inventory.first ])
    allow(Integrations::NewDevices).to receive(:respond).and_raise(StandardError, "falhou")
    press(n, "adotar")
    expect(response).to have_http_status(:no_content)
    expect(within(tenant) { n.reload.responded_at }).to be_present
  end
end
