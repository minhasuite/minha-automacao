require "rails_helper"

# minha-automacao-app#29: modo leve de câmeras. O widget `camera` com `mode: "still"` ou o aparelho do pedido
# (PanelDevice#camera_lite) deixam as câmeras na foto atualizada, com o ao vivo só da tocada (sem WebRTC). A troca
# vem depois do cache do painel; sem modo leve, a resposta é a de hoje.
RSpec.describe "Câmeras: modo leve por widget e por aparelho" do
  let(:user) { create(:user) }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let!(:cam) do
    within(tenant) do
      d = create(:device, site: site, driver: "go2rtc", name: "Câmera", address: { "host" => "192.168.0.12" })
      create(:point, device: d, name: "Quintal", capability: "stream", address: { "path" => "/live" })
    end
  end
  let(:widgets) do
    [ { "id" => "c-auto", "type" => "camera", "bind" => cam.id, "live" => true, "autoplay" => true },
      { "id" => "c-int", "type" => "camera", "bind" => cam.id, "live" => true, "snapshot_interval" => 30 },
      { "id" => "st", "type" => "stack", "widgets" => [ { "id" => "c-pilha", "type" => "camera", "bind" => cam.id, "live" => true } ] } ]
  end
  let(:defn) do
    { "schema_version" => 1,
      "views" => [ { "id" => "home", "title" => "Início", "sections" => [ { "id" => "s", "title" => "Câmeras", "widgets" => widgets } ] },
                   { "id" => "outra", "path" => "outra", "title" => "Outra",
                     "sections" => [ { "id" => "s2", "widgets" => [ { "id" => "c-outra", "type" => "camera", "bind" => cam.id, "live" => true } ] } ] } ] }
  end
  let!(:dashboard) { within(tenant) { site.dashboards.create!(name: "Casa", kind: "custom", definition: defn).tap { _1.publish!(defn, author: user) } } }

  def login(u = user) = post("/entrar", params: { email: u.email, password: "12345678" })
  def cams(payload) = Dashboards::Resolver.flatten(payload["views"].flat_map { |v| [ *v["badges"], *Array(v["sections"]).flat_map { _1["widgets"] } ] }).select { _1["type"] == "camera" }
  def app_device(lite) = within(tenant) { PanelDevice.create!(key: "app:instalacao-tv1", kind: "app", name: "TV da sala", camera_lite: lite, user: user) }
  def app_headers = auth_headers(user).merge("X-MA-Device" => "instalacao-tv1")

  describe "aparelho (PanelDevice)" do
    it "nasce sem o modo leve; o formulário liga e desliga e a auditoria registra" do
      login
      get "/configuracoes/paineis/aparelhos"
      expect(response.body).to include("Modo leve de câmeras", "Para aparelho fraco (TV box, Fire TV, tablet antigo)")
      post "/configuracoes/paineis/aparelhos", params: { panel_device: { name: "Fire TV" } }
      device = within(tenant) { PanelDevice.last }
      expect(device.camera_lite).to be(false)

      patch "/configuracoes/paineis/aparelhos/#{device.id}", params: { panel_device: { name: "Fire TV", camera_lite: "1" } }
      expect(device.reload.camera_lite).to be(true)
      get "/configuracoes/paineis/aparelhos"
      expect(response.body).to include("modo leve de câmeras")
      audit = AuditEvent.where(auditable_type: "PanelDevice", action: "update").last
      expect(audit.details.to_s).to include("camera_lite")

      patch "/configuracoes/paineis/aparelhos/#{device.id}", params: { panel_device: { name: "Fire TV", camera_lite: "0" } }
      expect(device.reload.camera_lite).to be(false)
    end

    it "o app chega à chave pela tela do servidor" do
      app_device(true)
      get "/api/v1/screen", params: { path: "/configuracoes/paineis/aparelhos" }, headers: app_headers
      expect(response.body).to include("Modo leve de câmeras", "TV da sala")
    end
  end

  describe "widget camera: mode" do
    it "aceita live e still e recusa o resto" do
      ok = ->(m) { Dashboards::Widgets::CameraWidget.errors({ "type" => "camera", "mode" => m }) }
      expect(ok.call("live")).to be_empty
      expect(ok.call("still")).to be_empty
      expect(ok.call("foto")).to eq([ "mode precisa ser live ou still" ])
      I18n.with_locale(:en) { expect(ok.call(1)).to eq([ "mode must be live or still" ]) }
      expect(Dashboards::Widgets::CameraWidget.schema_props["mode"]).to eq("type" => "string", "enum" => %w[live still])
    end

    it "o formulário grava mode só quando é still" do
      attrs = ->(p) { Dashboards::Widgets::CameraWidget.attrs(ActionController::Parameters.new(p.merge("bind" => cam.id)).permit!) }
      expect(attrs.call("mode" => "still")).to include("mode" => "still")
      expect(attrs.call("mode" => "live")).not_to have_key("mode")
      expect(attrs.call({})).not_to have_key("mode")
    end

    it "widget still sem aparelho: still com 5 s (ou o intervalo dele); os outros como hoje" do
      widgets[0]["mode"] = "still"
      widgets[1]["mode"] = "still"
      within(tenant) { dashboard.publish!(defn, author: user) }
      get "/api/v1/dashboards/#{dashboard.id}", headers: auth_headers(user)
      by_id = cams(data).index_by { _1["id"] }
      expect(by_id["c-auto"]).to include("mode" => "still", "snapshot_interval" => 5, "autoplay" => true)
      expect(by_id["c-int"]).to include("mode" => "still", "snapshot_interval" => 30)
      expect(by_id["c-pilha"]).not_to have_key("mode")

      login
      get "/paineis/#{dashboard.id}"
      expect(response.body).to include('data-camera-still-value="true"')
      expect(response.body.scan('data-camera-still-value="true"').size).to eq(2)
    end
  end

  describe "API do app" do
    it "sem aparelho e com o modo leve desligado: a mesma resposta de hoje" do
      get "/api/v1/dashboards/#{dashboard.id}", headers: auth_headers(user)
      plain = response.parsed_body
      expect(cams(plain["data"]).map { _1.key?("mode") }.uniq).to eq([ false ])
      get "/api/v1/sites/#{site.id}/cameras", headers: auth_headers(user)
      plain_cams = response.parsed_body
      expect(plain_cams).not_to have_key("meta")

      app_device(false)
      get "/api/v1/dashboards/#{dashboard.id}", headers: app_headers
      expect(response.parsed_body).to eq(plain)
      get "/api/v1/dashboards/#{dashboard.id}", params: { lazy: 1 }, headers: app_headers
      expect(cams(data).map { _1.key?("mode") }.uniq).to eq([ false ])
      get "/api/v1/sites/#{site.id}/cameras", headers: app_headers
      expect(response.parsed_body).to eq(plain_cams)
    end

    it "aparelho em modo leve: todas as câmeras em still (também na pilha e na visão pedida), sem sujar o cache" do
      app_device(true)
      get "/api/v1/dashboards/#{dashboard.id}", headers: app_headers
      expect(cams(data).map { [ _1["id"], _1["mode"], _1["snapshot_interval"] ] })
        .to contain_exactly([ "c-auto", "still", 5 ], [ "c-int", "still", 30 ], [ "c-pilha", "still", 5 ], [ "c-outra", "still", 5 ])

      get "/api/v1/dashboards/#{dashboard.id}", params: { lazy: 1 }, headers: app_headers
      expect(cams(data).map { _1["mode"] }.uniq).to eq([ "still" ])
      get "/api/v1/dashboards/#{dashboard.id}", params: { lazy: 1, view: "outra" }, headers: app_headers
      expect(cams(data).map { [ _1["id"], _1["mode"] ] }).to eq([ %w[c-outra still] ])

      # O mesmo papel sem o aparelho continua no ao vivo (a troca não entra no cache por papel).
      get "/api/v1/dashboards/#{dashboard.id}", params: { lazy: 1 }, headers: auth_headers(user)
      expect(cams(data).map { _1.key?("mode") }.uniq).to eq([ false ])

      get "/api/v1/sites/#{site.id}/cameras", headers: app_headers
      expect(response.parsed_body["meta"]).to eq("camera_mode" => "still", "snapshot_interval" => 5)
      expect(data.map { _1["id"] }).to eq([ cam.id ])
    end
  end

  describe "web" do
    def lite_cookie!(lite)
      login
      post "/configuracoes/paineis/aparelhos", params: { panel_device: { name: "Silk", camera_lite: lite ? "1" : "0" } }
    end

    it "sem modo leve: painel, quadro do widget e /cameras com os atributos de hoje" do
      lite_cookie!(false)
      get "/paineis/#{dashboard.id}"
      expect(response.body).not_to include("data-camera-still-value")
      expect(response.body).to include('data-camera-autoplay-value="true"', 'data-camera-autoplay-max-value="8"', 'data-camera-interval-value="30"')
      get "/paineis/#{dashboard.id}/w/c-auto"
      expect(response.body).to include('data-camera-autoplay-value="true"')
      expect(response.body).not_to include("data-camera-still-value")
      get "/cameras", params: { site_id: site.id }
      expect(response.body).to include('data-camera-autoplay-value="true"', 'data-camera-interval-value="10"')
      expect(response.body).not_to include("data-camera-still-value")
      get "/cameras/#{cam.id}"
      expect(response.body).not_to include("data-camera-still-value")
    end

    it "aparelho em modo leve: tudo na foto, sem autoplay, e a página da câmera abre só ela" do
      lite_cookie!(true)
      get "/paineis/#{dashboard.id}"
      expect(response.body.scan('data-camera-still-value="true"').size).to eq(3)
      expect(response.body).not_to include('data-camera-autoplay-value="true"')
      expect(response.body).to include('data-camera-interval-value="5"', 'data-camera-interval-value="30"')
      get "/"
      expect(response.body).to include('data-camera-still-value="true"')
      get "/paineis/#{dashboard.id}/w/c-auto"
      expect(response.body).to include('data-camera-still-value="true"', 'data-camera-autoplay-value="false"')

      get "/cameras", params: { site_id: site.id }
      expect(response.body).to include('data-camera-still-value="true"', 'data-camera-autoplay-value="false"', 'data-camera-interval-value="5"')
      get "/cameras/#{cam.id}"
      expect(response.body).to include('data-camera-still-value="true"', 'data-camera-autoplay-value="true"')
    end
  end

  it "o formulário do widget tem a escolha do modo (Ao vivo marcado no widget de hoje)" do
    login
    get "/paineis/#{dashboard.id}/w/c-auto/ajustes"
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('name="widget[mode]"', "Foto atualizada", "Ao vivo")
    expect(response.body).to match(/value="live"[^>]*checked|checked[^>]*value="live"/)
  end
end
