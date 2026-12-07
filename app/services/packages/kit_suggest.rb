module Packages
  # "Sugerir com IA" no de-para do kit (issues#151): a IA DA INSTALAÇÃO
  # (`Ai::Request`, chave da pessoa, origem "kit"; nunca IA da suíte) escolhe,
  # para cada papel, entre as opções que o próprio `Kit#candidates` já achou.
  # Só sugere: nada é gravado e nada é instalado; a pessoa vê o selo e troca.
  #
  # O pedido leva os papéis (key, rótulo, dica, tipo, obrigatório, filtro) e as
  # opções, cada ponto ou área **uma vez só** com uma referência curta (p1, a1)
  # e o nome que a tela mostra (nome · aparelho, área); cada papel aponta as
  # referências que aceita (até `Kit::MAX_OPTIONS`). Nunca vai endereço, IP,
  # credencial, token, nada de `Sensitive::KEYS`, nem o valor atual do ponto;
  # os nomes passam pelo `Sensitive.scrub` (nome com IP sai mascarado).
  #
  # A resposta {papel → ref | [refs] | null} passa pelo mesmo filtro do
  # `Kit#accept`: ref fora das opções do papel é descartada, `points` corta em
  # `Kit::MAX_POINTS` e null mantém o valor que o papel já tinha.
  #
  #   r = Packages::KitSuggest.call(kit)   # → Result(picks: {"portao" => id}, notice: nil)
  #   kit.ai = r.picks
  class KitSuggest
    Result = Data.define(:picks, :notice) do
      def ok? = notice.nil?
    end

    TIMEOUT = 30
    SYSTEM = "Você ajuda a instalar um kit de automação residencial e comercial. Para cada papel, escolha entre as opções " \
             "DAQUELE papel (pelas referências exatas) o aparelho que faz o que o papel descreve, pelo nome, pelo aparelho e pela " \
             "área. Na dúvida, ou sem opção que sirva, responda null. Responda só com o JSON pedido.".freeze

    def self.call(kit) = new(kit).call

    # Há IA de texto configurada na instalação (a mesma conta que o Ai::Request escolheria)?
    def self.available?(site) = account(site).present?
    def self.account(site) = AiAccount.pick(nil, default: Ai::Budget.for(site.tenant).default_provider)

    attr_reader :kit

    def initialize(kit)
      @kit = kit
      @site = kit.site
    end

    def call
      account = self.class.account(@site)
      return Result.new(picks: {}, notice: text(:no_ai)) unless account

      roles = kit.roles.select { |r| kit.candidates(r).any? }
      return Result.new(picks: {}, notice: text(:nothing)) if roles.empty?

      data = ask(roles, structured: account.plugin.supports?(:structured))
      picks = roles.each_with_object({}) do |r, h|
        v = kit.accept(r, resolve(r, data[r.key]))
        h[r.key] = v if v.present?
      end
      Result.new(picks: picks, notice: (text(:nothing) if picks.empty?))
    rescue Ai::Request::LimitReached
      Result.new(picks: {}, notice: text(:limit))
    rescue Shadow::Blocked
      Result.new(picks: {}, notice: text(:shadow))
    rescue Ai::Client::Error => e
      Rails.logger.info("[kit-ia] #{e.class.name.demodulize}: #{e.message.truncate(120)}")
      Result.new(picks: {}, notice: text(:failed))
    rescue JSON::ParserError
      Result.new(picks: {}, notice: text(:bad_answer))
    end

    # O texto que vai ao provedor (sem chamar nada): o spec confere o que sai daqui.
    def prompt(roles = kit.roles.select { |r| kit.candidates(r).any? }, structured: true)
      lines = [ "Kit: #{kit.manifest['name'].to_s.squish.first(120)}" ]
      desc = kit.manifest["description"].to_s.squish.first(400)
      lines << "Sobre o kit: #{desc}" if desc.present?
      lines += [ "", "Opções (referência | nome · aparelho | área):", *refs.map { |ref, rec| [ ref, safe(kit.option_name(rec)), safe(area_name(rec)) ].compact_blank.join(" | ") } ]
      lines += [ "", "Papéis:" ]
      roles.each do |r|
        accepted = kit.candidates(r).map { |rec, _n| ref_of[rec.id] }
        lines << [ "- papel #{r.key}: #{r.label}", (r.hint if r.hint.present?), kind_text(r), (r.required ? "obrigatório" : "opcional"),
                   ("filtro: #{filter_text(r)}" if r.spec.present?), "aceita: #{accepted.join(', ')}" ].compact.join(" | ")
      end
      lines += [ "", "Formato: #{schema(roles).to_json}" ] unless structured
      lines.join("\n")
    end

    def schema(roles)
      props = roles.to_h do |r|
        [ r.key, r.kind == "points" ? { type: %w[array null], items: { type: "string" } } : { type: %w[string null] } ]
      end
      { type: "object", required: roles.map(&:key), properties: props }
    end

    private

    def ask(roles, structured:)
      res = Ai::Request.call(tenant: @site.tenant, site: @site, source: "kit", prompt: prompt(roles, structured: structured), system: SYSTEM,
                             schema: (schema(roles) if structured), max_tokens: [ 2_000 + (500 * roles.size), 8_000 ].min, timeout: TIMEOUT)
      parse(res.data)
    end

    def parse(data)
      return data.deep_stringify_keys if data.is_a?(Hash)

      text = data.to_s
      json = text[text.index("{")..text.rindex("}")] if text.include?("{") && text.include?("}")
      JSON.parse(json.to_s).then { |h| h.is_a?(Hash) ? h : raise(JSON::ParserError) }
    end

    # Referência curta (p1, a1) → id do registro; o resto (texto solto, id de outro papel) vira nada aqui ou no `accept`.
    def resolve(role, raw)
      return raw.is_a?(Array) ? raw.map { |x| by_ref[x.to_s.strip] }.compact : nil if role.kind == "points"

      raw.is_a?(String) ? by_ref[raw.strip] : nil
    end

    # Cada ponto ou área uma vez só, na ordem em que aparecem nos papéis.
    def refs
      @refs ||= begin
        seen = {}
        kit.roles.each { |r| kit.candidates(r).each { |rec, _n| seen[rec.id] ||= rec } }
        n = { "p" => 0, "a" => 0 }
        seen.values.to_h { |rec| p = rec.is_a?(Area) ? "a" : "p"; [ "#{p}#{n[p] += 1}", rec ] }
      end
    end

    def ref_of = @ref_of ||= refs.to_h { |ref, rec| [ rec.id, ref ] }
    def by_ref = @by_ref ||= refs.transform_values(&:id)

    def area_name(rec)
      return nil if rec.is_a?(Area)

      (rec.area || rec.device&.area)&.name
    end

    # Nome dado pela pessoa pode trazer IP ou URL ("Quadro 192.168.0.10"): sai mascarado, como no Automations::Compose.
    def safe(text) = Sensitive.scrub(text.to_s).squish.first(120)

    def kind_text(role)
      case role.kind
      when "points" then "vários pontos (lista, até #{Kit::MAX_POINTS})"
      when "area" then "uma área"
      else "um ponto"
      end
    end

    # Só as chaves do filtro do manifesto (capacidade, classe, unidade), nunca dado do local.
    def filter_text(role) = role.spec.slice("capability", "device_class", "unit", "numeric").map { |k, v| "#{k}=#{v}" }.join(" ")

    def text(key) = I18n.t("packages.kit.ai.#{key}")
  end
end
