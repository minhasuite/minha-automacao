module Automations
  # Montagem por frase (issues#136): "quando escurecer, acenda o terraço e o
  # pisca" → a IA DA INSTALAÇÃO (`Ai::Request`, chave do usuário; nunca IA da
  # suíte) devolve gatilhos, condições e ações; aqui eles viram o RASCUNHO de
  # uma automação nova, desligada. Nada é publicado, ligado, simulado nem
  # comandado: a pessoa revisa no editor de blocos e publica pelo fluxo de
  # sempre (papel × risco, confirmação do crítico).
  #
  # A IA vê só o pedido, o catálogo dos tipos de bloco (os PLUGINS de
  # TriggerTypes/ConditionTypes/ActionTypes: chave, rótulo e campos) e os
  # pontos do local que existem (`Points::Query.exists?`): id, nome, aparelho,
  # área, capacidade, comandos, se comanda e o risco. Nunca valor de leitura,
  # endereço, segredo nem credencial (`Sensitive`).
  #
  # O resultado passa pelo `Dsl.normalize` e cada bloco de topo é validado
  # sozinho (`Dsl::Validator#block_errors`): o que não passa sai e o rótulo vai para
  # `dropped`. Sem ao menos um gatilho e uma ação válidos, nada é criado.
  class Compose
    # `reason`: :no_ai leva a tela ao link de Configurações → IA.
    class Error < StandardError
      attr_reader :reason

      def initialize(message, reason: nil)
        super(message)
        @reason = reason
      end
    end

    SOURCE = "compor_automacao".freeze
    MAX_TEXT = 500
    MAX_POINTS = 300
    MAX_BLOCKS = 20
    MAX_NAME = 60
    SYSTEM = "Você monta automações residenciais a partir de um pedido. Use só os tipos de bloco do catálogo (pela chave exata) " \
             "e só os pontos da lista (pelo id exato). Comandos de ponto só entre os comandos listados para ele. Prefira o mínimo " \
             "de blocos que atende o pedido. Responda só com o JSON pedido; o nome da automação curto, no idioma: %{lang}.".freeze
    LANGUAGES = { "pt-BR" => "português do Brasil", "en" => "inglês", "es" => "espanhol" }.freeze
    LISTS = %w[triggers conditions actions].freeze

    Result = Data.define(:draft, :name, :dropped)

    def self.call(...) = new(...).call

    # Cria a automação nova (desligada, só com rascunho). Devolve [automation, result].
    def self.create!(site, text, user: nil)
      result = call(site, text, user: user)
      automation = site.automations.create!(kind: "automation", name: result.name, enabled: false, draft: result.draft)
      [ automation, result ]
    end

    def initialize(site, text, user: nil)
      @site = site
      @text = text.to_s.squish.first(MAX_TEXT)
      @user = user
    end

    def call
      raise Error, err("empty") if @text.blank?

      points = @site.points.includes(:device).order(:name).to_a.select { |p| Points::Query.exists?(p) }.first(MAX_POINTS)
      raise Error, err("no_points") if points.empty?
      raise Error.new(err("no_ai"), reason: :no_ai) unless account

      data = ask(points)
      draft, dropped = build(data)
      raise Error, err("nothing", dropped: dropped.first(5).to_sentence.presence || "-") if draft["triggers"].empty? || draft["actions"].empty?

      name = data["name"].to_s.squish.first(MAX_NAME).presence || @text.first(MAX_NAME)
      Result.new(draft: draft, name: name, dropped: dropped)
    end

    # Catálogo dos tipos de bloco para a IA: chave, rótulo e campos (tipo, obrigatório, opções do select).
    def self.catalog
      Dsl::KINDS.index_with do |kind|
        Dsl.registry(kind).plugins.map do |plugin|
          fields = plugin.fields.map do |fd|
            opts = (fd.choices.keys.first(20).join("/") if fd.kind == :select && fd.choices.respond_to?(:keys))
            [ fd.name, fd.kind, ("obrigatório" if fd.required), ("opções: #{opts}" if opts.present?) ].compact.join(" ")
          rescue StandardError
            "#{fd.name} #{fd.kind}"
          end
          "#{plugin.key}: #{plugin.label}#{" | campos: #{fields.join('; ')}" if fields.any?}"
        end
      end
    end

    private

    def err(key, **) = I18n.t("automations.compose.errors.#{key}", **)

    def account = @account ||= AiAccount.pick(nil, default: Ai::Budget.for(@site.tenant).default_provider)
    def structured? = account&.plugin&.supports?(:structured)

    def schema
      block = { type: "object", required: %w[type fields_json], properties: { type: { type: "string" }, fields_json: { type: "string" } } }
      { type: "object", required: %w[name triggers conditions actions],
        properties: { name: { type: "string" }, triggers: { type: "array", items: block }, conditions: { type: "array", items: block },
                      actions: { type: "array", items: block } } }
    end

    def ask(points)
      areas = @site.areas.pluck(:id, :name).to_h
      lines = points.map do |p|
        cmds = p.writable ? Points::Command.commands_for(p).join("/") : ""
        [ p.id, safe(p.name), safe(p.device&.name), safe(areas[p.effective_area_id]), p.capability, cmds.presence || "-",
          p.writable ? "comanda" : "só leitura", p.risk ].map(&:to_s).join(" | ")
      end
      catalog = self.class.catalog
      prompt = [ "Pedido: #{@text}", "",
                 "Cada bloco: {\"type\": chave do tipo, \"fields_json\": texto JSON com os campos do bloco}. Ponto pelo id. " \
                 "Duração como \"30s\", \"5m\", \"1h\". Horário \"HH:MM\".", "",
                 "Gatilhos (triggers):", *catalog[:triggers], "", "Condições (conditions):", *catalog[:conditions], "",
                 "Ações (actions):", *catalog[:actions], "",
                 "Pontos (id | nome | aparelho | área | capacidade | comandos | comanda/só leitura | risco):", *lines ]
      prompt += [ "", "Formato: #{schema.to_json}" ] unless structured?
      res = Ai::Request.call(tenant: @site.tenant, site: @site, source: SOURCE, prompt: prompt.join("\n"), max_tokens: 8_000,
                             system: format(SYSTEM, lang: LANGUAGES.fetch(I18n.locale.to_s, LANGUAGES["pt-BR"])),
                             schema: (schema if structured?))
      parse(res.data)
    rescue Ai::Request::LimitReached => e
      raise Error, err("limit", error: e.message)
    rescue Ai::Client::Error, Shadow::Blocked => e
      raise Error, err("failed", error: e.message)
    end

    # Nome e texto de aparelho podem trazer IP, MAC ou URL: saem mascarados.
    def safe(text) = Sensitive.scrub(text.to_s).squish.first(80)

    def parse(data)
      hash = data.is_a?(Hash) ? data.deep_stringify_keys : extract(data.to_s)
      raise Error, err("bad_answer") unless LISTS.any? { |k| hash[k].is_a?(Array) }

      hash
    end

    def extract(text)
      json = text[text.index("{")..text.rindex("}")] if text.include?("{") && text.include?("}")
      JSON.parse(json.to_s).then { |h| h.is_a?(Hash) ? h : raise(JSON::ParserError) }
    rescue JSON::ParserError
      raise Error, err("bad_answer")
    end

    # {type, fields_json} (ou o bloco já aberto) → bloco da DSL; normaliza e descarta bloco de topo inválido.
    def build(data)
      raw = LISTS.index_with { |k| Array(data[k]).first(MAX_BLOCKS).filter_map { |b| open_block(b) } }
      normalized = Dsl.normalize(raw.deep_dup, @site)
      validator = Dsl::Validator.new(@site)
      dropped = []
      draft = LISTS.index_with do |list|
        kind = list.to_sym
        normalized[list].select do |node|
          next true if validator.block_errors(node, kind).empty?

          dropped << label(node, kind)
          false
        end
      end
      [ draft, dropped ]
    end

    def open_block(b)
      return unless b.is_a?(Hash)

      fields = b["fields_json"]
      fields = (JSON.parse(fields) rescue nil) if fields.is_a?(String) # rubocop:disable Style/RescueModifier
      fields = {} unless fields.is_a?(Hash)
      b.except("fields_json").merge(fields.except("type")).merge("type" => b["type"].to_s)
    end

    def label(node, kind)
      plugin = Dsl.spec(kind, node["type"])
      name = plugin ? plugin.label : node["type"].to_s.first(40).presence || "?"
      point = @site.points.find_by(id: node["point"]) if node["point"].is_a?(String) && node["point"].match?(Automation::UUID)
      point ? "#{name} (#{point.name})" : name
    end
  end
end
