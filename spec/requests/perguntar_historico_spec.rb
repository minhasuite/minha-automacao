require "rails_helper"

# issues#135: o card "Perguntar à casa" (web e app) e o "Falar com a casa" padrão respondem sobre o
# histórico pelo mesmo Ai::Ask, com o papel de quem pergunta, sem mudar o contrato da API.
RSpec.describe "Perguntar à casa: histórico (web, API e Assist)" do
  let(:owner) { create(:user, name: "Dona Teste") }
  let(:tenant) { owner.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa Teste") } }
  let!(:gate) { within(tenant) { create(:point, site: site, device: create(:device, site: site, name: "Motor Teste"), name: "Portão", key: "garagem.portao") } }

  def fake!(*answers)
    seen = []
    klass = Class.new(Ai::Providers::Base) do
      describe key: "falso_hist", label: "IA falsa", default_model: "f-1", capabilities: %i[text structured], key_required: false, local: true
      define_method(:complete) do |system:, user:, schema:, **|
        seen << { system: system, user: user, schema: schema }
        Ai::Providers::Base::Result.new(data: answers.shift || { "say" => "fim", "calls" => [] }, usage: { input: 1, output: 1 })
      end
    end
    stub_const("Ai::Providers::FalsoHist", klass)
    stub_const("Ai::PROVIDERS", Ai::PROVIDERS + %w[FalsoHist])
    within(tenant) { AiAccount.create!(provider: "falso_hist") }
    seen
  end

  def history_answers
    [ { "say" => "", "calls" => [ { "tool" => "conexao", "args" => { q: "portão", period: "24h" }.to_json } ] },
      { "say" => "O portão ficou sem sinal às 02:10 e voltou às 03:40.", "calls" => [] } ]
  end

  before do
    within(tenant) do
      Event.create!(site: site, point: gate, kind: "quality", payload: { "from" => "good", "to" => "unavailable" }, at: 3.hours.ago)
      Event.create!(site: site, point: gate, kind: "quality", payload: { "from" => "unavailable", "to" => "good" }, at: 2.hours.ago)
    end
  end

  it "API do app: pergunta de histórico devolve {answer, provider, model} como antes, com o papel da pessoa" do
    seen = fake!(*history_answers)
    expect(Ai::Ask).to receive(:response).with(hash_including(role: "owner")).and_call_original
    post "/api/v1/sites/#{site.id}/ask", params: { question: "Quando o portão ficou sem sinal?" }, headers: auth_headers(owner)
    expect(response).to have_http_status(:ok)
    expect(data).to eq("answer" => "O portão ficou sem sinal às 02:10 e voltou às 03:40.", "provider" => "IA falsa", "model" => "f-1")
    expect(seen.last[:user]).to include("Ferramenta conexao", "2 registros")
    expect(within(tenant) { AiCall.order(:created_at).pluck(:source) }).to eq(%w[pergunta historico])
  end

  it "API com chave de integração: usa o papel mínimo (guest), não o de quem emitiu" do
    fake!({ "say" => "Nada.", "calls" => [] })
    key = within(tenant) { ServiceApiKey.issue(owner, name: "Teste", scopes: %w[read], site_ids: [ site.id ]).last }
    expect(Ai::Ask).to receive(:response).with(hash_including(role: "guest")).and_call_original
    post "/api/v1/sites/#{site.id}/ask", params: { question: "O que mudou?" }, headers: { "X-Api-Key" => key }
    expect(data["answer"]).to eq("Nada.")
  end

  it "API: limite do mês vira 503 como antes" do
    fake!
    within(tenant) { tenant.update!(settings: { "ai" => { "limit_calls" => 0 } }) }
    post "/api/v1/sites/#{site.id}/ask", params: { question: "O que mudou?" }, headers: auth_headers(owner)
    expect(response).to have_http_status(:service_unavailable)
    expect(json.dig("error", "code")).to eq("ai_unavailable")
  end

  it "card do painel na web: responde a pergunta de histórico com o papel da pessoa" do
    fake!(*history_answers)
    post "/entrar", params: { email: owner.email, password: "12345678" }
    expect(Ai::Ask).to receive(:response).with(hash_including(role: "owner")).and_call_original
    post "/perguntar/painel", params: { site_id: site.id, frame: "ask_w-1", question: "Quando o portão ficou sem sinal?" }
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("O portão ficou sem sinal às 02:10 e voltou às 03:40.", "IA falsa")
  end

  it "\"Falar com a casa\" padrão (agente local): cai no Ai::Ask com o papel de quem fala" do
    seen = fake!(*history_answers)
    r = within(tenant) { Assist.call(site: site, user: owner, text: "quando o portão ficou sem sinal") }
    expect(r).to include("intent" => "ask", "text" => "O portão ficou sem sinal às 02:10 e voltou às 03:40.")
    expect(seen.last[:user]).to include("Ferramenta conexao")
  end
end
