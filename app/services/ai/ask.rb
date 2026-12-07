module Ai
  # "Perguntar à casa" (Lote 2, o `conversation.process` do HA): pergunta
  # livre sobre o estado atual e o histórico do local. O contexto é o estado
  # dos pontos (e o resumo das últimas 6 h); com provedor de saída
  # estruturada, a IA também consulta o histórico por ferramentas só de
  # leitura (issues#135, `Ai::Ask::Tools`): o Diário até 30 dias atrás, a
  # conexão de um ponto (caiu/voltou) e a energia por aparelho contra o
  # período anterior. No padrão do `Assist::Llm`: saída {say, calls:[{tool,
  # args}]}, até ROUNDS voltas e CALLS chamadas por volta, cada volta um
  # `Ai::Request` (um AiCall; as voltas depois de uma ferramenta contam como
  # `historico`). A IA vê só as fontes do Diário do papel de quem pergunta, e
  # nunca as Entradas. Sem saída estruturada (ou JSON inválido), cai no
  # caminho só texto, sem histórico. Só leitura: não executa comando nem
  # grava nada. Usado pelo card "Perguntar à casa" do painel (web e app),
  # pela caixa "Perguntar sobre este período" do Diário (web e app, com o
  # período e os filtros abertos como padrão; issues#153) e pelo assistente
  # de voz (Assist) quando nenhuma intenção local reconhece a frase.
  module Ask
    SYSTEM = "Você é o assistente de uma instalação de automação (casa, loja ou fábrica). Responda em português do Brasil, " \
             "curto e direto, usando só o estado dos pontos informado abaixo. Se a informação não estiver lá, diga que não sabe. " \
             "Você não executa comandos: se pedirem para ligar ou desligar algo, explique que nesta fase só responde.".freeze
    HISTORY = 6.hours.to_i
    # Idioma da resposta = o da tela de quem pergunta.
    LANGUAGES = { "en" => "inglês (en)", "es" => "espanhol (es)" }.freeze
    ROUNDS = 3
    CALLS = 5
    # Origem do AiCall das voltas depois de uma ferramenta (a 1ª mantém a de quem chama).
    TOOL_SOURCE = "historico".freeze
    SCHEMA = {
      type: "object", required: %w[say calls],
      properties: {
        say: { type: "string", description: "Resposta curta para a pessoa (vazia se ainda vai consultar ferramentas)." },
        calls: { type: "array", items: { type: "object", required: %w[tool args],
                                         properties: { tool: { type: "string" }, args: { type: "string", description: "Argumentos em JSON" } } } }
      }
    }.freeze

    # Resposta estruturada fora do formato: refaz no caminho só texto.
    class Invalid < StandardError; end

    module_function

    # → Ai::Request::Response (levanta Ai::Client::Error). `data` é sempre o texto da resposta.
    # `role`: papel de quem pergunta no local (decide as fontes do Diário; nil = nenhuma).
    # `provider`: a conta (voz-offline: o Assist escolhe a da rede da casa sem internet).
    # `logbook`: o Logbook::Filter do Diário aberto na tela (issues#153, web e app): a janela e os filtros
    # dele viram o padrão das ferramentas e uma frase no prompt. Sem ele, o prompt é o de sempre.
    def response(site:, question:, role: nil, source: "pergunta", provider: nil, logbook: nil)
      ctx = Automations::Context.new(site: site)
      tools = Tools.new(site: site, role: role, now: ctx.now, scope: logbook)
      screen = "\n\n#{tools.scope.sentence}" if tools.scope
      prompt = "#{Ai::PointContext.text(ctx, history_s: HISTORY)}#{screen}\n\nPergunta: #{question.to_s.strip.truncate(1_000)}"
      return plain(site, prompt, source, provider) unless structured?(site, provider)

      begin
        with_tools(tools, prompt, source, provider)
      rescue Invalid
        plain(site, prompt, source, provider)
      end
    end

    # O caminho de antes do histórico: estado atual + pergunta, só texto.
    def plain(site, prompt, source, provider)
      Ai::Request.call(tenant: site.tenant, site: site, source: source, system: system, max_tokens: 4_000, timeout: 45, provider: provider, prompt: prompt)
    end

    # A conta que vai responder tem saída estruturada (a mesma escolha do Ai::Request)?
    def structured?(site, provider)
      AiAccount.pick(provider, default: Ai::Budget.for(site.tenant).default_provider)&.plugin&.supports?(:structured) || false
    end

    def with_tools(tools, prompt, source, provider)
      site = tools.site
      turns = [ prompt ]
      done = []
      say = ""
      ROUNDS.times do |round|
        last = round == ROUNDS - 1
        turns << "(Última volta: responda agora em \"say\" com o que já tem, com \"calls\" vazio.)" if last
        res = request(site, round.zero? ? source : TOOL_SOURCE, tools, turns.join("\n"), provider)
        done << res
        data = res.data
        raise Invalid unless data.is_a?(Hash) && (data.key?("say") || data.key?(:say))

        data = data.with_indifferent_access
        calls = Array(data[:calls])
        raise Invalid unless calls.all?(Hash)

        say = data[:say].to_s.strip
        break if calls.empty? || last

        calls.first(CALLS).each do |c|
          c = c.with_indifferent_access
          turns << "Ferramenta #{c[:tool]}(#{c[:args]}): #{tools.run(c[:tool].to_s, c[:args])}"
        end
      end
      say = I18n.t("ask.history_incomplete") if say.blank?
      done.last.with(data: say, input_tokens: done.sum(&:input_tokens), output_tokens: done.sum(&:output_tokens), cost: done.sum(&:cost))
    end

    # Uma volta. JSON inválido do provedor vira Invalid (refaz no caminho só texto); o resto (limite do mês, rede) sobe.
    def request(site, source, tools, prompt, provider)
      Ai::Request.call(tenant: site.tenant, site: site, source: source, system: tools_system(tools), prompt: prompt, schema: SCHEMA,
                       provider: provider, max_tokens: 4_000, timeout: 45)
    rescue Ai::Client::Error => e
      raise Invalid if e.detail.to_s.start_with?("JSON inválido")

      raise
    end

    def system
      lang = LANGUAGES[I18n.locale.to_s]
      lang ? SYSTEM.sub("português do Brasil", lang) : SYSTEM
    end

    def tools_system(tools)
      <<~TXT
        #{system}
        Além do estado atual (abaixo, com o resumo das últimas 6 horas), você pode consultar o histórico do local com ferramentas só de leitura: nenhuma comanda nem muda nada.
        Responda sempre no formato {say, calls}. Pergunta sobre o estado atual: responda direto em "say", com "calls" vazio.
        Para consultar o histórico, ponha até #{CALLS} chamadas em "calls" ("args" é um objeto JSON em texto) e deixe "say" vazio; com os resultados, responda em "say" com "calls" vazio.
        Use só o que as ferramentas devolverem, com as horas como vieram (fuso do local). Se disserem que não há registro, que não há medição ou que o ponto não foi encontrado, diga isso (e cite os nomes parecidos), sem inventar.
        #{tools.catalog}
      TXT
    end

    # → só o texto da resposta.
    def call(...) = response(...).data.to_s
  end
end
