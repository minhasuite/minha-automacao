require "rails_helper"

# Rodízio de painéis no aparelho (minhasuite/issues#409): o PanelDevice guarda os passos (painel, visão, tempo), o
# efeito e a pausa; Configurações → Painéis → Aparelhos edita sem JS (o AppScreen desenha igual); a API devolve o
# rodízio do X-MA-Device filtrado pelo papel; o quiosque da web anda pelos passos com `?rodizio=<n>`.
RSpec.describe "Rodízio de painéis no aparelho" do
  let(:user) { create(:user, name: "Ana Souza") }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let!(:sala) { within(tenant) { create(:area, site: site, name: "Sala") } }
  let!(:quadro) { within(tenant) { create(:device, site: site, area: sala, name: "Quadro") } }
  let!(:teto) { within(tenant) { create(:point, device: quadro, name: "Teto", value: true, writable: true) } }
  let(:defn) do
    { "schema_version" => 1,
      "open_if" => [ { "when" => { "presence" => { "home" => "nobody" } }, "view" => "fora" } ],
      "views" => [
        { "id" => "home", "title" => "Início", "sections" => [ { "id" => "s1", "widgets" => [ { "id" => "t-casa", "type" => "tile", "bind" => teto.id } ] } ] },
        { "id" => "jardim", "path" => "jardim", "title" => "Jardim", "sections" => [ { "id" => "s2", "widgets" => [ { "id" => "t-jardim", "type" => "tile", "bind" => teto.id } ] } ] },
        { "id" => "so-dono", "title" => "Só do dono", "visible_if" => { "role" => [ "owner" ] },
          "sections" => [ { "id" => "s3", "widgets" => [ { "id" => "t-dono", "type" => "tile", "bind" => teto.id } ] } ] },
        { "id" => "fora", "title" => "Fora de casa", "sections" => [ { "id" => "s4", "widgets" => [ { "id" => "t-fora", "type" => "tile", "bind" => teto.id } ] } ] },
        { "id" => "energia", "title" => "Energia", "link" => "/energia" }
      ] }
  end
  let!(:casa) { within(tenant) { site.dashboards.create!(name: "Casa", kind: "custom", definition: defn).tap { _1.publish!(defn, author: user) } } }
  let!(:cameras) { within(tenant) { site.dashboards.create!(name: "Câmeras", kind: "custom", definition: defn).tap { _1.publish!(defn, author: user) } } }

  def login(u = user) = post("/entrar", params: { email: u.email, password: "12345678" })
  def device(**attrs) = within(tenant) { PanelDevice.create!({ key: "web:abcdefghij", name: "Tablet", user: user }.merge(attrs)) }
  def rot(*steps, **extra) = { "steps" => steps.map { |d, v, s| { "dashboard_id" => d.id, "view" => v, "seconds" => s } } }.merge(extra.stringify_keys)

  describe "model" do
    it "sem passos nada muda; com passos valida tempo, limite, efeito, pausa e visão" do
      d = device
      expect(d.rotation).to eq({})
      expect(d.rotation?).to be(false)
      expect(d).to have_attributes(rotation_effect: "fade", rotation_resume_s: 60)

      within(tenant) do
        expect(d.update(rotation: rot([ casa, "jardim", 20 ], [ cameras, nil, 60 ], effect: "slide", resume_s: 90))).to be(true)
        expect(d.reload.rotation_steps.size).to eq(2)
        expect(d).to have_attributes(rotation_effect: "slide", rotation_resume_s: 90)

        expect(d.update(rotation: rot([ casa, nil, 4 ]))).to be(false)
        expect(d.errors[:rotation_step_0_seconds].first).to include("5", "3600")
        expect(d.update(rotation: rot([ casa, nil, 3601 ]))).to be(false)
        expect(d.update(rotation: rot(*Array.new(21) { [ casa, nil, 10 ] }))).to be(false)
        expect(d.errors[:rotation].first).to include("20")
        expect(d.update(rotation: rot([ casa, nil, 10 ], effect: "girar"))).to be(false)
        expect(d.errors[:rotation_effect]).to be_present
        expect(d.update(rotation: rot([ casa, nil, 10 ], resume_s: 9))).to be(false)
        expect(d.update(rotation: rot([ casa, nil, 10 ], resume_s: 1801))).to be(false)
        expect(d.errors[:rotation_resume_s]).to be_present
        expect(d.update(rotation: rot([ casa, "nao-existe", 10 ]))).to be(false)
        expect(d.errors[:rotation_step_0_view]).to be_present
        expect(d.update(rotation: rot([ casa, "energia", 10 ]))).to be(false) # aba-link não é passo
        expect(d.update(rotation: { "steps" => [ { "dashboard_id" => SecureRandom.uuid, "seconds" => 10 } ] })).to be(false)
        expect(d.errors[:rotation_step_0_dashboard_id]).to be_present
        expect(d.update(rotation: rot(*Array.new(20) { [ casa, nil, 5 ] }, resume_s: 10))).to be(true)
      end
      expect(AuditEvent.where(auditable_type: "PanelDevice", action: "update").last.details.to_s).to include("rotation")
      # Painel do rodízio excluído depois não trava renomear o aparelho.
      within(tenant) do
        d.update!(rotation: rot([ cameras, nil, 10 ]))
        cameras.destroy!
        expect(d.reload.update(name: "Tablet da sala")).to be(true)
      end
    end

    it "o exportar leva o rodízio" do
      device(rotation: rot([ casa, nil, 30 ]))
      export = Accounts::ExportData.call(tenant, user)
      expect(export[:panel_devices].first["rotation"]).to include("steps")
    end
  end

  describe "Configurações → Painéis → Aparelhos" do
    let!(:d) { device }

    it "sem rodízio mostra o vazio; adiciona, ordena, remove e salva por formulário do servidor" do
      login
      get "/configuracoes/paineis/aparelhos"
      expect(response.body).to include("Sem rodízio, abre o painel escolhido.", "Adicionar passo", "o rodízio para enquanto ele aparece")
      path = "/configuracoes/paineis/aparelhos/#{d.id}/rodizio"
      patch path, params: { op: "add", rotation: { effect: "fade", resume_s: "60" } }
      expect(d.reload.rotation_steps.size).to eq(1)
      patch path, params: { op: "add", rotation: { steps: { "0" => { target: "#{casa.id}|jardim", seconds: "20" } }, effect: "zoom", resume_s: "45" } }
      expect(d.reload.rotation_steps.pluck("view")).to eq([ "jardim", nil ])
      patch path, params: { op: "up-1", rotation: { steps: { "0" => { target: "#{casa.id}|jardim", seconds: "20" }, "1" => { target: cameras.id, seconds: "60" } }, effect: "zoom", resume_s: "45" } }
      expect(d.reload.rotation_steps.map { [ _1["dashboard_id"], _1["view"], _1["seconds"] ] }).to eq([ [ cameras.id, nil, 60 ], [ casa.id, "jardim", 20 ] ])
      expect(d).to have_attributes(rotation_effect: "zoom", rotation_resume_s: 45)
      patch path, params: { op: "down-0", rotation: { steps: { "0" => { target: cameras.id, seconds: "60" }, "1" => { target: "#{casa.id}|jardim", seconds: "20" } } } }
      expect(d.reload.rotation_steps.first["dashboard_id"]).to eq(casa.id)
      patch path, params: { op: "remove-0", rotation: { steps: { "0" => { target: "#{casa.id}|jardim", seconds: "20" }, "1" => { target: cameras.id, seconds: "60" } } } }
      expect(d.reload.rotation_steps.size).to eq(1)
      patch path, params: { op: "save", rotation: { steps: { "0" => { target: "#{casa.id}|jardim", seconds: "30" } }, effect: "slide", resume_s: "60" } }
      expect(response).to redirect_to("/configuracoes/paineis/aparelhos#pd-#{d.id}-rot")
      follow_redirect!
      expect(response.body).to include("Rodízio de &quot;Tablet&quot; salvo.", "rodízio de 1 passo", "Casa · Casa", "Casa · Jardim")
      expect(AuditEvent.where(auditable_type: "PanelDevice", action: "update").count).to be >= 5
    end

    it "erro inline para tempo fora da faixa, efeito e pausa; nada muda" do
      login
      patch "/configuracoes/paineis/aparelhos/#{d.id}/rodizio",
            params: { op: "save", rotation: { steps: { "0" => { target: casa.id, seconds: "2" } }, effect: "girar", resume_s: "5" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Use de 5 a 3600 segundos.", "Use de 10 a 1800 segundos.", "Escolha um efeito da lista.", "Confira os campos marcados")
      expect(d.reload.rotation).to eq({})
      # A faixa é a do servidor (mensagem no idioma da página), não a do navegador (min/max sairia no idioma dele).
      form = Nokogiri::HTML(response.body).at_css("form[action$='/rodizio']")
      expect(form.css("input[type=number][min], input[type=number][max]")).to be_empty
    end

    it "visão que sumiu do painel aparece marcada com o erro" do
      within(tenant) { d.update_columns(rotation: rot([ casa, "sumiu", 30 ])) }
      login
      get "/configuracoes/paineis/aparelhos"
      expect(response.body).to include("sumiu (não existe mais)")
      patch "/configuracoes/paineis/aparelhos/#{d.id}/rodizio", params: { op: "save", rotation: { steps: { "0" => { target: "#{casa.id}|sumiu", seconds: "40" } } } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Essa visão não existe mais no painel. Escolha outra.")
    end

    it "passo de painel que sumiu, sem visão, ganha rótulo no seletor" do
      within(tenant) { d.update_columns(rotation: { "steps" => [ { "dashboard_id" => 999_999, "view" => nil, "seconds" => 30 } ] }) }
      login
      get "/configuracoes/paineis/aparelhos"
      expect(response.body).to include("visão que abre (não existe mais)")
      expect(response.body).not_to include("> (não existe mais)")
    end

    it "painel que a pessoa não vê é descartado no salvar; membro não mexe no aparelho de outra pessoa" do
      member = create(:user, tenant: tenant, role: "member")
      within(tenant) do
        create(:site_membership, site: site, user: member, role: "resident").tap { modo_completo!(member) }
        cameras.update!(roles: [ "owner" ])
      end
      mine = within(tenant) { PanelDevice.create!(key: "web:membro12345", name: "Do membro", user: member) }
      login(member)
      patch "/configuracoes/paineis/aparelhos/#{d.id}/rodizio", params: { op: "save", rotation: { steps: { "0" => { target: casa.id, seconds: "30" } } } }
      expect(response).to have_http_status(:not_found)
      patch "/configuracoes/paineis/aparelhos/#{mine.id}/rodizio",
            params: { op: "save", rotation: { steps: { "0" => { target: cameras.id, seconds: "30" }, "1" => { target: casa.id, seconds: "20" } } } }
      expect(mine.reload.rotation_steps.pluck("dashboard_id")).to eq([ casa.id ])
    end

    it "o app vê a mesma tela pelo AppScreen, com os botões de passo" do
      within(tenant) { PanelDevice.create!(key: "app:instalacao-123", kind: "app", name: "TV", user: user, rotation: rot([ casa, "jardim", 30 ], [ cameras, nil, 20 ])) }
      get "/api/v1/screen", params: { path: "/configuracoes/paineis/aparelhos" }, headers: auth_headers(user).merge("X-MA-Device" => "instalacao-123")
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Subir o passo 2", "Descer o passo 1", "Remover o passo 1", "Adicionar passo", "Salvar rodízio", "down-0")
    end
  end

  describe "GET /api/v1/panel_devices/current" do
    let(:headers) { auth_headers(user).merge("X-MA-Device" => "instalacao-123") }

    before do
      within(tenant) do
        PanelDevice.create!(key: "app:instalacao-123", kind: "app", name: "TV", user: user,
                            rotation: rot([ cameras, nil, 60 ], [ casa, "jardim", 20 ], [ casa, "so-dono", 20 ], effect: "slide", resume_s: 30))
      end
    end

    it "devolve os passos, o efeito e a pausa" do
      get "/api/v1/panel_devices/current", headers: headers
      expect(response).to have_http_status(:ok)
      expect(data).to include("name" => "TV", "effect" => "slide", "resume_s" => 30)
      expect(data["steps"]).to eq([ { "dashboard_id" => cameras.id, "site_id" => site.id, "view" => nil, "seconds" => 60 },
                                    { "dashboard_id" => casa.id, "site_id" => site.id, "view" => "jardim", "seconds" => 20 },
                                    { "dashboard_id" => casa.id, "site_id" => site.id, "view" => "so-dono", "seconds" => 20 } ])
    end

    it "só os passos que o papel vê: painel e visão de dono somem para o morador" do
      member = create(:user, tenant: tenant, role: "member")
      within(tenant) do
        create(:site_membership, site: site, user: member, role: "resident").tap { modo_completo!(member) }
        cameras.update!(roles: [ "owner" ])
      end
      get "/api/v1/panel_devices/current", headers: auth_headers(member).merge("X-MA-Device" => "instalacao-123")
      expect(data["steps"].pluck("dashboard_id", "view")).to eq([ [ casa.id, "jardim" ] ])
    end

    it "aparelho desconhecido ou sem passos = rodízio vazio; chave de integração não lê" do
      get "/api/v1/panel_devices/current", headers: auth_headers(user).merge("X-MA-Device" => "outra-instalacao")
      expect(response).to have_http_status(:ok)
      expect(data).to include("steps" => [], "effect" => "fade", "resume_s" => 60)
      get "/api/v1/panel_devices/current", headers: auth_headers(user)
      expect(data["steps"]).to eq([])
      key = ServiceApiKey.issue(user, name: "Chave", scopes: %w[read write], site_ids: [ site.id ]).last
      get "/api/v1/panel_devices/current", headers: { "X-Api-Key" => key, "X-MA-Device" => "instalacao-123" }
      expect(response).to have_http_status(:forbidden)
    end

    it "o GET do painel não muda (sem rodízio no payload)" do
      get "/api/v1/dashboards/#{casa.id}", headers: headers
      expect(data).not_to have_key("rotation")
      expect(data).not_to have_key("steps")
    end
  end

  describe "quiosque da web" do
    before do
      login
      post "/configuracoes/paineis/aparelhos", params: { panel_device: { name: "Tablet" } } # cria o cookie deste navegador
      within(tenant) { PanelDevice.sole.update!(rotation: rot([ cameras, nil, 60 ], [ casa, "jardim", 20 ], effect: "zoom", resume_s: 45)) }
    end

    it "passa pelos passos com ?rodizio=<n>, com o efeito do aparelho, e volta ao começo" do
      get "/?quiosque=1"
      expect(response.body).to include('id="ma-rotation"', 'data-ss-swap-effect-value="zoom"', "/paineis/#{cameras.id}/w/t-casa")
      rotation = JSON.parse(Nokogiri::HTML(response.body).at_css("[data-controller~='kiosk']")["data-kiosk-rotation-value"])
      expect(rotation).to include("index" => 0, "effect" => "zoom", "resume_s" => 45)
      expect(rotation["steps"]).to eq([ { "url" => "/?rodizio=0", "seconds" => 60 }, { "url" => "/?rodizio=1", "seconds" => 20 } ])
      get "/?rodizio=1"
      expect(response.body).to include("/paineis/#{casa.id}/w/t-jardim", 'id="ma-rotation"')
      get "/?rodizio=2" # laço
      expect(response.body).to include("/paineis/#{cameras.id}/w/t-casa")
    end

    it "a visão do passo vence o open_if; ?view= ou ?local= da pessoa desliga o rodízio" do
      within(tenant) { create(:point, device: create(:device, site: site, name: "Helpers", external_id: "helpers"), name: "Casa", capability: "text", helper: "zone", address: { "home" => true }) }
      get "/?quiosque=1&rodizio=1"
      expect(response.body).to include("/paineis/#{casa.id}/w/t-jardim")
      get "/?view=fora"
      expect(response.body).not_to include('id="ma-rotation"')
      get "/?local=#{site.id}"
      expect(response.body).not_to include('id="ma-rotation"')
    end

    it "passo que sumiu é pulado; todos inválidos = o painel de sempre; fora do quiosque nada muda" do
      within(tenant) { cameras.destroy! }
      get "/?quiosque=1"
      expect(response.body).to include("/paineis/#{casa.id}/w/t-jardim")
      within(tenant) { PanelDevice.find_by(kind: "web").update_columns(rotation: { "steps" => [ { "dashboard_id" => SecureRandom.uuid, "seconds" => 10 } ] }) }
      get "/"
      expect(response.body).not_to include('id="ma-rotation"')
      get "/?quiosque=0"
      expect(response.body).not_to include('id="ma-rotation"')
    end
  end
end
