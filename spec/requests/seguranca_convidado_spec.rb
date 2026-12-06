require "rails_helper"

# Revisão de segurança, parte 3 (docs/seguranca.md, item 3.7): link de convidado `/convidado/:token`.
# Vence, revoga, mostra e comanda só o que o link liberou e nunca o crítico, nem forjando o ponto.
# Cada `it` é um item G1…G5. Os pontos são virtuais.
RSpec.describe "Segurança: link de convidado" do
  let(:owner) { create(:user) }
  let(:tenant) { owner.tenant }
  let!(:casa) { within(tenant) { create(:site, name: "Casa") } }
  let!(:loja) { within(tenant) { create(:site, name: "Loja") } }
  let!(:device) { within(tenant) { create(:device, site: casa, driver: "virtual") } }
  let!(:luz) { within(tenant) { create(:point, device: device, name: "Luz liberada", value: false, writable: true) } }
  let!(:abajur) { within(tenant) { create(:point, device: device, name: "Abajur fora do link", value: false, writable: true) } }
  let!(:fechadura) { within(tenant) { create(:point, device: device, name: "Fechadura sensível", value: false, writable: true, risk: "sensitive") } }
  let!(:portao) { within(tenant) { create(:point, device: device, name: "Portão crítico", value: false, writable: true, risk: "critical") } }
  let!(:vitrine) { within(tenant) { create(:point, device: create(:device, site: loja, driver: "virtual"), name: "Vitrine da loja", value: false, writable: true) } }

  def tile(point, guest: true) = { "id" => "t-#{point.id.first(8)}", "type" => "tile", "bind" => point.id, "guest" => guest }

  def dashboard(site, widgets)
    defn = { "schema_version" => 1, "views" => [ { "id" => "v", "path" => "inicio", "title" => "Início", "sections" => [ { "id" => "s", "widgets" => widgets } ] } ] }
    within(tenant) { site.dashboards.create!(name: "Painel #{SecureRandom.hex(2)}", kind: "custom", definition: defn).tap { |d| d.publish!(defn, author: owner) } }
  end

  def link(site: casa, role: "guest", hours: 2, widgets: [ tile(luz), tile(fechadura), tile(portao), tile(abajur, guest: false) ])
    within(tenant) { GuestLink.generate!(site: site, dashboard: dashboard(site, widgets), name: "Babá", role: role, hours: hours, created_by: owner) }
  end

  def command(token, point, cmd = "toggle", **extra) = post("/convidado/#{token}/comando", params: { point_id: point.id, command: cmd, **extra })
  def values = within(tenant) { [ luz, abajur, fechadura, portao, vitrine ].map { |p| p.reload.value } }

  it "G1 vencido ou revogado dá 404, na página e no comando" do
    record, token = link(hours: 2)
    get "/convidado/#{token}"
    expect(response).to have_http_status(:ok)

    travel 2.hours + 1.minute do
      get "/convidado/#{token}"
      expect(response).to have_http_status(:not_found)
      command(token, luz)
      expect(response).to have_http_status(:not_found)
    end

    within(tenant) { record.revoke! }
    get "/convidado/#{token}"
    expect(response).to have_http_status(:not_found)
    command(token, luz)
    expect(response).to have_http_status(:not_found)
    get "/convidado/#{token.reverse}"
    expect(response).to have_http_status(:not_found)
    expect(values).to eq([ false, false, false, false, false ])
  end

  it "G2 mostra só os widgets marcados; nunca crítico nem sensível pelo papel do link" do
    _r, token = link
    get "/convidado/#{token}"
    expect(response.body).to include("Luz liberada")
    expect(response.body).not_to include("Abajur fora do link", "Vitrine da loja")

    command(token, abajur) # existe no painel, mas sem guest: true
    expect(response).to have_http_status(:not_found)
    command(token, fechadura)
    command(token, portao)
    expect(values).to eq([ false, false, false, false, false ])
    command(token, luz)
    expect(values.first).to be(true)
  end

  it "G3 forjar point_id, comando ou valor no POST não passa" do
    _r, token = link
    command(token, vitrine) # ponto de outro local
    expect(response).to have_http_status(:not_found)
    post "/convidado/#{token}/comando", params: { point_id: SecureRandom.uuid, command: "on" }
    expect(response).to have_http_status(:not_found)
    command(token, luz, "set", value: "true") # só comando simples, sem valor
    command(token, luz, "destroy")
    post "/convidado/#{token}/comando", params: { point_id: [ luz.id, portao.id ], command: "on" }
    expect(values).to eq([ false, false, false, false, false ])

    # Mesmo que o dono marque o crítico no link de um papel maior, o controlador barra de novo.
    record, token2 = link(widgets: [ tile(portao) ])
    within(tenant) { record.update_column(:role, "owner") } # rubocop:disable Rails/SkipsModelValidations
    command(token2, portao, "on")
    expect(values[3]).to be(false)
  end

  it "G4 cada comando vira AuditEvent do link; link de um local não alcança outro" do
    record, token = link
    command(token, luz)
    events = within(tenant) { AuditEvent.where(auditable_type: "GuestLink", auditable_id: record.id, action: "command") }
    expect(events.count).to eq(1)
    expect(events.first.details).to include("point_id" => luz.id, "command" => "toggle")

    _r, token_loja = link(site: loja, widgets: [ tile(vitrine) ])
    command(token_loja, luz)
    expect(response).to have_http_status(:not_found)
    get "/convidado/#{token_loja}"
    expect(response.body).to include("Vitrine da loja").and(satisfy { |b| !b.include?("Luz liberada") })
    expect { link(site: loja, widgets: [ tile(luz) ]) }.not_to raise_error # o painel da loja pode citar a luz da casa...
    _r, token_misto = link(site: loja, widgets: [ tile(luz) ])
    command(token_misto, luz)
    expect(values.first).to be(true) # ...mas continua só o toggle de antes
    expect(response).to have_http_status(:not_found)
    expect { within(tenant) { GuestLink.generate!(site: loja, dashboard: dashboard(casa, [ tile(luz) ]), name: "X", role: "guest", hours: 2, created_by: owner) } }
      .to raise_error(ActiveRecord::RecordInvalid) # painel de outro local
  end

  it "G5 modo leitor não comanda" do
    _r, token = link(role: "viewer")
    get "/convidado/#{token}"
    expect(response.body).to include("Luz liberada")
    command(token, luz)
    expect(values).to eq([ false, false, false, false, false ])
  end
end
