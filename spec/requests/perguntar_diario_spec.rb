require "rails_helper"

# issues#153: "Perguntar sobre este período" no Diário (web e app). A pergunta leva a janela e os filtros abertos
# na tela; a IA os usa como padrão. A API do ask só ganha parâmetros opcionais e o GET logbook ganha meta.ask.
# Provedor sempre falso (stub_const): nada sai para um provedor de verdade.
RSpec.describe "Perguntar sobre o período do Diário" do
  include ActiveSupport::Testing::TimeHelpers

  let(:owner) { create(:user, name: "Dona Teste") }
  let(:tenant) { owner.tenant }
  let(:zone) { ActiveSupport::TimeZone["America/Sao_Paulo"] }
  let(:now) { zone.parse("2026-12-06 10:00") }
  let!(:site) { within(tenant) { create(:site, name: "Casa Teste") } }
  let!(:sala) { within(tenant) { create(:area, site: site, name: "Sala Teste") } }
  let!(:gate) { within(tenant) { create(:point, site: site, device: create(:device, site: site, name: "Motor Teste"), name: "Portão", key: "garagem.portao") } }
  let!(:lamp) { within(tenant) { create(:point, site: site, area: sala, device: create(:device, site: site, area: sala, name: "Interruptor Teste"), name: "Luz da sala", key: "sala.luz") } }

  around { |ex| travel_to(now) { ex.run } }

  def fake!(*answers)
    seen = []
    klass = Class.new(Ai::Providers::Base) do
      describe key: "falso_diario", label: "IA falsa", default_model: "f-1", capabilities: %i[text structured], key_required: false, local: true
      define_method(:complete) do |system:, user:, schema:, **|
        seen << { system: system, user: user }
        answer = answers.shift || { "say" => "fim", "calls" => [] }
        raise answer if answer.is_a?(Exception)

        Ai::Providers::Base::Result.new(data: answer, usage: { input: 1, output: 1 })
      end
    end
    stub_const("Ai::Providers::FalsoDiario", klass)
    stub_const("Ai::PROVIDERS", Ai::PROVIDERS + %w[FalsoDiario])
    within(tenant) { AiAccount.create!(provider: "falso_diario") }
    seen
  end

  def tool(name, args = {}) = { "say" => "", "calls" => [ { "tool" => name, "args" => args.to_json } ] }
  def say(text) = { "say" => text, "calls" => [] }
  def ask!(headers: auth_headers(owner), **params) = post("/api/v1/sites/#{site.id}/ask", params: { question: "O que houve?" }.merge(params), headers: headers)
  def quality!(point, to, at) = within(tenant) { Event.create!(site: site, point: point, kind: "quality", payload: { "from" => "good", "to" => to }, at: at) }

  describe "POST /api/v1/sites/:id/ask com o contexto do Diário" do
    before do
      quality!(gate, "unavailable", zone.parse("2026-12-02 03:00"))
      quality!(lamp, "unavailable", zone.parse("2026-12-05 22:00"))
      quality!(lamp, "good", zone.parse("2026-11-20 08:00")) # fora da janela da tela
    end

    it "sem contexto: o prompt e a resposta são os de antes" do
      seen = fake!(say("Tudo certo."))
      expect(Ai::Ask).to receive(:response).with(hash_including(logbook: nil)).and_call_original
      ask!
      expect(response).to have_http_status(:ok)
      expect(data).to eq("answer" => "Tudo certo.", "provider" => "IA falsa", "model" => "f-1")
      expect(seen.sole[:user]).not_to include("vendo o Diário")
      expect(seen.sole[:system]).not_to include("janela do Diário aberto na tela")
    end

    it "com período, área e busca: frase no prompt e o diario sem argumentos usa a janela e os filtros da tela" do
      seen = fake!(tool("diario"), say("A luz da sala caiu às 22:00."))
      ask!(period: "7d", area_id: sala.id, q: "luz", sources: %w[quality])
      expect(response).to have_http_status(:ok)
      expect(data["answer"]).to eq("A luz da sala caiu às 22:00.")
      expect(seen.first[:user]).to include("A pessoa está vendo o Diário de 29/11 10:00 a 06/12 10:00", "área Sala Teste", "tipos Conexão", "busca \"luz\"")
      expect(seen.first[:system]).to include("janela do Diário aberto na tela")
      out = seen.last[:user].split("Ferramenta diario").last
      expect(out).to include("({}): 1 registros de 29/11 10:00 a 06/12 10:00", "05/12 22:00 · Luz da sala")
      expect(out).not_to include("Portão", "20/11")
    end

    it "conexao sem q usa a busca da tela; a IA ainda consulta fora da janela se pedir" do
      seen = fake!(tool("conexao"), tool("diario", from: "2026-11-15T00:00", to: "2026-11-25T00:00", filtros: false), say("ok"))
      ask!(period: "24h", q: "portão")
      expect(response).to have_http_status(:ok)
      expect(seen[1][:user]).to include("Ferramenta conexao({}): nenhum registro de 05/12 10:00 a 06/12 10:00")
      expect(seen[2][:user]).to include("20/11 08:00 · Luz da sala")
    end

    it "365d: o padrão é os últimos 30 dias da janela e o prompt avisa o corte" do
      seen = fake!(tool("diario", q: "portão"), say("ok"))
      ask!(period: "365d")
      expect(seen.first[:user]).to include("de 06/11 10:00 a 06/12 10:00", "maior que 30 dias")
      expect(seen.last[:user]).to include("a janela da tela, cortada nos últimos 30 dias", "02/12 03:00 · Portão")
    end

    it "area_id de outro local é ignorado (nada daquela área no prompt nem no filtro)" do
      other = within(tenant) { create(:site, name: "Outra Casa") }
      far = within(tenant) { create(:area, site: other, name: "Área Distante") }
      seen = fake!(tool("diario"), say("ok"))
      ask!(period: "7d", area_id: far.id)
      expect(response).to have_http_status(:ok)
      expect(seen.first[:user]).to include("A pessoa está vendo o Diário").and(satisfy { |u| !u.include?("Área Distante") && !u.include?("filtrado") })
      expect(seen.last[:user]).to include("Luz da sala", "Portão")
    end

    it "convidado não leva fonte que não vê, nem pedindo; período e datas inválidos não quebram" do
      guest = create(:user, tenant: tenant, role: "member", name: "Convidado Teste")
      within(tenant) do
        create(:site_membership, site: site, user: guest, role: "guest")
        AuditEvent.create!(tenant_id: tenant.id, user_id: owner.id, action: "update", auditable_type: "Point", auditable_id: gate.id,
                           details: { "name" => "Portão" }, created_at: now - 2.hours)
        AuditEvent.create!(tenant_id: tenant.id, user_id: owner.id, action: "login", auditable_type: "User", auditable_id: owner.id,
                           details: { "via" => "web" }, created_at: now - 1.hour)
      end
      seen = fake!(tool("diario"), say("ok"))
      expect(Ai::Ask).to receive(:response).with(hash_including(role: "guest")).and_call_original
      ask!(headers: auth_headers(guest), period: "999x", from: "ontem", until: "2026-99-99", sources: %w[audit logins])
      expect(response).to have_http_status(:ok)
      expect(seen.first[:user]).not_to include("Cadastro", "Entradas")
      expect(seen.last[:user]).to include("Ferramenta diario").and(satisfy { |u| !u.include?("Alterado") && !u.include?("Entrou") })
    end

    it "chave de integração segue como guest, com o contexto" do
      fake!(say("Nada."))
      key = within(tenant) { ServiceApiKey.issue(owner, name: "Teste", scopes: %w[read], site_ids: [ site.id ]).last }
      expect(Ai::Ask).to receive(:response).with(hash_including(role: "guest", logbook: an_instance_of(Logbook::Filter))).and_call_original
      ask!(headers: { "X-Api-Key" => key }, period: "24h")
      expect(data["answer"]).to eq("Nada.")
    end

    it "erro do provedor continua 503" do
      fake!(Ai::Client::Error.new("fora do ar"))
      ask!(period: "7d")
      expect(response).to have_http_status(:service_unavailable)
      expect(json.dig("error", "code")).to eq("ai_unavailable")
    end
  end

  describe "GET /api/v1/sites/:id/logbook meta.ask" do
    it "sem IA e sem medição: ready e energy falsos" do
      get "/api/v1/sites/#{site.id}/logbook", headers: auth_headers(owner)
      expect(json.dig("meta", "ask")).to eq("ready" => false, "energy" => false)
      expect(json["meta"]).to include("next_before", "from", "sources")
    end

    it "com IA e medidor de potência: ready e energy verdadeiros" do
      fake!
      within(tenant) { create(:point, site: site, device: create(:device, site: site, name: "Tomada Teste"), name: "Potência", capability: "measure", unit: "W", device_class: "power", value: 9) }
      get "/api/v1/sites/#{site.id}/logbook", headers: auth_headers(owner)
      expect(json.dig("meta", "ask")).to eq("ready" => true, "energy" => true)
    end
  end

  describe "web: /diario" do
    before { post "/entrar", params: { email: owner.email, password: "12345678" } }

    it "sem IA: a caixa vira aviso com o caminho de Configurações → IA" do
      get "/diario", params: { site_id: site.id }
      expect(response.body).to include("Perguntar sobre este período", "IA não configurada", "Configurações → IA", "/configuracoes/ia")
      expect(response.body).not_to include("logbook_ask_q")
    end

    it "com IA: caixa acima da lista, sugestões fixas e a que cita a busca; a de energia só com medição" do
      fake!
      get "/diario", params: { site_id: site.id, q: "bomba" }
      body = response.body
      expect(body).to include("logbook_ask_q", "Quando bomba caiu e voltou?", "O que aconteceu de diferente neste período?",
                              "Algum aparelho ficou sem sinal?", "Quem mexeu em quê?")
      expect(body).not_to include("Como foi o consumo de energia?")
      expect(body.index("logbook_ask_q")).to be < body.index("Nada aconteceu neste período com esses filtros")
      within(tenant) { create(:point, site: site, device: create(:device, site: site, name: "Tomada Teste"), name: "Potência", capability: "measure", unit: "W", device_class: "power", value: 9) }
      get "/diario", params: { site_id: site.id }
      expect(response.body).to include("Como foi o consumo de energia?")
    end

    it "o toque na sugestão envia com o contexto da tela e a resposta volta só no frame da caixa" do
      seen = fake!(say("Nada de diferente."))
      expect(Ai::Ask).to receive(:response).with(hash_including(role: "owner", logbook: an_instance_of(Logbook::Filter))).and_call_original
      post "/perguntar/diario", params: { site_id: site.id, period: "30d", area_id: sala.id, question: "", suggestion: "O que aconteceu de diferente neste período?" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("id=\"logbook_ask\"", "Nada de diferente.", "O que aconteceu de diferente neste período?")
      expect(response.body).not_to include("id=\"logbook\"")
      expect(seen.sole[:user]).to include("de 06/11 10:00 a 06/12 10:00", "área Sala Teste")
    end

    it "pergunta vazia não chama a IA; erro do provedor vira aviso na caixa (422) e dá para tentar de novo" do
      fake!(Ai::Client::Error.new("Provedor fora do ar"))
      expect(Ai::Ask).not_to receive(:response)
      post "/perguntar/diario", params: { site_id: site.id, question: "  " }
      expect(response).to have_http_status(:ok)
      RSpec::Mocks.space.proxy_for(Ai::Ask).reset
      post "/perguntar/diario", params: { site_id: site.id, period: "7d", question: "O que houve?" }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Não deu para responder", "Provedor fora do ar", "A lista do Diário continua aqui embaixo.", "logbook_ask_q")
    end
  end
end
