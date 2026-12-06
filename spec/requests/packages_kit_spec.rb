require "rails_helper"

# Kits de instalação (issues#129): o de-para na prévia da web (e no app pela
# tela do servidor) e na API (preview, create e update com `fields`).
RSpec.describe "Pacotes: kits (web e API)" do
  let(:user) { create(:user, role: "owner") }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let!(:gate) { within(tenant) { create(:point, site: site, device: create(:device, site: site, name: "Garagem"), name: "Sensor do portão", capability: "contact", value: false) } }
  let!(:pump) { within(tenant) { create(:point, site: site, device: create(:device, site: site, name: "Piscina"), name: "Bomba", capability: "onoff", value: false) } }
  let!(:lamp) { within(tenant) { create(:point, site: site, device: create(:device, site: site, name: "Sala"), name: "Luz", capability: "onoff", value: false) } }
  let(:kit) { JSON.parse(file_fixture("kit_casa_portao_piscina_cameras.json").read) }
  let(:url) { "https://exemplo.com/kit.json" }

  before { stub_request(:get, url).to_return(body: kit.to_json) }

  def sign_in(u = user) = post("/entrar", params: { email: u.email, password: "12345678" })

  describe "web" do
    before { sign_in }

    it "mostra o de-para com a sugestão, refaz o plano ao trocar e instala com os valores" do
      post "/locais/#{site.id}/pacotes/previa", params: { url: url }
      expect(response).to have_http_status(:ok)
      body = response.body
      expect(body).to include("Quem faz cada papel", "Portão", "Bomba da piscina", "Refazer o plano", "Instalar não aciona nada")
      expect(body).to include("Nenhum aparelho com câmera neste local") # o papel sem aparelho compatível explica o que falta
      expect(body).to match(/<option selected="selected" value="#{pump.id}">/)
      expect(body).to include('data-turbo="false"') # a prévia responde 200 a um POST: o Turbo só aceita redirect
      get "/locais/#{site.id}/pacotes"
      expect(Nokogiri::HTML(response.body).at_css("form[action='/locais/#{site.id}/pacotes/previa']")["data-turbo"]).to eq("false")

      post "/locais/#{site.id}/pacotes/previa", params: { url: url, fields_sent: "1", fields: { portao: "", bomba: lamp.id } }
      expect(response.body).to include("Escolha quem faz: Portão.")
      expect(response.body).not_to include("Instalar não aciona nada")
      expect(response.body).to match(/<option selected="selected" value="#{lamp.id}">/)

      post "/locais/#{site.id}/pacotes/instalar", params: { url: url, fields_sent: "1", fields: { portao: "", bomba: pump.id } }
      expect(flash[:alert]).to include("Portão")
      expect(within(tenant) { site.packages.count }).to eq(0)

      post "/locais/#{site.id}/pacotes/previa", params: { url: url, fields_sent: "1", fields: { portao: gate.id, bomba: pump.id }, install: "1" }
      package = within(tenant) { site.packages.find_by!(key: "casa-portao-piscina-cameras") }
      expect(package.field_values).to eq("portao" => gate.id, "bomba" => pump.id)
      expect(within(tenant) { Command.count }).to eq(0)
      follow_redirect!
      expect(response.body).to include("Horário do filtro", "Saindo de casa", "Regra de alerta")

      get "/pacotes/#{package.id}/verificar"
      expect(response.body).to include("Os papéis já escolhidos continuam valendo")
      within(tenant) do
        a = site.automations.find(package.ref("automation", "horario-filtro")["id"])
        a.publish!(a.definition.deep_dup.tap { |d| d["triggers"].first["at"] = "07:00" })
      end
      get "/pacotes/#{package.id}"
      expect(response.body).to include("Saem também as automações que você mudou depois de instalar: Horário do filtro.")
      delete "/pacotes/#{package.id}"
      expect(within(tenant) { [ site.automations.count, site.scenes.count, site.alert_rules.count ] }).to eq([ 0, 0, 0 ])
    end

    it "o plano mostra os scripts e o motivo de quem saiu em cascata; a página do pacote abre o script" do
      noite_url = "https://exemplo.com/modo-noite.json"
      stub_request(:get, noite_url).to_return(body: file_fixture("kit_modo_noite.json").read)
      post "/locais/#{site.id}/pacotes/previa", params: { url: noite_url, fields_sent: "1", fields: { luz: "" } }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Boa noite", "Script", "Depende de script Apagar a sala, que ficou de fora.", "os scripts não são executados")

      post "/locais/#{site.id}/pacotes/previa", params: { url: noite_url, fields_sent: "1", fields: { luz: lamp.id }, install: "1" }
      package = within(tenant) { site.packages.find_by!(key: "modo-noite") }
      boa = package.ref("script", "boa-noite")["id"]
      get "/pacotes/#{package.id}"
      expect(response.body).to include("Boa noite", "/automacoes/#{boa}/editar")
      within(tenant) do
        s = site.scripts.find(boa)
        s.publish!(s.definition.deep_dup.tap { |d| d["actions"].last["title"] = "Minha casa" })
      end
      get "/pacotes/#{package.id}"
      expect(response.body).to include("Saem também as automações e os scripts que você mudou depois de instalar: Boa noite.")
    end

    it "no app pela tela do servidor (AppScreen): papéis como campos, refazer o plano e instalar" do
      app = ->(fields) { post("/api/v1/screen", params: { path: "/locais/#{site.id}/pacotes/previa", method: "post", fields: fields }, headers: auth_headers(user), as: :json) }
      app.([ [ "url", url ] ])
      expect(response.parsed_body.dig("meta", "status")).to eq(200)
      blocks = response.parsed_body.dig("data", "page").to_json
      expect(blocks).to include("Quem faz cada papel", "\"name\":\"fields[bomba]\"", "\"value\":\"#{pump.id}\"", "Refazer o plano", "\"name\":\"install\"")
      app.([ [ "url", url ], [ "fields_sent", "1" ], [ "fields[portao]", "" ], [ "fields[bomba]", pump.id ] ])
      expect(response.parsed_body.dig("data", "page").to_json).to include("Escolha quem faz: Portão.")
      app.([ [ "url", url ], [ "fields_sent", "1" ], [ "fields[portao]", gate.id ], [ "fields[bomba]", pump.id ], [ "install", "1" ] ])
      expect(within(tenant) { site.packages.find_by!(key: "casa-portao-piscina-cameras").field_values }).to eq("portao" => gate.id, "bomba" => pump.id)
      expect(within(tenant) { Command.count }).to eq(0)
    end
  end

  describe "API" do
    let(:headers) { auth_headers(user) }

    it "prévia com papéis e sugestão, instalação com fields e atualização reaproveitando o de-para" do
      post "/api/v1/sites/#{site.id}/packages/preview", params: { url: url }, headers: headers, as: :json
      expect(data["errors"]).to eq([])
      bomba = data["fields"].find { |f| f["key"] == "bomba" }
      expect(bomba).to include("label" => "Bomba da piscina", "kind" => "point", "required" => true, "suggestion" => pump.id)
      expect(bomba["options"]).to include({ "id" => lamp.id, "name" => "Luz · Sala" })
      expect(data["fields"].find { |f| f["key"] == "cameras" }).to include("kind" => "points", "required" => false, "options" => [])
      expect(data["plan"].find { |i| i["key"] == "saindo-de-casa" }).to include("type" => "scene", "action" => "add")

      post "/api/v1/sites/#{site.id}/packages/preview", params: { url: url, fields: { portao: "" } }, headers: headers, as: :json
      expect(data["errors"]).to eq([ "Escolha quem faz: Portão." ])

      post "/api/v1/sites/#{site.id}/packages", params: { url: url, fields: { portao: "", bomba: pump.id } }, headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_content)
      expect(json["error"]["message"]).to include("Portão")

      post "/api/v1/sites/#{site.id}/packages", params: { url: url, fields: { portao: gate.id, bomba: lamp.id } }, headers: headers, as: :json
      expect(response).to have_http_status(:created)
      expect(data["field_values"]).to eq("portao" => gate.id, "bomba" => lamp.id)
      id = data["id"]

      kit["version"] = "1.1.0"
      stub_request(:get, url).to_return(body: kit.to_json)
      patch "/api/v1/packages/#{id}", headers: headers, as: :json
      expect(data).to include("version" => "1.1.0", "field_values" => { "portao" => gate.id, "bomba" => lamp.id }) # o guardado, não a sugestão
      patch "/api/v1/packages/#{id}", params: { fields: { bomba: pump.id } }, headers: headers, as: :json
      expect(data["field_values"]).to eq("portao" => gate.id, "bomba" => pump.id)
      expect(within(tenant) { Command.count }).to eq(0)
    end

    it "kit com script e itens ligados (issues#150): plano com os scripts e o motivo da poda, instalação com os ids certos" do
      noite = JSON.parse(file_fixture("kit_modo_noite.json").read)
      noite_url = "https://exemplo.com/modo-noite.json"
      stub_request(:get, noite_url).to_return(body: noite.to_json)

      post "/api/v1/sites/#{site.id}/packages/preview", params: { url: noite_url, fields: { luz: "" } }, headers: headers, as: :json
      expect(data["errors"]).to eq([])
      by = data["plan"].index_by { |i| i["key"] }
      expect(by["apagar"]).to include("type" => "script", "type_label" => "Script", "action" => "skip")
      expect(by["boa-noite"]).to include("type" => "script", "action" => "skip", "reason" => "depende de script Apagar a sala, que ficou de fora")
      expect(by["virou-noite"]).to include("action" => "skip", "reason" => "depende de script Boa noite, que ficou de fora")
      expect(by["noite"]).to include("action" => "add").and(satisfy { |i| !i.key?("reason") })

      post "/api/v1/sites/#{site.id}/packages/preview", params: { url: noite_url, fields: { luz: lamp.id } }, headers: headers, as: :json
      expect(data["plan"].pluck("action").uniq).to eq(%w[add])

      post "/api/v1/sites/#{site.id}/packages", params: { url: noite_url, fields: { luz: lamp.id } }, headers: headers, as: :json
      expect(response).to have_http_status(:created)
      refs = data["installed"].index_by { |r| "#{r['type']}:#{r['key']}" }
      expect(data["installed"].pluck("type")).to eq(%w[helper script script dashboard scene automation alert_rule])
      within(tenant) do
        boa = site.scripts.find(refs["script:boa-noite"]["id"])
        expect(refs["script:boa-noite"]["point_id"]).to eq(Scripts.point_for(boa).id)
        expect(boa.definition["actions"].first["script"]).to eq(refs["script:apagar"]["id"])
        auto = site.automations.find(refs["automation:virou-noite"]["id"])
        expect(auto.definition["triggers"].first["point"]).to eq(refs["helper:modo"]["id"])
        expect(auto.definition["actions"].pluck("scene", "script")).to eq([ [ refs["scene:noite"]["id"], nil ], [ nil, boa.id ] ])
        board = site.dashboards.find(refs["dashboard:painel-noite"]["id"])
        expect(board.definition["views"].first["sections"].first["widgets"].pluck("bind")).to eq([ refs["script:boa-noite"]["point_id"], refs["helper:modo"]["id"] ])
        expect([ Command.count, AutomationRun.count ]).to eq([ 0, 0 ])
      end

      delete "/api/v1/packages/#{data['id']}", headers: headers, as: :json
      expect(within(tenant) { [ site.scripts.count, Point.where(capability: "script").count ] }).to eq([ 0, 0 ])
    end

    it "permissão como hoje: sem papel no local = 404; leitor não instala" do
      outsider = create(:user, role: "owner")
      post "/api/v1/sites/#{site.id}/packages/preview", params: { url: url, fields: { portao: gate.id } }, headers: auth_headers(outsider), as: :json
      expect(response).to have_http_status(:not_found)

      viewer = within(tenant) { create(:user, tenant: tenant, role: "member").tap { |u| create(:site_membership, site: site, user: u, role: "viewer") } }
      post "/api/v1/sites/#{site.id}/packages", params: { url: url, fields: { portao: gate.id, bomba: pump.id } }, headers: auth_headers(viewer), as: :json
      expect(response.status).to be_in([ 403, 404 ])
      expect(within(tenant) { site.packages.count }).to eq(0)
    end
  end
end
