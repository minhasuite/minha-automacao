require "rails_helper"

# Criar automação por frase (issues#136): Automations::Compose com a IA da
# instalação (provedor falso, sem rede), a tela "Descreva a automação" e o
# POST /api/v1/sites/:site_id/automations/compose.
RSpec.describe "Automações por frase" do
  let(:user) { create(:user) }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa", latitude: -15.79, longitude: -47.88) } }
  let!(:device) { within(tenant) { create(:device, site: site, name: "Quadro 192.168.0.10") } }
  let!(:terraco) { within(tenant) { create(:point, device: device, name: "Terraço", key: "area.terraco", value: false) } }
  let!(:pisca) { within(tenant) { create(:point, device: device, name: "Pisca", key: "area.pisca", value: false) } }
  let!(:temp) { within(tenant) { create(:point, device: device, name: "Temperatura", key: "sala.temp", capability: "measure", writable: false, value: 31.5) } }
  let(:answer) do
    { "name" => "Terraço ao escurecer", "conditions" => [],
      "triggers" => [ block("sun", "event" => "sunset") ],
      "actions" => [ block("command", "point" => terraco.id, "command" => "on"), block("command", "point" => pisca.id, "command" => "on") ] }
  end

  def block(type, fields = {}) = { "type" => type, "fields_json" => fields.to_json }

  # Provedor de IA falso (sem rede), registrado como plugin; `seen` guarda o que foi pedido.
  def fake_ai!(reply, capabilities: %i[text structured])
    seen = []
    klass = Class.new(Ai::Providers::Base) do
      describe key: "eco", label: "Eco de teste", default_model: "eco-1", capabilities: capabilities, key_required: false
      define_method(:complete) do |model:, system:, user:, schema:, **|
        seen << { system: system, user: user, schema: schema }
        data = reply.is_a?(Hash) && schema ? reply : (reply.is_a?(Hash) ? "Claro! #{reply.to_json} pronto" : reply)
        Ai::Providers::Base::Result.new(data: data, usage: { input: 10, output: 5 })
      end
    end
    stub_const("Ai::Providers::Eco", klass)
    stub_const("Ai::PROVIDERS", Ai::PROVIDERS + %w[Eco])
    within(tenant) { AiAccount.find_or_create_by!(provider: "eco") }
    seen
  end

  def compose(text = "quando escurecer, acenda o terraço e o pisca") = within(tenant) { Automations::Compose.call(site, text, user: user) }
  def count = within(tenant) { Automation.count }

  describe Automations::Compose do
    it "a frase vira gatilho sol (pôr do sol) e duas ações ligar, só com o catálogo e os pontos do local" do
      seen = fake_ai!(answer)
      result = compose
      expect(result.name).to eq("Terraço ao escurecer")
      expect(result.dropped).to eq([])
      expect(result.draft).to eq("triggers" => [ { "type" => "sun", "event" => "sunset" } ], "conditions" => [],
                                 "actions" => [ { "type" => "command", "point" => terraco.id, "command" => "on" },
                                                { "type" => "command", "point" => pisca.id, "command" => "on" } ])
      expect(within(tenant) { Automations::Dsl.errors(result.draft, site) }).to eq([])

      prompt = seen.sole[:user]
      expect(prompt).to include("quando escurecer", terraco.id, "Terraço", "sun: Sol", "command: Comandar ponto", "on/off", "normal")
      expect(prompt).not_to include("192.168.0.10") # nome com IP sai mascarado
      expect(prompt).not_to include("31.5") # valor de leitura nunca vai
      expect(seen.sole[:schema]).to be_present
      expect(within(tenant) { AiCall.sole }).to have_attributes(source: "compor_automacao", provider: "eco", status: "ok")
    end

    it "id inventado, tipo inexistente e campo desconhecido saem e entram em dropped" do
      fake_ai!(answer.merge("actions" => answer["actions"] + [ block("command", "point" => "nao-existe", "command" => "on"), block("foguete", "x" => 1),
                                                                block("command", "point" => temp.id, "command" => "on"),
                                                                block("command", "point" => pisca.id, "command" => "on", "cor" => "azul") ],
                            "conditions" => [ block("time", "after" => "25:99") ]))
      result = compose
      expect(result.draft["actions"].size).to eq(2)
      expect(result.draft["conditions"]).to eq([])
      expect(result.dropped).to contain_exactly("Comandar ponto", "foguete", "Comandar ponto (Temperatura)", "Comandar ponto (Pisca)", "Janela de horário")
    end

    it "sem saída estruturada lê o JSON do texto" do
      seen = fake_ai!(answer, capabilities: %i[text])
      expect(compose.draft["actions"].size).to eq(2)
      expect(seen.sole[:schema]).to be_nil
      expect(seen.sole[:user]).to include("Formato:")
    end

    it "sem IA, limite, IA falhando, resposta inválida, sombra ou sem gatilho e ação: erro claro" do
      expect { compose }.to raise_error(Automations::Compose::Error, /Configurações → IA/) { |e| expect(e.reason).to eq(:no_ai) }
      expect { compose(" ") }.to raise_error(Automations::Compose::Error, /Descreva/)

      fake_ai!("não sei montar isso")
      expect { compose }.to raise_error(Automations::Compose::Error, /fora do formato/)
      fake_ai!({ "nome" => "x" })
      expect { compose }.to raise_error(Automations::Compose::Error, /fora do formato/)
      fake_ai!(answer.merge("actions" => [ block("command", "point" => "inventado", "command" => "on") ]))
      expect { compose }.to raise_error(Automations::Compose::Error, /gatilho e uma ação/)

      allow(Ai::Request).to receive(:call).and_raise(Ai::Request::LimitReached, "Limite do mês atingido.")
      expect { compose }.to raise_error(Automations::Compose::Error, /Limite do mês/)
      allow(Ai::Request).to receive(:call).and_raise(Ai::Client::Error, "O provedor não respondeu.")
      expect { compose }.to raise_error(Automations::Compose::Error, /não respondeu/)
      allow(Ai::Request).to receive(:call).and_call_original
      expect { Shadow.within(site_id: site.id) { compose } }.to raise_error(Automations::Compose::Error, /sombra/i)
      expect(count).to eq(0)
    end
  end

  describe "web" do
    def sign_in(u = user) = post("/entrar", params: { email: u.email, password: "12345678" })

    before { sign_in }

    it "o campo aparece na lista e em Nova; a frase cria a automação desligada só com rascunho" do
      get "/locais/#{site.id}/automacoes"
      expect(response.body).to include("Descreva a automação", "Gerar rascunho", "/locais/#{site.id}/automacoes/compor")
      get "/locais/#{site.id}/automacoes/nova"
      expect(response.body).to include("Descreva a automação", "Ou comece em branco", 'name="from" value="nova"')

      fake_ai!(answer.merge("actions" => answer["actions"] + [ block("command", "point" => "nao-existe", "command" => "on") ]))
      expect(Points::Command).not_to receive(:call)
      post "/locais/#{site.id}/automacoes/compor", params: { text: "quando escurecer, acenda o terraço e o pisca", from: "nova" }
      a = within(tenant) { Automation.sole }
      expect(response).to redirect_to("/automacoes/#{a.id}/editar")
      expect(flash[:notice]).to include("Rascunho criado", "Ficou de fora: Comandar ponto")
      blank = within(tenant) { site.automations.new }
      expect(a).to have_attributes(name: "Terraço ao escurecer", kind: "automation", enabled: false, version: blank.version, definition: blank.definition)
      expect(a.draft["actions"].pluck("point")).to eq([ terraco.id, pisca.id ])
      expect(within(tenant) { [ Command.count, AutomationRun.count, a.versions.count ] }).to eq([ 0, 0, 0 ])
      follow_redirect!
      expect(response.body).to include("Terraço ao escurecer", "Publicar")
    end

    it "sem IA volta para a tela de origem com o motivo, o link e o texto, sem criar nada" do
      post "/locais/#{site.id}/automacoes/compor", params: { text: "acenda o terraço", from: "nova" }
      expect(response).to redirect_to("/locais/#{site.id}/automacoes/nova")
      expect(flash[:alert]).to include("Configurações → IA")
      follow_redirect!
      expect(response.body).to include("Configurar a IA", "/configuracoes/ia", "acenda o terraço")
      post "/locais/#{site.id}/automacoes/compor", params: { text: "acenda o terraço", from: "lista" }
      expect(response).to redirect_to("/locais/#{site.id}/automacoes")
      expect(count).to eq(0)
    end

    it "abaixo de técnico não vê o campo nem compõe" do
      resident = create(:user, tenant: tenant, role: "member").tap { |u| within(tenant) { create(:site_membership, site: site, user: u, role: "resident") } }
      modo_completo!(resident)
      sign_in(resident)
      get "/locais/#{site.id}/automacoes"
      expect(response.body).not_to include("Descreva a automação")
      fake_ai!(answer)
      post "/locais/#{site.id}/automacoes/compor", params: { text: "acenda" }
      expect(count).to eq(0)
    end
  end

  describe "API" do
    let(:url) { "/api/v1/sites/#{site.id}/automations/compose" }

    it "cria com rascunho e devolve full + dropped" do
      fake_ai!(answer.merge("triggers" => answer["triggers"] + [ block("sun", "event" => "meio-dia") ]))
      post url, params: { text: "quando escurecer, acenda o terraço e o pisca" }, headers: auth_headers(user), as: :json
      expect(response).to have_http_status(:created)
      data = response.parsed_body["data"]
      expect(data).to include("name" => "Terraço ao escurecer", "enabled" => false, "version" => 0, "has_draft" => true, "dropped" => [ "Sol" ])
      expect(data["draft"]["triggers"]).to eq([ { "type" => "sun", "event" => "sunset" } ])
      expect(within(tenant) { [ Command.count, AutomationRun.count ] }).to eq([ 0, 0 ])
    end

    it "sem papel no local 404, abaixo de técnico negado, sem IA 422; em erro nada é criado" do
      fake_ai!(answer)
      other = create(:user)
      post url, params: { text: "acenda" }, headers: auth_headers(other), as: :json
      expect(response).to have_http_status(:not_found)

      resident = create(:user, tenant: tenant, role: "member").tap { |u| within(tenant) { create(:site_membership, site: site, user: u, role: "resident") } }
      post url, params: { text: "acenda" }, headers: auth_headers(resident), as: :json
      expect(response.status).to be_in([ 403, 404 ])

      within(tenant) { AiAccount.delete_all }
      post url, params: { text: "acenda" }, headers: auth_headers(user), as: :json
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to include("code" => "ai_not_configured")
      expect(response.parsed_body["error"]["message"]).to include("Configurações → IA")
      expect(count).to eq(0)
    end
  end
end
