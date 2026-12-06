require "rails_helper"

# issues#126: modo cliente (User#client_mode?) na web, na API e na /api/v1/screen; o painel pronto "Casa do cliente";
# o Início no primeiro painel visível; e o nome técnico só para técnico ou dono.
RSpec.describe "Modo cliente" do
  include Rails.application.routes.url_helpers

  let(:owner) { create(:user, email: "teste-dono-mc@ex.com") }
  let(:tenant) { owner.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Teste Casa MC") } }
  let!(:sala) { within(tenant) { create(:area, site: site, name: "Sala", icon: "sofa", position: 1) } }
  let!(:quarto) { within(tenant) { create(:area, site: site, name: "Quarto", position: 2) } }
  let!(:varanda) { within(tenant) { create(:area, site: site, name: "Varanda", position: 3) } }
  let!(:device) do
    within(tenant) { create(:device, site: site, area: sala, name: "Teste Interruptor", driver: "virtual", address: { "host" => "192.168.68.50" }) }
  end
  let!(:lamp) { within(tenant) { create(:point, device: device, name: "Teste Luz", key: "interruptor.l1", value: false, address: { "dps" => "1" }) } }
  let!(:camera) do
    within(tenant) do
      d = create(:device, site: site, name: "Teste Câmera", driver: "go2rtc")
      create(:point, device: d, name: "Teste Câmera ao vivo", capability: "stream", key: "camera.stream")
    end
  end
  let!(:scene) { within(tenant) { Scene.create!(site: site, name: "Boa noite", items: [ { point_id: lamp.id, command: "off" } ]) } }
  let(:pages) { {} }

  def person(role) = pages[role] ||= create(:user, tenant: tenant, role: "member", email: "teste-#{role}-mc@ex.com").tap { |u| within(tenant) { create(:site_membership, site: site, user: u, role: role) } }
  def sign_in(user) = post("/entrar", params: { email: user.email, password: "12345678" })
  def api(verb, path, user, **params) = send(verb, path, params: params, headers: auth_headers(user), as: (verb == :get ? nil : :json))

  describe "menu da web" do
    it "o morador vê só painéis, Câmeras e Conta; o técnico vê o menu completo" do
      sign_in(person("resident"))
      get "/"
      expect(response).to have_http_status(:ok)
      body = response.body
      expect(body).to include("href=\"#{cameras_path}\"", "href=\"#{settings_account_path}\"")
      # Alertas seguem no sino do topo; só o item do menu sai.
      [ logbook_path, history_path, energy_path, settings_path ].each { |p| expect(body).not_to include("href=\"#{p}\"") }

      sign_in(person("technician"))
      get "/"
      [ logbook_path, history_path, energy_path, alerts_path, settings_path, cameras_path ].each { |p| expect(response.body).to include("href=\"#{p}\"") }
    end

    it "Configurações do morador: só Conta, Segurança, Aparência e Notificações; a busca segue a mesma regra" do
      morador = person("resident")
      expect(SettingsNav.items(morador).pluck(:key)).to eq(%i[account security appearance push])
      expect(SettingsNav.items(person("technician")).pluck(:key)).to include(:sites, :dashboards, :device_health, :system)

      titles = within(tenant) { Search::PagesSource.pages(Search::Context.for(morador)).map(&:title) }
      expect(titles).not_to include("Locais", "Configurações", "Painéis")
      api(:get, "/api/v1/search", morador, q: "Teste Interruptor")
      expect(response.parsed_body["data"].pluck("url").grep(%r{/dispositivos/})).to be_empty
    end
  end

  describe "telas técnicas fechadas" do
    it "web volta ao Início com aviso; API e /screen dão 404; o comando e a cena seguem abertos" do
      morador = person("resident")
      sign_in(morador)
      [ "/configuracoes/sistema", "/configuracoes/paineis", "/saude-aparelhos", "/locais", "/locais/#{site.id}", "/locais/#{site.id}/automacoes",
        "/locais/#{site.id}/paineis", "/dispositivos/#{device.id}", "/configuracoes" ].each do |path|
        get path
        next expect(response).to(redirect_to(settings_account_path)) if path == "/configuracoes"

        expect(response).to redirect_to(root_path), path
        expect(flash[:alert]).to eq(I18n.t("flash.client_mode_only")), path
      end
      %w[/configuracoes/conta /configuracoes/seguranca /configuracoes/aparencia /notificacoes/preferencias].each do |path|
        get path
        expect(response).to have_http_status(:ok), path
      end
      get "/pontos/#{lamp.id}"
      expect(response).to have_http_status(:ok)

      post "/pontos/#{lamp.id}/comando", params: { command: "on" }
      expect(within(tenant) { Command.where(point_id: lamp.id).count }).to eq(1)
      post activate_scene_path(scene)
      expect(flash[:alert]).to be_nil

      [ "/api/v1/sites/#{site.id}/automations", "/api/v1/sites/#{site.id}/logbook", "/api/v1/health", "/api/v1/sites/#{site.id}/packages" ].each do |path|
        api(:get, path, morador)
        expect(response).to have_http_status(:not_found), path
      end
      %w[/configuracoes/sistema /saude-aparelhos /locais].each do |path|
        api(:get, "/api/v1/screen", morador, path: path)
        expect(response).to have_http_status(:not_found), path
      end
      api(:get, "/api/v1/screen", morador, path: "/configuracoes/conta")
      expect(response).to have_http_status(:ok)
      api(:get, "/api/v1/sites/#{site.id}/scenes", morador)
      expect(response).to have_http_status(:ok)
      api(:post, "/api/v1/points/#{lamp.id}/commands", morador, command: "off")
      expect(response).to have_http_status(:accepted).or have_http_status(:created).or have_http_status(:ok)
    end

    it "o técnico abre tudo" do
      tecnico = person("technician")
      sign_in(tecnico)
      %w[/configuracoes/sistema /saude-aparelhos /locais].each do |path|
        get path
        expect(response).to have_http_status(:ok), path
      end
      api(:get, "/api/v1/sites/#{site.id}/automations", tecnico)
      expect(response).to have_http_status(:ok)
      api(:get, "/api/v1/screen", tecnico, path: "/configuracoes/sistema")
      expect(response).to have_http_status(:ok)
    end
  end

  describe "GET /api/v1/me" do
    it "devolve client_mode" do
      api(:get, "/api/v1/me", person("operator"))
      expect(response.parsed_body.dig("data", "client_mode")).to be true
      api(:get, "/api/v1/me", owner)
      expect(response.parsed_body.dig("data", "client_mode")).to be false
    end
  end

  describe "painel pronto Casa do cliente" do
    let!(:sensor) do
      within(tenant) do
        d = create(:device, site: site, area: varanda, name: "Teste Sensor", driver: "virtual")
        create(:point, device: d, name: "Temperatura", capability: "measure", writable: false, unit: "°C")
      end
    end
    let!(:quarto_luz) { within(tenant) { create(:point, device: create(:device, site: site, area: quarto, name: "Abajur"), name: "Abajur") } }

    it "gera Casa + uma aba por cômodo comandável, passa no Schema e aparece nos prontos" do
      preset = Dashboards::Presets["client_home"]
      expect(within(tenant) { Dashboards::Presets.all(site) }).to include(preset)
      definition = within(tenant) { preset.build(site, {}) }
      expect(Dashboards::Schema.errors(definition)).to eq([])
      views = definition["views"]
      expect(views.pluck("title")).to eq(%w[Casa Sala Quarto])
      expect(views.first.dig("sections", 0, "widgets", 0)).to include("type" => "scene_bar", "size" => "large")
      expect(views[1]["icon"]).to eq("sofa")
      expect(views[1].dig("sections", 0, "widgets", 0)).to include("type" => "query_list", "display" => "tiles")
      expect(views.to_json).not_to include("interruptor.l1", "virtual")
    end

    it "sem cena, sem a faixa de cenas; aparelho novo da área entra sem refazer o painel" do
      within(tenant) { scene.destroy! }
      dashboard, errors = within(tenant) { Dashboards::Presets.create!(site, Dashboards::Presets["client_home"], {}, author: owner) }
      expect(errors).to eq([])
      expect(dashboard.definition["views"].pluck("title")).to eq(%w[Sala Quarto]) # sem a "Casa" (só teria a faixa)
      expect(dashboard.definition.to_json).not_to include("scene_bar")

      within(tenant) { create(:point, device: device, name: "Teste Luz 2") }
      resolved = within(tenant) { Dashboards::Resolver.new(dashboard.reload, role: "resident").call }
      sala_view = resolved["views"].find { |v| v["title"] == "Sala" }
      ids = sala_view.dig("sections", 0, "widgets", 0, "data", "point_ids")
      names = ids.map { |id| resolved["points"][id]["name"] }
      expect(names).to contain_exactly("Teste Luz", "Teste Luz 2")
    end

    it "sem cena nem cômodo comandável, a Casa vazia (a tela mostra o vazio ilustrado)" do
      empty = within(tenant) { create(:site, name: "Teste Vazio MC") }
      definition = within(tenant) { Dashboards::Presets["client_home"].build(empty, {}) }
      expect(definition["views"]).to eq([ { "id" => "casa", "title" => "Casa", "icon" => "home", "sections" => [] } ])
      expect(Dashboards::Schema.errors(definition)).to eq([])
    end

    it "o morador abre o Casa do cliente no Início quando o padrão do local é só do técnico (web e API)" do
      within(tenant) do
        Dashboard.ensure_for(site).first.update!(roles: %w[technician owner])
        dashboard, = Dashboards::Presets.create!(site, Dashboards::Presets["client_home"], {}, author: owner)
        dashboard.update!(roles: %w[viewer guest operator resident])
      end
      morador = person("resident")
      sign_in(morador)
      get "/"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Boa noite")

      api(:get, "/api/v1/sites/#{site.id}/dashboards", morador)
      list = response.parsed_body["data"]
      expect(list.pluck("name")).to eq([ "Casa do cliente" ])
      expect(list.first["default"]).to be true
    end

    it "o Início do menu leva o nome do painel liberado mesmo quando ele é só do app" do
      within(tenant) do
        Dashboard.ensure_for(site).first.update!(roles: %w[technician owner])
        dashboard, = Dashboards::Presets.create!(site, Dashboards::Presets["client_home"], {}, author: owner)
        dashboard.update!(roles: %w[viewer guest operator resident], show_in: "app", name: "Teste Só App")
      end
      sign_in(person("resident"))
      get "/"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Teste Só App")
    end
  end

  describe "nome técnico" do
    it "o morador não recebe chave, driver nem nome técnico; o técnico recebe" do
      morador = person("resident")
      api(:get, "/api/v1/points/#{lamp.id}", morador)
      expect(response.parsed_body["data"]).not_to have_key("key")
      api(:get, "/api/v1/points/#{lamp.id}", morador, view: "app")
      expect(response.parsed_body["data"]).not_to have_key("key")
      expect(response.parsed_body["data"]["device"]).to eq("Teste Interruptor")
      api(:get, "/api/v1/devices/#{device.id}", morador)
      expect(response.parsed_body["data"]).not_to have_key("driver")
      api(:get, "/api/v1/devices/#{device.id}/points", morador)
      expect(response.parsed_body["data"].first).not_to have_key("key")
      sign_in(morador)
      get "/pontos/#{lamp.id}"
      expect(response.body).not_to include("Nome técnico", "dp 1", "interruptor.l1", I18n.t("points.show.automation"))

      tecnico = person("technician")
      api(:get, "/api/v1/points/#{lamp.id}", tecnico)
      expect(response.parsed_body.dig("data", "key")).to eq("interruptor.l1")
      api(:get, "/api/v1/points/#{lamp.id}", tecnico, view: "app")
      expect(response.parsed_body.dig("data", "key")).to eq("interruptor.l1")
      api(:get, "/api/v1/devices/#{device.id}", tecnico)
      expect(response.parsed_body.dig("data", "driver")).to eq("virtual")
    end
  end
end
