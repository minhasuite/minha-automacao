require "rails_helper"

# issues#135: o "Perguntar à casa" (Ai::Ask) responde sobre o histórico do local por ferramentas só de
# leitura (Diário, conexão e energia), com as fontes do papel de quem pergunta e nunca as Entradas.
# Provedor sempre falso (stub_const): nenhuma chamada sai para um provedor de verdade.
RSpec.describe "Perguntar à casa: histórico" do
  include ActiveSupport::Testing::TimeHelpers

  let(:tenant) { create(:tenant) }
  let(:owner) { create(:user, tenant: tenant, role: "owner", name: "Dona Teste") }
  let(:zone) { ActiveSupport::TimeZone["America/Sao_Paulo"] }
  let(:now) { zone.parse("2026-12-06 10:00") }
  let(:site) { within(tenant) { create(:site, name: "Casa Teste") } }
  let(:area) { within(tenant) { create(:area, site: site, name: "Garagem") } }
  let(:gate_device) { within(tenant) { create(:device, site: site, area: area, name: "Motor Teste") } }
  let!(:gate) { within(tenant) { create(:point, site: site, device: gate_device, name: "Portão", key: "garagem.portao", value: false) } }
  let!(:lamp) { within(tenant) { create(:point, site: site, device: create(:device, site: site, name: "Interruptor Teste"), name: "Luz da sala", key: "sala.luz", value: true) } }

  around { |ex| travel_to(now) { ActsAsTenant.with_tenant(tenant) { ex.run } } }

  # Provedor falso: responde a lista em sequência (Hash = saída estruturada, String = texto, Exception = levanta).
  def fake!(*answers, capabilities: %i[text structured])
    seen = []
    klass = Class.new(Ai::Providers::Base) do
      describe key: "falso_hist", label: "IA falsa", default_model: "f-1", capabilities: capabilities, key_required: false
      define_method(:complete) do |system:, user:, schema:, **|
        seen << { system: system, user: user, schema: schema }
        answer = answers.shift || (schema ? { "say" => "fim", "calls" => [] } : "resposta em texto")
        raise answer if answer.is_a?(Exception)

        Ai::Providers::Base::Result.new(data: answer, usage: { input: 3, output: 2 })
      end
    end
    stub_const("Ai::Providers::FalsoHist", klass)
    stub_const("Ai::PROVIDERS", Ai::PROVIDERS + %w[FalsoHist])
    AiAccount.create!(provider: "falso_hist")
    seen
  end

  def call(tool, args) = { "tool" => tool, "args" => args.to_json }
  def ask(question = "O que aconteceu?", role: "owner") = Ai::Ask.response(site: site, question: question, role: role)
  def tools(role = "owner") = Ai::Ask::Tools.new(site: site, role: role, now: now)
  def quality!(point, from, to, at) = Event.create!(site: site, point: point, kind: "quality", payload: { "from" => from, "to" => to }, at: at)
  def change!(point, at, value) = Reading.insert_all!([ { point_id: point.id, at: at.utc, value: value } ])

  describe "laço de voltas" do
    it "pergunta do estado atual: responde sem ferramenta, 1 volta, 1 AiCall, com o contexto de hoje" do
      seen = fake!({ "say" => "Sim, a Luz da sala está ligada.", "calls" => [] })
      res = ask("A luz da sala está acesa?")
      expect(res.data).to eq("Sim, a Luz da sala está ligada.")
      expect(res).to have_attributes(provider: "falso_hist", model: "f-1", input_tokens: 3, output_tokens: 2)
      expect(seen.sole[:user]).to include("Luz da sala [sala.luz]", "Pergunta: A luz da sala está acesa?")
      expect(seen.sole[:schema]).to eq(Ai::Client.closed(Ai::Ask::SCHEMA))
      expect(seen.sole[:system]).to include("só de leitura", "diario", "conexao", "energia", "06/12/2026 10:00")
      expect(AiCall.sole).to have_attributes(source: "pergunta", status: "ok")
    end

    it "\"o que aconteceu ontem à noite?\": o Diário da janela, hora no fuso do local; as voltas depois da ferramenta contam como histórico" do
      change!(lamp, zone.parse("2026-12-05 22:15"), 1)
      quality!(gate, "good", "unavailable", zone.parse("2026-12-06 02:10"))
      change!(lamp, zone.parse("2026-12-05 12:00"), 0) # fora da janela
      seen = fake!({ "say" => "", "calls" => [ call("diario", from: "2026-12-05T18:00", to: "2026-12-06T06:00") ] },
                   { "say" => "Às 22:15 a luz da sala acendeu e às 02:10 o portão ficou sem sinal.", "calls" => [] })
      res = ask("O que aconteceu ontem à noite?")
      expect(res.data).to start_with("Às 22:15")
      expect(res).to have_attributes(input_tokens: 6, output_tokens: 4)
      out = seen.last[:user]
      expect(out).to include("Ferramenta diario", "2 registros de 05/12 18:00 a 06/12 06:00", "05/12 22:15 · Luz da sala", "06/12 02:10 · Portão")
      expect(out).not_to include("05/12 12:00")
      expect(AiCall.pluck(:source)).to match_array(%w[pergunta historico])
      expect(AiCall.pluck(:error, :detail).flatten.compact.join).not_to include("Luz da sala", "aconteceu")
    end

    it "\"quando o portão ficou sem sinal?\": diz quando caiu e quando voltou (conexão e comandos do ponto)" do
      quality!(gate, "good", "unavailable", zone.parse("2026-12-06 02:10"))
      quality!(gate, "unavailable", "good", zone.parse("2026-12-06 03:40"))
      quality!(lamp, "good", "unavailable", zone.parse("2026-12-06 04:00")) # outro ponto
      Command.create!(site: site, point: gate, command: "on", source: "api", created_at: zone.parse("2026-12-06 03:45"))
      out = tools.run("conexao", { "q" => "portão", "period" => "7d" }.to_json)
      expect(out).to include("3 registros")
      expect(out).to match(%r{06/12 02:10 · Portão · .* · antes: }).and match(%r{06/12 03:40 · Portão · }).and include("06/12 03:45 · Portão")
      expect(out).not_to include("Luz da sala")
      expect(tools.run("conexao", {}.to_json)).to include("informe o ponto")
    end

    it "ponto não encontrado: devolve até 5 nomes parecidos do local, sem inventar" do
      out = tools.run("conexao", { q: "portao frente" }.to_json)
      expect(out).to start_with("ponto não encontrado: \"portao frente\"").and include("Nomes parecidos no local: Portão")
      expect(tools.run("diario", { q: "zzz inexistente" }.to_json)).to eq("ponto não encontrado: \"zzz inexistente\".")
    end

    it "janela vazia: 'nenhum registro'; pedido de mais de 30 dias é cortado e diz isso; janela toda antiga fica fora" do
      expect(tools.run("diario", { from: "2026-12-06T08:00", to: "2026-12-06T09:00" }.to_json)).to eq("nenhum registro de 06/12 08:00 a 06/12 09:00")
      change!(lamp, now - 10.days, 1)
      out = tools.run("diario", { period: "365d" }.to_json)
      expect(out).to include("1 registros", "pedido cortado em 30 dias", "06/11 10:00")
      expect(tools.run("diario", { from: "2026-09-01T00:00", to: "2026-09-02T00:00" }.to_json)).to start_with("fora do alcance")
      expect(tools.run("diario", { from: "2026-12-06T09:00", to: "2026-12-06T08:00" }.to_json)).to start_with("janela invertida")
    end

    it "área, argumentos inválidos e ferramenta desconhecida não quebram a volta" do
      quality!(gate, "good", "unavailable", now - 1.hour)
      quality!(lamp, "good", "unavailable", now - 1.hour)
      expect(tools.run("diario", { area: "garagem" }.to_json)).to include("Portão").and(satisfy { |o| !o.include?("Luz da sala") })
      expect(tools.run("diario", { area: "Sótão" }.to_json)).to start_with("área não encontrada").and include("Garagem")
      expect(tools.run("diario", "{nada")).to eq("argumentos inválidos (JSON)")
      expect(tools.run("diario", "[1]")).to eq("argumentos inválidos (JSON)")
      expect(tools.run("apagar_tudo", "{}")).to start_with("ferramenta desconhecida")
    end

    it "teto: 3 voltas no máximo e 5 chamadas por volta; a última responde com o que tiver" do
      many = Array.new(7) { call("diario", period: "24h") }
      seen = fake!({ "say" => "", "calls" => many }, { "say" => "", "calls" => many }, { "say" => "", "calls" => many })
      res = ask
      expect(seen.size).to eq(3)
      expect(seen[1][:user].scan("Ferramenta diario").size).to eq(5)
      expect(seen.last[:user].scan("Ferramenta diario").size).to eq(10)
      expect(seen.last[:user]).to include("Última volta")
      expect(res.data).to eq(I18n.t("ask.history_incomplete"))
      # Relógio parado (travel_to) e id uuid: o created_at empata, então a ordem não conta.
      expect(AiCall.pluck(:source)).to match_array(%w[pergunta historico historico])
    end

    it "só leitura: as ferramentas não comandam nem gravam nada" do
      fake!({ "say" => "", "calls" => [ call("diario", period: "7d"), call("conexao", q: "portão"), call("energia", period: "month") ] },
            { "say" => "Aqui eu só respondo; para ligar, use o painel.", "calls" => [] })
      expect { ask("liga o portão") }.not_to(change { [ Command.count, Event.count, gate.reload.value, AuditEvent.count ] })
    end

    it "a primeira volta mantém a origem de quem chama (voz)" do
      fake!({ "say" => "", "calls" => [ call("diario", period: "24h") ] }, { "say" => "Nada de novo.", "calls" => [] })
      Ai::Ask.response(site: site, question: "novidades?", role: "owner", source: "voz")
      expect(AiCall.pluck(:source)).to match_array(%w[voz historico])
    end

    it "idioma da tela: a resposta é pedida em inglês ou espanhol" do
      seen = fake!
      I18n.with_locale(:en) { ask }
      expect(seen.last[:system]).to include("inglês (en)")
      I18n.with_locale(:es) { ask }
      expect(seen.last[:system]).to include("espanhol (es)")
    end
  end

  describe "caminho de hoje (sem histórico)" do
    it "provedor sem saída estruturada: a chamada é a de antes, só texto" do
      seen = fake!("A luz está acesa.", capabilities: %i[text])
      expect(Ai::Ask.call(site: site, question: "A luz está acesa?", role: "owner")).to eq("A luz está acesa.")
      expect(seen.sole[:schema]).to be_nil
      expect(seen.sole[:system]).to eq(Ai::Ask.system)
      expect(seen.sole[:user]).to include("Luz da sala [sala.luz]", "Pergunta: A luz está acesa?")
      expect(AiCall.sole.source).to eq("pergunta")
    end

    it "JSON inválido do provedor: refaz uma vez no caminho só texto" do
      bad = Ai::Client::Error.new("A IA respondeu num formato inesperado. Tente de novo.", detail: "JSON inválido (12 caracteres)")
      seen = fake!(bad, "Tudo calmo.")
      expect(ask.data).to eq("Tudo calmo.")
      expect(seen.map { |s| s[:schema] }).to eq([ Ai::Client.closed(Ai::Ask::SCHEMA), nil ])
      expect(AiCall.pluck(:status)).to match_array(%w[error ok])
    end

    it "resposta estruturada fora do formato (sem say, calls que não são objetos): refaz no caminho só texto" do
      seen = fake!({ "resposta" => "x" }, "Texto 1.", { "say" => "", "calls" => [ "diario" ] }, "Texto 2.")
      expect(ask.data).to eq("Texto 1.")
      expect(ask.data).to eq("Texto 2.")
      expect(seen.map { |s| s[:schema].present? }).to eq([ true, false, true, false ])
    end

    it "outro erro da IA (rede, recusa) sobe como antes, sem refazer" do
      fake!(Ai::Client::Error.new("A IA recusou o pedido.", detail: "stop_reason refusal"))
      expect { ask }.to raise_error(Ai::Client::Error, "A IA recusou o pedido.")
      expect(AiCall.count).to eq(1)
    end

    it "limite do mês estourado: a mensagem de limite de sempre, AiCall bloqueado" do
      fake!
      site.tenant.update!(settings: { "ai" => { "limit_calls" => 1 } })
      AiCall.create!(source: "pergunta", provider: "falso_hist", model: "f-1", status: "ok", input_tokens: 1, output_tokens: 1, cost: 0)
      expect { ask }.to raise_error(Ai::Request::LimitReached, /Limite mensal/)
      expect(AiCall.where(status: "blocked").count).to eq(1)
    end

    it "limite estoura no meio do histórico: para e devolve a mensagem de limite" do
      fake!({ "say" => "", "calls" => [ call("diario", period: "24h") ] })
      site.tenant.update!(settings: { "ai" => { "limit_calls" => 1 } })
      expect { ask }.to raise_error(Ai::Request::LimitReached)
      expect(AiCall.pluck(:source, :status)).to contain_exactly(%w[pergunta ok], %w[historico blocked])
    end
  end

  describe "papéis: o Diário que vai para a IA" do
    before do
      AuditEvent.create!(tenant_id: tenant.id, user_id: owner.id, action: "update", auditable_type: "Point", auditable_id: gate.id,
                         details: { "name" => "Portão" }, created_at: now - 2.hours)
      AuditEvent.create!(tenant_id: tenant.id, user_id: owner.id, action: "login", auditable_type: "User", auditable_id: owner.id,
                         details: { "via" => "web" }, created_at: now - 1.hour)
      quality!(gate, "good", "unavailable", now - 3.hours)
    end

    it "convidado não recebe Cadastro nem Entradas; técnico recebe Cadastro" do
      guest = tools("guest").run("diario", { period: "24h" }.to_json)
      expect(guest).to include("Portão").and(satisfy { |o| !o.include?("Alterado") && !o.include?("Entrou") })
      expect(tools("guest").catalog).not_to include("audit", "logins")
      tech = tools("technician").run("diario", { period: "24h" }.to_json)
      expect(tech).to include("Alterado")
      expect(tech).not_to include("Entrou")
    end

    it "dono nunca recebe Entradas, nem pedindo a fonte; sem papel não recebe nada" do
      out = tools("owner").run("diario", { period: "24h" }.to_json)
      expect(out).to include("Alterado")
      expect(out).not_to include("Entrou", "Dona Teste")
      expect(tools("owner").catalog).not_to include("logins")
      expect(tools("owner").run("diario", { sources: %w[logins] }.to_json)).to start_with("nenhum registro: o Diário destas fontes não está disponível")
      expect(tools(nil).run("diario", {}.to_json)).to start_with("nenhum registro: o Diário destas fontes")
      expect(tools("owner").run("diario", { sources: %w[quality] }.to_json)).to include("1 registros")
    end

    it "o papel passado ao Ai::Ask chega às ferramentas" do
      seen = fake!({ "say" => "", "calls" => [ call("diario", period: "24h") ] }, { "say" => "ok", "calls" => [] })
      ask("o que mudou?", role: "guest")
      expect(seen.last[:user]).to include("Portão").and(satisfy { |u| !u.include?("Alterado") })
    end
  end

  describe "energia" do
    def power(name)
      create(:point, device: create(:device, site: site, name: name), name: "Potência", key: "#{name.parameterize(separator: '_')}.potencia",
                     capability: "measure", data_type: "decimal", unit: "W", value: 0)
    end

    def rollup!(point, at, watts)
      ReadingRollup.insert_all!([ { point_id: point.id, bucket: "1h", starts_at: at.utc, min: watts, max: watts, avg: watts, last: watts, count: 1 } ])
    end

    it "sem medidor: diz que não há medição" do
      expect(tools.run("energia", { period: "month" }.to_json)).to start_with("sem medição")
    end

    it "mês corrente com tarifa: compara com o anterior e aponta quem mais subiu" do
      pump = power("Bomba Teste")
      fridge = power("Geladeira Teste")
      rollup!(pump, now.change(hour: 1), 3000)
      rollup!(pump, now.change(hour: 1) - 1.month, 1000)
      rollup!(fridge, now.change(hour: 2), 1000)
      rollup!(fridge, now.change(hour: 2) - 1.month, 1000)
      site.update!(settings: { "energy" => { "tariff" => 0.5 } })
      out = tools.run("energia", { period: "month" }.to_json)
      expect(out).to include("total 4.0 kWh (R$ 2.00) · antes 2.0 kWh (R$ 1.00) · +100%")
      expect(out.lines.grep(/\A- /).first).to include("Bomba Teste: 3.0 kWh (R$ 1.50) · antes 1.0 kWh (R$ 0.50) · +200%")
      expect(out).not_to include("sem tarifa")
    end

    it "sem tarifa: responde em kWh e manda configurar a tarifa; mês fechado contra o anterior; fora do alcance" do
      pump = power("Bomba Teste")
      rollup!(pump, zone.parse("2026-10-10 12:00"), 2000)
      rollup!(pump, zone.parse("2026-09-10 12:00"), 1000)
      out = tools.run("energia", { month: "2026-10" }.to_json)
      expect(out).to include("2026-10 contra 2026-09", "total 2.0 kWh · antes 1.0 kWh · +100%", "sem tarifa", "configurar a tarifa em Energia")
      expect(out).not_to include("R$ ")
      expect(tools.run("energia", { month: "2026-12" }.to_json)).to start_with("mês inválido")
      expect(tools.run("energia", { month: "2025-11" }.to_json)).to start_with("mês inválido")
      expect(tools.run("energia", { month: "2026-13" }.to_json)).to start_with("mês inválido")
      expect(tools.run("energia", { month: "2025-12" }.to_json)).to include("nenhum consumo medido")
    end

    it "inclui o consumo fora do normal da última hora" do
      pump = power("Bomba Teste")
      hour = now.beginning_of_hour - 1.hour
      (1..10).each { |d| rollup!(pump, hour - d.days, 100) }
      rollup!(pump, hour, 3000)
      out = tools.run("energia", { period: "day" }.to_json)
      expect(out).to include("consumo fora do normal na última hora:", "- Bomba Teste às 06/12 09:00: 3.0 kWh (média da hora 0.1 kWh)")
    end
  end
end
