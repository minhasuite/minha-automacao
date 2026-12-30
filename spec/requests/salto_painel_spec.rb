require "rails_helper"

# Pontos que chamam um painel (minhasuite/issues#411): o PanelDevice guarda as linhas (ponto, painel, visão, tempo);
# Configurações → Painéis → Aparelhos edita sem JS (o AppScreen desenha igual); quem decide o salto é o servidor
# (PanelJumps no Automations.on_change) e o aviso vai no stream só do aparelho; o quiosque abre `?salto=<painel>`.
RSpec.describe "Pontos que chamam um painel" do
  let(:user) { create(:user, name: "Ana Souza") }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let!(:outro) { within(tenant) { create(:site, name: "Loja") } }
  let!(:entrada) { within(tenant) { create(:area, site: site, name: "Entrada") } }
  let!(:porta) { within(tenant) { create(:device, site: site, area: entrada, name: "Porta") } }
  let!(:campainha) { within(tenant) { create(:point, device: porta, area: entrada, name: "Campainha", capability: "event") } }
  let!(:movimento) { within(tenant) { create(:point, device: porta, area: entrada, name: "Movimento", capability: "motion", value: false) } }
  let!(:luz) { within(tenant) { create(:point, device: porta, area: entrada, name: "Luz", capability: "onoff", value: false) } }
  let!(:temperatura) { within(tenant) { create(:point, device: porta, name: "Temperatura", capability: "measure") } }
  let!(:da_loja) { within(tenant) { create(:point, device: create(:device, site: outro, name: "Vitrine"), name: "Sensor da loja", capability: "motion") } }
  let(:defn) do
    { "schema_version" => 1,
      "views" => [
        { "id" => "home", "title" => "Início", "sections" => [ { "id" => "s1", "widgets" => [ { "id" => "t-casa", "type" => "tile", "bind" => luz.id } ] } ] },
        { "id" => "porta", "path" => "porta", "title" => "Porta", "sections" => [ { "id" => "s2", "widgets" => [ { "id" => "t-porta", "type" => "tile", "bind" => luz.id } ] } ] }
      ] }
  end
  let!(:casa) { within(tenant) { site.dashboards.create!(name: "Casa", kind: "custom", definition: defn).tap { _1.publish!(defn, author: user) } } }
  let!(:cameras) { within(tenant) { site.dashboards.create!(name: "Câmeras", kind: "custom", definition: defn).tap { _1.publish!(defn, author: user) } } }

  def login(u = user) = post("/entrar", params: { email: u.email, password: "12345678" })
  def device(**attrs) = within(tenant) { PanelDevice.create!({ key: "web:abcdefghij", name: "Tablet", user: user }.merge(attrs)) }
  def line(point, dash, view = nil, seconds = 30) = { "point_id" => point.id, "dashboard_id" => dash.id, "view" => view, "seconds" => seconds }
  def form_line(point, target, seconds = "30") = { point_id: point.id, target: target, seconds: seconds }
  def path_for(d) = "/configuracoes/paineis/aparelhos/#{d.id}/saltos"

  describe "model" do
    it "sem linhas nada muda; valida tempo, limite, ponto, painel, local e visão; vai para a auditoria e o exportar" do
      d = device
      expect(d.jumps).to eq([])
      expect(d.jumps?).to be(false)
      within(tenant) do
        expect(d.update(jumps: [ line(campainha, cameras, "porta", 45), line(movimento, casa) ])).to be(true)
        expect(d.reload.jumps.size).to eq(2)
        expect(d.jumps.first).to eq(line(campainha, cameras, "porta", 45))

        expect(d.update(jumps: [ line(campainha, cameras, nil, 4) ])).to be(false)
        expect(d.errors[:jump_0_seconds].first).to include("5", "600")
        expect(d.update(jumps: [ line(campainha, cameras, nil, 601) ])).to be(false)
        expect(d.update(jumps: [ { "point_id" => campainha.id, "dashboard_id" => cameras.id, "seconds" => "abc" } ])).to be(false)
        expect(d.update(jumps: Array.new(21) { line(campainha, cameras) })).to be(false)
        expect(d.errors[:jumps].first).to include("20")
        expect(d.update(jumps: [ line(da_loja, cameras) ])).to be(false)
        expect(d.errors[:jump_0_point].first).to include("mesmo local")
        expect(d.update(jumps: [ line(temperatura, cameras) ])).to be(false) # medição não chama painel
        expect(d.errors[:jump_0_point]).to be_present
        expect(d.update(jumps: [ { "point_id" => SecureRandom.uuid, "dashboard_id" => cameras.id, "seconds" => 30 } ])).to be(false)
        expect(d.update(jumps: [ { "point_id" => campainha.id, "dashboard_id" => SecureRandom.uuid, "seconds" => 30 } ])).to be(false)
        expect(d.errors[:jump_0_target]).to be_present
        expect(d.update(jumps: [ line(campainha, cameras, "não vale!") ])).to be(false)
        expect(d.update(jumps: [ { "point_id" => campainha.id, "dashboard_id" => cameras.id } ])).to be(true) # tempo padrão
        expect(d.reload.jumps.first["seconds"]).to eq(30)
        expect(d.update(jumps: Array.new(20) { line(campainha, cameras, nil, 600) })).to be(true)
      end
      expect(AuditEvent.where(auditable_type: "PanelDevice", action: "update").last.details.to_s).to include("jumps")
      export = Accounts::ExportData.call(tenant, user)
      expect(export[:panel_devices].first["jumps"].size).to eq(20)
    end

    it "ponto de outra instalação não vale; ponto ou painel apagado depois não trava salvar o resto" do
      outra = create(:user)
      alheio = within(outra.tenant) { create(:point, capability: "motion") }
      d = device
      within(tenant) do
        expect(d.update(jumps: [ { "point_id" => alheio.id, "dashboard_id" => cameras.id, "seconds" => 30 } ])).to be(false)
        expect(d.errors[:jump_0_point]).to be_present
        d.reload.update!(jumps: [ line(campainha, cameras) ])
        cameras.destroy!
        campainha.destroy!
        expect(d.reload.update(name: "Tablet da entrada")).to be(true)
      end
    end

    it "zerar a conta leva os aparelhos com as linhas" do
      device(jumps: [ line(campainha, cameras) ])
      expect(Accounts::WipeData::MODELS).to include(PanelDevice)
    end
  end

  describe "Configurações → Painéis → Aparelhos" do
    let!(:d) { device }

    it "sem linhas mostra o vazio; adiciona, edita, remove e salva por formulário do servidor" do
      login
      get "/configuracoes/paineis/aparelhos"
      expect(response.body).to include("Pontos que chamam um painel", "Nenhum ponto chama um painel", "Adicionar ponto", "ss-empty")
      page = Nokogiri::HTML(response.body)
      expect(page.css("form[action$='/saltos']")).to be_present
      patch path_for(d), params: { op: "add" }
      expect(d.reload.jumps.size).to eq(1)
      expect(d.jumps.first).to include("seconds" => 30)
      patch path_for(d), params: { op: "add", jumps: { lines: { "0" => form_line(campainha, "#{cameras.id}|porta", "45") } } }
      expect(d.reload.jumps.size).to eq(2)
      expect(d.jumps.first).to eq(line(campainha, cameras, "porta", 45))
      patch path_for(d), params: { op: "remove-1", jumps: { lines: { "0" => form_line(campainha, "#{cameras.id}|porta", "45"), "1" => form_line(movimento, casa.id) } } }
      expect(d.reload.jumps.size).to eq(1)
      patch path_for(d), params: { op: "save", jumps: { lines: { "0" => form_line(movimento, casa.id, "60") } } }
      expect(response).to redirect_to("/configuracoes/paineis/aparelhos#pd-#{d.id}-jumps")
      expect(d.reload.jumps).to eq([ line(movimento, casa, nil, 60) ])
      follow_redirect!
      expect(response.body).to include("Pontos que chamam um painel em &quot;Tablet&quot; salvos.", "Entrada · Movimento", "Remover o ponto 1")
      # Só pontos que chamam painel (liga, movimento, porta, campainha) dos locais dos painéis que a pessoa vê.
      expect(response.body).not_to include("Temperatura")
      expect(AuditEvent.where(auditable_type: "PanelDevice", action: "update").count).to be >= 4
    end

    it "recusa tempo inválido, ponto de outro local e painel que a pessoa não vê, com erro embaixo do campo (422)" do
      login
      patch path_for(d), params: { op: "save", jumps: { lines: { "0" => form_line(campainha, cameras.id, "4") } } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Use de 5 a 600 segundos.", "Confira os campos marcados em Pontos que chamam um painel.")
      patch path_for(d), params: { op: "save", jumps: { lines: { "0" => form_line(da_loja, cameras.id) } } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("O ponto precisa ser do mesmo local do painel.")
      within(tenant) { cameras.update!(roles: [ "owner" ]) }
      member = create(:user, tenant: tenant, role: "member")
      within(tenant) { create(:site_membership, site: site, user: member, role: "resident").tap { modo_completo!(member) } }
      mine = within(tenant) { PanelDevice.create!(key: "web:membro12345", name: "Do membro", user: member) }
      login(member)
      patch path_for(mine), params: { op: "save", jumps: { lines: { "0" => form_line(campainha, cameras.id) } } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Escolha um painel que você vê.")
      expect(mine.reload.jumps).to eq([])
      # Membro não edita o aparelho de outra pessoa.
      patch path_for(d), params: { op: "save", jumps: { lines: { "0" => form_line(campainha, casa.id) } } }
      expect(response).to have_http_status(:not_found)
      expect(d.reload.jumps).to eq([])
      # O dele, com painel que vê, salva.
      patch path_for(mine), params: { op: "save", jumps: { lines: { "0" => form_line(campainha, casa.id) } } }
      expect(mine.reload.jumps.size).to eq(1)
    end

    it "linha com ponto ou painel que sumiu aparece marcada" do
      within(tenant) { d.update_columns(jumps: [ { "point_id" => SecureRandom.uuid, "dashboard_id" => SecureRandom.uuid, "view" => nil, "seconds" => 30 } ]) }
      login
      get "/configuracoes/paineis/aparelhos"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Esse ponto não existe mais.", "Esse painel não existe mais.", "Ponto que não existe mais")
    end

    it "o app vê a mesma tela pelo AppScreen" do
      within(tenant) { PanelDevice.create!(key: "app:instalacao-123", kind: "app", name: "TV", user: user, jumps: [ line(campainha, cameras, "porta", 20) ]) }
      get "/api/v1/screen", params: { path: "/configuracoes/paineis/aparelhos" }, headers: auth_headers(user).merge("X-MA-Device" => "instalacao-123")
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Pontos que chamam um painel", "Remover o ponto 1", "Adicionar ponto", "Salvar pontos", "remove-0")
    end
  end

  describe "GET /api/v1/panel_devices/current" do
    it "leva o nome assinado do stream do aparelho só quando ele tem linhas; o resto do contrato fica" do
      d = within(tenant) { PanelDevice.create!(key: "app:instalacao-123", kind: "app", name: "TV", user: user) }
      headers = auth_headers(user).merge("X-MA-Device" => "instalacao-123")
      get "/api/v1/panel_devices/current", headers: headers
      expect(data).to include("name" => "TV", "jump_stream" => nil, "steps" => [], "effect" => "fade", "resume_s" => 60)
      within(tenant) { d.update!(jumps: [ line(campainha, cameras) ]) }
      get "/api/v1/panel_devices/current", headers: headers
      expect(Turbo::StreamsChannel.verified_stream_name(data["jump_stream"])).to eq("#{d.to_gid_param}:jump")
      get "/api/v1/panel_devices/current", headers: auth_headers(user)
      expect(data["jump_stream"]).to be_nil
    end
  end

  describe "o gancho no Automations.on_change" do
    let!(:d) { device(jumps: [ line(campainha, cameras, "porta", 45), line(movimento, casa, nil, 20), line(luz, cameras) ]) }

    let(:sent) { [] }

    before do
      allow(Turbo::StreamsChannel).to receive(:broadcast_action_to).and_wrap_original do |m, *args, **kw|
        sent << [ args, kw ] if args[1] == :jump
        m.call(*args, **kw)
      end
    end

    def expect_jump(dash, view, seconds)
      expect(sent).to include([ [ d, :jump ], { action: :panel_jump, target: d.id,
                                                attributes: { "dashboard-id" => dash.id, "site-id" => site.id, "view" => view, "seconds" => seconds } } ])
    end

    def jump_count = sent.size

    it "salta com movimento e liga ao acender, e com cada toque da campainha (repetido também)" do
      within(tenant) { movimento.report!(true) }
      expect_jump(casa, "", 20)
      within(tenant) { luz.report!(true) }
      expect_jump(cameras, "", 30)
      within(tenant) do
        campainha.report!({ "event_type" => "press" })
        campainha.report!({ "event_type" => "press" })
      end
      expect_jump(cameras, "porta", 45)
      expect(jump_count).to eq(4)
    end

    it "não salta ao desligar, com valor que volta com a conexão nem com ponto que não está na lista" do
      within(tenant) do
        movimento.update_columns(value: true)
        movimento.reload.report!(false)
        luz.update_columns(quality: "unavailable")
        luz.reload.report!(true)
        create(:point, device: porta, name: "Outro", capability: "motion", value: false).report!(true)
      end
      expect(jump_count).to eq(0)
    end

    it "linha com painel apagado é ignorada; erro no salto não para as outras primitivas" do
      within(tenant) { casa.destroy! }
      within(tenant) { movimento.report!(true) }
      expect(jump_count).to eq(0)
      allow(PanelJumps).to receive(:fire).and_raise("falhou")
      expect(FootTraffic).to receive(:record).and_call_original
      within(tenant) { luz.report!(true) }
      expect(luz.reload.value).to be(true)
    end

    it "decide pelo valor novo" do
      within(tenant) do
        expect(PanelJumps.fires?(Point.new(capability: "contact", value: true), false)).to be(true)
        expect(PanelJumps.fires?(Point.new(capability: "contact", value: true), true)).to be(false)
        expect(PanelJumps.fires?(Point.new(capability: "event", value: nil), nil)).to be(false)
        expect(PanelJumps.fires?(Point.new(capability: "measure", value: 30), 20)).to be(false)
      end
    end
  end

  describe "quiosque da web" do
    before do
      login
      post "/configuracoes/paineis/aparelhos", params: { panel_device: { name: "Tablet", dashboard_id: casa.id } }
      within(tenant) { PanelDevice.sole.update!(jumps: [ line(campainha, cameras, "porta", 45) ]) }
    end

    it "assina o stream do aparelho, envolve o painel fixo no swap e abre o salto com ?salto=" do
      get "/?quiosque=1"
      page = Nokogiri::HTML(response.body)
      kiosk = page.at_css("[data-controller~='kiosk']")
      expect(JSON.parse(kiosk["data-kiosk-jump-value"])).to include("url" => "/", "effect" => "fade", "resume_s" => 60)
      stream = kiosk.at_css("turbo-cable-stream-source")
      expect(stream["channel"]).to eq("PointsChannel")
      expect(Turbo::StreamsChannel.verified_stream_name(stream["signed-stream-name"])).to end_with(":jump")
      expect(response.body).to include('id="ma-rotation"', "/paineis/#{casa.id}/w/t-casa")
      get "/?salto=#{cameras.id}&visao=porta"
      expect(response.body).to include('id="ma-rotation"', "/paineis/#{cameras.id}/w/t-porta")
    end

    it "painel que a pessoa não vê é 404 (o quiosque ignora); fora do quiosque nada muda" do
      get "/?quiosque=1"
      get "/?salto=#{SecureRandom.uuid}"
      expect(response).to have_http_status(:not_found)
      member = create(:user, tenant: tenant, role: "member")
      within(tenant) do
        create(:site_membership, site: site, user: member, role: "resident").tap { modo_completo!(member) }
        cameras.update!(roles: [ "owner" ])
      end
      login(member)
      cookies.delete("ma_device") # outro navegador
      post "/configuracoes/paineis/aparelhos", params: { panel_device: { name: "Tablet do membro" } }
      within(tenant) { PanelDevice.find_by(user: member).update_columns(jumps: [ line(campainha, cameras) ]) }
      get "/?quiosque=1"
      expect(response.body).to include("data-kiosk-jump-value")
      get "/?salto=#{cameras.id}"
      expect(response).to have_http_status(:not_found)
      get "/?quiosque=0"
      expect(response.body).not_to include('id="ma-rotation"')
      expect(response.body).not_to include("data-kiosk-jump-value")
    end
  end
end
