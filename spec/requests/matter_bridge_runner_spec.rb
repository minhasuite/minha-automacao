require "rails_helper"
require Rails.root.join("supervisor/server").to_s

# Ponte Matter pronta para cliente (issues#117): ligar/desligar pela aba Matter (supervisor com
# Docker falso), chave emitida sozinha e nunca exposta, Saúde, relatório do integrador e o QR no app.
RSpec.describe "Ponte Matter: ligar pela tela" do
  let(:owner) { create(:user, email: "teste.dono@ex.com") }
  let(:tenant) { owner.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let(:base) { "http://supervisor:8099" }
  let(:cache) { ActiveSupport::Cache::MemoryStore.new }
  let(:path) { "/locais/#{site.id}/pontes/matter" }

  before { allow(Rails).to receive(:cache).and_return(cache) }

  def within(t, &) = ActsAsTenant.with_tenant(t, &)
  def sign_in(u = owner) = post("/entrar", params: { email: u.email, password: "12345678" })

  def with_env(vars)
    old = vars.keys.to_h { |k| [ k, ENV[k] ] }
    vars.each { |k, v| ENV[k] = v }
    yield
  ensure
    old.each { |k, v| ENV[k] = v }
  end

  def live(data) = stub_request(:get, "#{base}/system/matter-bridge").to_return(body: { data: data }.to_json)
  def keys = within(tenant) { ServiceApiKey.where(name: "Ponte Matter (automática)").to_a }

  describe "na web, com o supervisor" do
    around { |ex| with_env("SUPERVISOR_URL" => base, "SUPERVISOR_TOKEN" => "x" * 40) { ex.run } }

    before { sign_in }

    it "ligar emite a chave (todos os locais), passa ao supervisor e nunca a mostra; desligar revoga" do
      other = within(tenant) { create(:site, name: "Loja") }
      live(manual: false, state: nil)
      get path
      expect(response.body).to include("Desligada", "Ligar a ponte", "Como parear", "Alexa (Echo)", "Google Home Developer Console",
                                       "Apple Casa", "Não achou?", "Cenas e scripts não passam", "Modo avançado (instalação manual)")

      sent = nil
      on = stub_request(:post, "#{base}/system/matter-bridge").with { |r| sent = JSON.parse(r.body)["key"] }.to_return(body: { data: { state: "running" } }.to_json)
      post "/locais/#{site.id}/pontes/matter/servico"
      expect(on).to have_been_requested
      expect(sent).to match(/\Asvc_/)
      expect(flash[:notice]).to eq("Ponte ligando. O QR aparece aqui em alguns segundos.")
      expect(flash.to_h.values.join).not_to include(sent)
      key = keys.sole
      expect(key).to have_attributes(scopes: %w[read command], revoked_at: nil)
      expect(key.site_ids).to contain_exactly(site.id, other.id)
      expect(ServiceApiKey.find_by_token(sent)).to eq(key)
      audit = AuditEvent.where(action: "matter_bridge.on").sole
      expect(audit.details.to_json).not_to include(sent)
      expect(tenant.reload.settings["matter_bridge"]).to include("enabled" => true, "key_id" => key.id)

      follow_redirect!
      expect(response.body).not_to include(sent)

      # Local novo com a ponte ligada entra na chave, mesmo com um local da chave já apagado.
      within(tenant) { other.destroy! }
      novo = within(tenant) { create(:site, name: "Sítio") }
      expect(key.reload.site_ids).to contain_exactly(site.id, novo.id)

      # Ligando (sem situação ainda) → recarrega sozinha; com a situação → ligada.
      live(manual: false, state: "running")
      get path
      expect(response.body).to include("Ligando", "ss-reload")
      Bridges.report_status!(Bridges::MatterBridge, tenant, { qr: "MT:Y.K90AFN00KA0648G00", manual: "34970112332", commissioned: false })
      get path
      expect(response.body).to include("Ligada", "Desligar a ponte", 'data-qr="MT:Y.K90AFN00KA0648G00"', "3497-011-2332")
      expect(response.body).not_to include(sent)

      off = stub_request(:delete, "#{base}/system/matter-bridge").to_return(body: { data: {} }.to_json)
      delete "/locais/#{site.id}/pontes/matter/servico"
      expect(off).to have_been_requested
      expect(flash[:notice]).to include("revogada")
      expect(key.reload.revoked_at).to be_present
      expect(ServiceApiKey.find_by_token(sent)).to be_nil
      expect(AuditEvent.where(action: "matter_bridge.off").count).to eq(1)
      expect(tenant.reload.settings.dig("matter_bridge", "enabled")).to be(false)
      expect(Bridges.status(Bridges::MatterBridge, tenant)).to be_nil
      live(manual: false, state: nil)
      get path
      expect(response.body).not_to include("data-qr=", "3497-011-2332")
    end

    it "religar troca a chave só depois do supervisor confirmar" do
      stub_request(:post, "#{base}/system/matter-bridge").to_return(body: { data: { state: "running" } }.to_json)
      post "/locais/#{site.id}/pontes/matter/servico"
      first = keys.sole
      stub_request(:post, "#{base}/system/matter-bridge").to_return(status: 503, body: { error: "fora do ar" }.to_json)
      post "/locais/#{site.id}/pontes/matter/servico"
      expect(first.reload.revoked_at).to be_nil
      expect(tenant.reload.settings.dig("matter_bridge", "key_id")).to eq(first.id)
      stub_request(:post, "#{base}/system/matter-bridge").to_return(body: { data: { state: "running" } }.to_json)
      post "/locais/#{site.id}/pontes/matter/servico"
      expect(first.reload.revoked_at).to be_present
      expect(keys.count { |k| k.revoked_at.nil? }).to eq(1)
    end

    it "desligar e religar revogam a chave mesmo com um local dela já apagado" do
      other = within(tenant) { create(:site, name: "Loja") }
      stub_request(:post, "#{base}/system/matter-bridge").to_return(body: { data: { state: "running" } }.to_json)
      post "/locais/#{site.id}/pontes/matter/servico"
      first = keys.sole
      within(tenant) { other.destroy! }
      post "/locais/#{site.id}/pontes/matter/servico"
      expect(first.reload.revoked_at).to be_present
      second = keys.find { |k| k.revoked_at.nil? }
      stub_request(:delete, "#{base}/system/matter-bridge").to_return(body: { data: {} }.to_json)
      delete "/locais/#{site.id}/pontes/matter/servico"
      expect(flash[:notice]).to include("revogada")
      expect(second.reload.revoked_at).to be_present
      expect(tenant.reload.settings.dig("matter_bridge", "enabled")).to be(false)
    end

    it "falha do supervisor revoga a chave recém-emitida e mostra o erro" do
      stub_request(:post, "#{base}/system/matter-bridge").to_return(status: 409, body: { error: "A ponte Matter já está ligada à mão no servidor (docker compose)." }.to_json)
      post "/locais/#{site.id}/pontes/matter/servico"
      expect(flash[:alert]).to include("ligada à mão")
      expect(keys.sole.revoked_at).to be_present
      expect(AuditEvent.where(action: "matter_bridge.on")).to be_empty
    end

    it "ligada à mão (compose) aparece assim e sem botão" do
      live(manual: true, state: nil)
      get path
      expect(response.body).to include("Ligada à mão")
      expect(response.body).not_to include("Ligar a ponte", "Desligar a ponte")
    end

    it "só o dono liga ou desliga" do
      admin = create(:user, tenant: tenant, role: "admin", email: "teste.admin@ex.com")
      reset!
      sign_in(admin)
      live(manual: false, state: nil)
      get path
      expect(response.body).to include("Só o dono da instalação liga ou desliga a ponte.")
      expect(response.body).not_to include("Ligar a ponte")
      post "/locais/#{site.id}/pontes/matter/servico"
      expect(flash[:alert]).to eq("Só o dono pode fazer isso.")
      expect(keys).to be_empty
    end
  end

  it "sem supervisor (VPS de demonstração) os botões não aparecem" do
    with_env("SUPERVISOR_URL" => nil, "SUPERVISOR_TOKEN" => nil) do
      sign_in
      get path
      expect(response.body).to include("Ligar pela tela só funciona no servidor da casa")
      expect(response.body).not_to include("Ligar a ponte")
      post "/locais/#{site.id}/pontes/matter/servico"
      expect(flash[:alert]).to include("supervisor")
      expect(keys).to be_empty
    end
  end

  it "a lista marca quem aceita cada tipo e o portão só entra como crítico" do
    within(tenant) do
      d = create(:device, site: site, name: "Sala", driver: "virtual")
      create(:point, device: d, site: site, name: "Umidade da sala", capability: "measure", device_class: "humidity", unit: "%")
      create(:point, device: d, site: site, name: "Portão", capability: "gate", risk: "critical", value: "closed")
    end
    sign_in
    get path
    expect(response.body).to include("Umidade · Apple · Alexa e Google a confirmar", "Fechadura · Alexa, Google e Apple", "Alexa: a confirmar",
                                     "O portão aparece como Fechadura")
    expect(Bridges::MatterBridge::TYPES.values).to all(include(:ecosystems))
  end

  describe "Saúde" do
    def items = Health.run(tenant, only: "bridges").sole.items

    it "sem ponte ligada nem nada exposto, nenhum item; ligada: fora do ar, aguardando ou pareada" do
      expect(items).to be_empty
      tenant.update!(settings: tenant.settings.merge("matter_bridge" => { "enabled" => true }))
      expect(items.sole).to have_attributes(key: "matter", status: "error", title: "Ponte Matter")
      expect(items.sole.detail).to include("Fora do ar")
      Bridges.report_status!(Bridges::MatterBridge, tenant, { commissioned: false })
      expect(items.sole).to have_attributes(status: "warn", detail: "Aguardando pareamento")
      Bridges.report_status!(Bridges::MatterBridge, tenant, { commissioned: true, fabrics: 2 })
      expect(items.sole).to have_attributes(status: "ok", detail: "Pareada com 2 controladores")
      Bridges.report_status!(Bridges::MatterBridge, tenant, { commissioned: true, fabrics: 1 })
      expect(items.sole.detail).to eq("Pareada com 1 controlador")
    end

    it "ponte ligada à mão com algo exposto também entra; o relatório do integrador leva a chave nova" do
      within(tenant) do
        d = create(:device, site: site, name: "Sala", driver: "virtual")
        p = create(:point, device: d, site: site, name: "Luz", capability: "onoff")
        BridgeExposure.create!(site: site, point: p, bridge: "matter")
      end
      expect(items.map(&:status)).to eq([ "error" ])
      expect(Integrator::Report.health([ tenant ])["bridges"]).to eq("status" => "error", "problems" => 1)
      expect(Integrator::Report::SCHEMA).to eq(2) # a chave nova não muda o schema (o 2 é o bloco update, issues#144)
    end
  end

  it "app: a aba vira bloco qr (conteúdo e nome), e o código com copiar vira code" do
    Bridges.report_status!(Bridges::MatterBridge, tenant, { qr: "MT:Y.K90AFN00KA0648G00", manual: "34970112332", commissioned: false })
    sign_in
    get path
    blocks = AppScreen::Transcoder.call(response.body, path: path)[:blocks]
    flat = ->(bs) { bs.flat_map { |b| [ b, *flat.(Array(b[:c])) ] } }
    all = flat.(blocks)
    expect(all).to include(a_hash_including(t: "qr", s: "MT:Y.K90AFN00KA0648G00", label: "QR code de pareamento Matter"))
    expect(all).to include(a_hash_including(t: "code", s: "3497-011-2332"))
    expect(all).to include(a_hash_including(t: "details", summary: "Alexa (Echo)"))
  end
end

RSpec.describe "Supervisor: ponte Matter" do
  let(:token) { "t" * 40 }
  let(:docker) { FakeDocker.new }
  let(:app) { Supervisor::App.new(docker: docker, token: token, network: "ma-apps", project: "minha-automacao", env: { "WEB_PORT" => "8080", "RELEASE_TAG" => "v1.4.0-beta.2" }) }
  let(:key) { "svc_#{'a' * 43}" }
  let(:logs) { [] }

  def req(method, path, body = nil)
    status, _h, out = app.call(Rack::MockRequest.env_for(path, method: method, input: body&.to_json, "HTTP_AUTHORIZATION" => "Bearer #{token}"))
    [ status, JSON.parse(out.join) ]
  end

  before do
    allow(Supervisor).to receive(:log) { |m| logs << m }
  end

  it "sobe fora do compose com rede do host, o volume do perfil, teto de memória e a chave só no Env" do
    expect(req("GET", "/system/matter-bridge").last["data"]).to include("manual" => false, "state" => nil)
    expect(req("POST", "/system/matter-bridge", { key: "curta" }).first).to eq(422)

    status, body = req("POST", "/system/matter-bridge", { key: key })
    expect(status).to eq(200)
    expect(body["data"]).to include("state" => "running", "image" => "ghcr.io/minhasuite/minha-automacao-matter-bridge:v1.4.0-beta.2")
    expect(body.to_json).not_to include(key)
    expect(docker.pulled).to include("ghcr.io/minhasuite/minha-automacao-matter-bridge:v1.4.0-beta.2")
    _, path, create, query = docker.calls.find { |c| c[1] == "/containers/create" }
    expect(path).to eq("/containers/create")
    expect(query).to eq(name: "minha-automacao-matter-bridge")
    expect(create["Labels"]).to eq("minha-automacao.matter-bridge" => "1")
    expect(create["Env"]).to contain_exactly("MA_URL=http://127.0.0.1:8080", "MA_API_KEY=#{key}")
    hc = create["HostConfig"]
    expect(hc).to include("NetworkMode" => "host", "Binds" => [ "minha-automacao_matter-bridge-data:/data" ],
                          "RestartPolicy" => { "Name" => "unless-stopped" }, "Memory" => 192 * 1_048_576, "MemorySwap" => 192 * 1_048_576)
    expect(docker.calls).to include([ :post, "/volumes/create", a_hash_including(Name: "minha-automacao_matter-bridge-data"), {} ])
    expect(logs.join("\n")).not_to include(key)

    # Ligar de novo troca o container (um só), desligar apaga.
    req("POST", "/system/matter-bridge", { key: key })
    expect(docker.containers([ "minha-automacao.matter-bridge" ]).size).to eq(1)
    expect(req("DELETE", "/system/matter-bridge").last.dig("data", "state")).to be_nil
    expect(docker.containers([ "minha-automacao.matter-bridge" ])).to be_empty
  end

  it "com o serviço do compose de pé: 'ligada à mão' e 409, sem subir outra" do
    docker.add(labels: { "com.docker.compose.project" => "minha-automacao", "com.docker.compose.service" => "matter-bridge" })
    expect(req("GET", "/system/matter-bridge").last.dig("data", "manual")).to be(true)
    expect(req("POST", "/system/matter-bridge", { key: key }).first).to eq(409)
    expect(docker.calls.map { |c| c[1] }).not_to include("/containers/create")
  end

  it "sem a imagem do GHCR cai para a :local; sem nenhuma, erro sem derrubar a que está de pé" do
    allow(docker).to receive(:pull).and_raise(Supervisor::Error, "sem rede")
    allow(docker).to receive(:call).and_call_original
    allow(docker).to receive(:call).with(:get, %r{/images/}).and_return([ 404, {} ])
    allow(docker).to receive(:call).with(:get, "/images/minha-automacao-matter-bridge:local/json").and_return([ 200, {} ])
    status, body = req("POST", "/system/matter-bridge", { key: key })
    expect([ status, body.dig("data", "image") ]).to eq([ 200, "minha-automacao-matter-bridge:local" ])

    allow(docker).to receive(:call).with(:get, "/images/minha-automacao-matter-bridge:local/json").and_return([ 404, {} ])
    status, body = req("POST", "/system/matter-bridge", { key: key })
    expect([ status, body["error"] ]).to eq([ 422, "Imagem da ponte Matter indisponível (sem acesso ao GHCR e sem a :local)." ])
    expect(docker.containers([ "minha-automacao.matter-bridge" ]).size).to eq(1)
  end
end
