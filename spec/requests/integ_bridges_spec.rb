require "rails_helper"

# integ: tela da ponte Matter (o que expor, QR, chave) e a API do serviço.
RSpec.describe "Ponte Matter (integ)" do
  let(:user) { create(:user) }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let!(:light) do
    within(tenant) do
      d = create(:device, site: site, name: "Sala", driver: "virtual")
      create(:point, device: d, site: site, name: "Luz da sala", capability: "onoff", value: false)
    end
  end
  let!(:gate) { within(tenant) { create(:point, device: light.device, site: site, name: "Portão", capability: "gate", risk: "critical", value: "closed") } }
  let(:cache) { ActiveSupport::Cache::MemoryStore.new }

  before { allow(Rails).to receive(:cache).and_return(cache) }

  def sign_in = post("/entrar", params: { email: user.email, password: "12345678" })
  def key(scopes = %w[read command]) = { "X-Api-Key" => within(tenant) { ServiceApiKey.issue(user, name: "Teste ponte", scopes: scopes, site_ids: [ site.id ]).last } }
  def exposures = within(tenant) { BridgeExposure.where(site: site).to_a }

  it "tela: lista o que a ponte entende, expõe com nome, pede confirmação no crítico e gera a chave" do
    sign_in
    get "/locais/#{site.id}/pontes/matter"
    expect(response.body).to include("Ponte Matter", "Luz da sala", "Portão", "Crítico", "Serviço fora do ar", "Gerar chave")

    patch "/locais/#{site.id}/pontes/matter", params: { items: { light.id => { exposed: "1", name: "Luz" }, gate.id => { exposed: "1" } } }
    expect(flash[:alert]).to match(/confirmação/)
    expect(exposures.map(&:point_id)).to eq([ light.id ])
    patch "/locais/#{site.id}/pontes/matter", params: { items: { gate.id => { exposed: "1", confirm: "1" } } }
    expect(exposures.size).to eq(2)
    patch "/locais/#{site.id}/pontes/matter", params: { items: { light.id => { exposed: "0" } } }
    expect(exposures.map(&:point_id)).to eq([ gate.id ])

    post "/locais/#{site.id}/pontes/matter/chave"
    expect(response.body).to match(/svc_[\w-]{20,}/)
    within(tenant) { expect(ServiceApiKey.last).to have_attributes(scopes: %w[read command], site_ids: [ site.id ]) }
  end

  it "serviço: lê os expostos, manda a situação (QR na tela) e o comando; chave só de leitura não comanda" do
    within(tenant) { BridgeExposure.create!(site: site, point: light, bridge: "matter", name: "Luz") }
    headers = key

    get "/api/v1/bridges/matter", headers: headers
    expect(response.parsed_body.dig("data", "devices")).to contain_exactly(include("id" => light.id, "type" => "on_off_light", "name" => "Luz",
                                                                                   "state" => { "onOff" => { "onOff" => false } }))

    put "/api/v1/bridges/matter/status", headers: headers, params: { qr: "MT:Y.K90AFN00KA0648G00", manual: "34970112332", commissioned: false }, as: :json
    expect(response).to have_http_status(:no_content)
    sign_in
    get "/locais/#{site.id}/pontes/matter"
    expect(response.body).to include("Esperando pareamento", "3497-011-2332", "<svg")

    post "/api/v1/bridges/matter/commands", headers: headers, params: { point_id: light.id, attribute: "onOff.onOff", value: true }, as: :json
    expect(response).to have_http_status(:accepted)
    expect(light.reload.value).to be true

    post "/api/v1/bridges/matter/commands", headers: key(%w[read]), params: { point_id: light.id, attribute: "onOff.onOff", value: false }, as: :json
    expect(response).to have_http_status(:forbidden)
    other = within(tenant) { create(:point, device: light.device, site: site, name: "Abajur", capability: "onoff") }
    post "/api/v1/bridges/matter/commands", headers: headers, params: { point_id: other.id, attribute: "onOff.onOff", value: true }, as: :json
    expect(response).to have_http_status(:unprocessable_content) # não exposto
    get "/api/v1/bridges/nada", headers: headers
    expect(response).to have_http_status(:not_found)
  end

  # issues#306: trocar o nome publicado enfileira a renomeação na Alexa; o pedido não espera a Amazon.
  describe "renomear na Alexa (issues#306)" do
    include ActiveJob::TestHelper

    let!(:alexa) do
      within(tenant) do
        site.integrations.create!(driver: "alexa", name: "Alexa", status: "ok", credentials: { "cookies" => { "session-id" => "S1", "csrf" => "C1" } }.to_json)
      end
    end
    let!(:exposure) { within(tenant) { BridgeExposure.create!(site: site, point: light, bridge: "matter", name: "Luz") } }

    def rename_jobs = enqueued_jobs.select { |j| j["job_class"] == "AlexaBridgeRenameJob" }

    it "web: salvar com nome novo enfileira e responde sem chamar a Alexa; nome igual não enfileira" do
      sign_in
      patch "/locais/#{site.id}/pontes/matter", params: { items: { light.id => { exposed: "1", name: "Luz" } } }
      expect(rename_jobs).to be_empty
      patch "/locais/#{site.id}/pontes/matter", params: { items: { light.id => { exposed: "1", name: "Luz principal" } } }
      expect(response).to redirect_to("/locais/#{site.id}/pontes/matter")
      expect(rename_jobs.map { |j| j["arguments"] }).to eq([ [ exposure.id ] ])
      expect(WebMock).not_to have_requested(:any, /amazon/)
      follow_redirect!
      expect(response.body).to include("Atualizando o nome na Alexa")
    end

    it "API: PATCH do nome do ponto sem nome próprio na ponte enfileira e responde sem chamar a Alexa" do
      within(tenant) { exposure.update_columns(name: nil) }
      patch "/api/v1/points/#{light.id}", params: { name: "Luz do teto" }, headers: auth_headers(user)
      expect(response).to have_http_status(:ok)
      expect(rename_jobs.map { |j| j["arguments"] }).to eq([ [ exposure.id ] ])
      expect(WebMock).not_to have_requested(:any, /amazon/)
    end
  end

  describe "sugestões e cópia da skill da Alexa (issues#118)" do
    def page = Nokogiri::HTML(response.body)
    def checked?(point) = page.at_css("#br-#{point.id}").key?("checked")
    def name_field(point) = page.at_css("#brn-#{point.id}")["value"]
    def point(name, **attrs) = within(tenant) { create(:point, device: light.device, site: site, name: name, capability: "onoff", **attrs) }

    it "?sugerir=1 marca os sugeridos sem gravar; o da skill leva selo e aviso e não é marcado" do
      skill = point("Abajur", alexa_exposed: true, alexa_name: "Luz de leitura")
      auto = within(tenant) { create(:point, device: AutomationPoints.device(site), site: site, name: "Luz ao anoitecer", capability: "onoff") }
      sign_in
      get "/locais/#{site.id}/pontes/matter"
      expect(checked?(light)).to be(false)
      expect(response.body).to include("Marcar sugeridos", "Já na Alexa (skill)", "aparece duas vezes na Alexa", "1 ponto será exposto na ponte")
      expect(name_field(skill)).to eq("Luz de leitura")
      expect(name_field(light)).to eq("Luz da sala")

      get "/locais/#{site.id}/pontes/matter", params: { sugerir: "1" }
      expect(checked?(light)).to be(true)
      expect([ checked?(gate), checked?(skill), checked?(auto) ]).to eq([ false, false, false ])
      expect(response.body).to include("1 sugerido marcado")
      expect(exposures).to be_empty
    end

    it "copia da skill com o nome falado, atualiza o que já estava, deixa crítico e repetido de fora e registra" do
      within(tenant) { light.update!(alexa_exposed: true, alexa_name: "Luz principal") }
      abajur = point("Abajur", alexa_exposed: true)
      within(tenant) { gate.update!(alexa_exposed: true, alexa_risk_confirmed: "1") }
      teto = point("Ventilador", alexa_exposed: true, alexa_name: "Teto")
      lampada = point("Lâmpada")
      within(tenant) do
        BridgeExposure.create!(site: site, point: abajur, bridge: "matter", name: "Velho")
        BridgeExposure.create!(site: site, point: lampada, bridge: "matter", name: "teto")
      end
      sign_in
      get "/locais/#{site.id}/pontes/matter"
      expect(response.body).to include("2 pontos serão expostos na ponte")

      post "/locais/#{site.id}/pontes/matter/copiar-da-alexa"
      expect(response).to redirect_to("/locais/#{site.id}/pontes/matter")
      expect(flash[:notice]).to include("2 pontos copiados", "1 crítico (Portão", "1 com nome repetido na ponte (Teto)")
      expect(exposures.to_h { |e| [ e.point_id, e.name ] }).to eq(light.id => "Luz principal", abajur.id => "Abajur", lampada.id => "teto")
      expect(exposures.map(&:point_id)).not_to include(gate.id, teto.id)
      expect(light.reload).to have_attributes(alexa_exposed: true, alexa_name: "Luz principal")
      audit = within(tenant) { AuditEvent.find_by(action: "bridge.copy_from_alexa") }
      expect(audit.details).to include("bridge" => "matter", "copied" => 2, "critical" => 1, "duplicate" => 1)
    end

    it "nome repetido ao salvar aparece no alerta" do
      sign_in
      abajur = point("Abajur")
      patch "/locais/#{site.id}/pontes/matter", params: { items: { light.id => { exposed: "1", name: "Sala" }, abajur.id => { exposed: "1", name: "SALA" } } }
      expect(flash[:alert]).to include("SALA")
      expect(exposures.size).to eq(1)
    end

    it "sem ponto da skill: copiar desabilitado com o porquê; sem pontos: nada dos botões" do
      sign_in
      get "/locais/#{site.id}/pontes/matter"
      btn = page.css("button").find { |b| b.text.include?("Copiar da skill da Alexa") }
      expect(btn).to be_present
      expect(btn.key?("disabled")).to be(true)
      expect(response.body).to include("Nenhum ponto da skill da Alexa que esta ponte entenda")

      within(tenant) { Point.where(site: site).update_all(disabled: true) }
      get "/locais/#{site.id}/pontes/matter"
      expect(response.body).to include("Nenhum ponto que a ponte entende")
      expect(response.body).not_to include("Marcar sugeridos", "Copiar da skill")
    end

    it "quem não é dono do local não vê os botões e é recusado como no salvar" do
      within(tenant) { light.update!(alexa_exposed: true) }
      # Técnico vê o local mas não administra; o morador está no modo cliente e nem abre a tela (issues#126).
      tech = create(:user, tenant: tenant, role: "member")
      within(tenant) { create(:site_membership, site: site, user: tech, role: "technician") }
      post "/entrar", params: { email: tech.email, password: "12345678" }
      get "/locais/#{site.id}/pontes/matter"
      expect(response.body).to include("Luz da sala")
      expect(response.body).not_to include("Marcar sugeridos", "Copiar da skill")

      patch "/locais/#{site.id}/pontes/matter", params: { items: { light.id => { exposed: "1" } } }
      update_status = response.status
      post "/locais/#{site.id}/pontes/matter/copiar-da-alexa"
      expect(response.status).to eq(update_status)
      expect(exposures).to be_empty
      within(tenant) { expect(AuditEvent.where(action: "bridge.copy_from_alexa")).to be_empty }
    end

    it "morador (modo cliente) volta ao Início e não altera a ponte" do
      resident = create(:user, tenant: tenant, role: "member")
      within(tenant) { create(:site_membership, site: site, user: resident, role: "resident") }
      post "/entrar", params: { email: resident.email, password: "12345678" }
      get "/locais/#{site.id}/pontes/matter"
      expect(response).to redirect_to(root_path)
      post "/locais/#{site.id}/pontes/matter/copiar-da-alexa"
      expect(exposures).to be_empty
    end
  end
end
