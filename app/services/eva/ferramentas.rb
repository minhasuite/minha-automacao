# Ferramentas de LEITURA que a Minha Eva oferece ao modelo (contrato em minha-eva/docs/INTEGRACAO.md, seções 3.1 e
# 3.2; minhasuite/issues#323). A Eva chama com a chave de leitura (`read`) que a instalação emite e manda à Eva na
# troca do código de ligação (`Integrations::EvaPlugin`).
#
# Regras duras:
# - Só lê: nada de Command, AuditEvent ou Ai::Request. O estado vem do `Points::Query` (o que existe, área, nome) e
#   do texto de valor do servidor (`point_value_text`), sem SQL novo.
# - Nunca portão, fechadura, sirene ou alarme pela Eva (`fora?`): risco crítico, o helper `alarm_panel`, capacidade
#   `gate`, classe lock/siren/gate/garage_door e o "mostrar como sirene" saem das duas ferramentas.
# - O que é sensível (IP, host, chave técnica, driver, credencial) nunca sai, mesmo para o dono: só nome, área e o
#   texto do valor passado pelo `Sensitive.scrub`.
module Eva
  class Ferramentas
    TETO = 30
    TIPOS = %w[temperatura umidade porta luz movimento].freeze
    TEMPERATURA = %w[°C °F].freeze
    FORA_CLASSES = %w[lock siren gate garage_door].freeze
    QUALIDADE = { "good" => "ok", "stale" => "desatualizado", "unavailable" => "sem sinal", "error" => "com erro" }.freeze
    TEXTO = 100

    # Argumento fora do schema (422 validation_failed).
    class Invalido < StandardError; end

    LISTA = [
      { nome: "estado_dos_pontos",
        descricao: "Estado atual dos sensores e aparelhos do local: temperatura, umidade, portas e janelas (contato), " \
                   "luzes e movimento. Filtra por área, tipo ou nome e devolve o valor, a qualidade e há quanto tempo mudou.",
        parametros: { type: "object",
                      properties: { area: { type: "string", maxLength: TEXTO, description: "Nome da área (ex.: Sala)" },
                                    tipo: { type: "string", enum: TIPOS, description: "porta = contatos de porta e janela" },
                                    nome: { type: "string", maxLength: TEXTO, description: "Parte do nome do ponto ou do aparelho" } },
                      required: [], additionalProperties: false },
        acesso: "le", papel: "guest" },
      { nome: "resumo_do_local",
        descricao: "Resumo do local agora: luzes acesas, portas e janelas abertas, aparelhos sem sinal e a temperatura de cada área.",
        parametros: { type: "object", properties: {}, required: [], additionalProperties: false },
        acesso: "le", papel: "guest" }
    ].map(&:deep_stringify_keys).freeze

    def self.lista = LISTA
    def self.find(nome) = LISTA.find { |f| f["nome"] == nome.to_s }

    # site: o local da chave; base: "https://…" para o link (nil = sem link).
    def initialize(site, base: nil)
      @site = site
      @base = base
      @query = Points::Query.new(site)
    end

    def executar(nome, argumentos)
      args = validar!(self.class.find(nome), argumentos)
      public_send(nome, args)
    end

    def estado_dos_pontos(args)
      filtro = { "area" => args["area"], "name" => args["nome"], "automation" => "false", "system" => "false" }.compact_blank
      pontos = @query.call(filtro).reject { |p| fora?(p) }
      pontos = pontos.select { |p| tipo?(p, args["tipo"]) } if args["tipo"]
      pontos = pontos.reject { |p| p.capability.in?(%w[command script stream event]) }
      itens = pontos.first(TETO).map { |p| item(p) }
      link = pontos.size == 1 ? url("/pontos/#{pontos.first.id}") : url("/locais/#{@site.id}")
      [ { local: @site.name, total: pontos.size, mostrados: itens.size, pontos: itens }, link ]
    rescue ::ArgumentError
      raise Invalido, "Filtro inválido."
    end

    def resumo_do_local(_args)
      pontos = @query.call({ "automation" => "false", "system" => "false" }).reject { |p| fora?(p) }
      luzes = pontos.select { |p| luz?(p) && @query.on?(p) }
      abertas = pontos.select { |p| p.capability == "contact" && @query.on?(p) }
      sem_sinal = pontos.select { |p| p.quality == "unavailable" }.map { |p| p.device&.name.presence || p.name }.uniq
      resultado = {
        local: @site.name,
        luzes_acesas: nomes(luzes), portas_e_janelas_abertas: nomes(abertas),
        aparelhos_sem_sinal: sem_sinal.first(TETO).map { |n| Sensitive.scrub(n) },
        temperatura_por_area: temperaturas(pontos)
      }
      [ resultado, url("/locais/#{@site.id}") ]
    end

    # Portão, fechadura, sirene e alarme nunca saem para a Eva (nem na leitura).
    def fora?(p)
      p.risk == "critical" || p.helper == "alarm_panel" || p.capability == "gate" ||
        FORA_CLASSES.include?(p.device_class.to_s) ||
        (p.helper == "switch_as_x" && FORA_CLASSES.include?(p.address.to_h["kind"].to_s))
    end

    private

    def validar!(ferramenta, argumentos)
      argumentos = argumentos.to_unsafe_h if argumentos.respond_to?(:to_unsafe_h)
      argumentos = {} if argumentos.nil?
      raise Invalido, "argumentos precisa ser um objeto." unless argumentos.is_a?(Hash)

      props = ferramenta.dig("parametros", "properties")
      argumentos = argumentos.stringify_keys
      extras = argumentos.keys - props.keys
      raise Invalido, "Argumento desconhecido: #{extras.join(', ')}." if extras.any?

      argumentos.each do |k, v|
        next if v.nil?
        raise Invalido, "#{k} precisa ser texto." unless v.is_a?(String)
        raise Invalido, "#{k} passa de #{TEXTO} caracteres." if v.size > TEXTO
        raise Invalido, "#{k} precisa ser um de: #{props[k]['enum'].join(', ')}." if props[k]["enum"] && props[k]["enum"].exclude?(v)
      end
      argumentos.compact_blank
    end

    def tipo?(p, tipo)
      case tipo
      when "temperatura" then temperatura?(p)
      when "umidade" then p.device_class == "humidity" || (p.capability == "measure" && p.unit == "%" && p.name.match?(/umid/i))
      when "porta" then p.capability == "contact"
      when "luz" then luz?(p)
      when "movimento" then p.capability == "motion"
      end
    end

    def temperatura?(p) = p.capability == "measure" && (p.device_class == "temperature" || TEMPERATURA.include?(p.unit.to_s))

    def luz?(p)
      return false unless p.capability.in?(%w[onoff dimmer color])

      p.device_class == "light" || (p.helper == "switch_as_x" && p.address.to_h["kind"] == "light") ||
        @query.match?(p, { "tag" => "iluminacao" }) ||
        p.name.match?(Dashboards::Generator::LIGHT) || p.device&.name.to_s.match?(Dashboards::Generator::LIGHT)
    end

    def item(p)
      titulo, contexto = p.display_names
      {
        nome: Sensitive.scrub([ titulo, contexto ].compact.join(" · ")),
        area: area(p),
        valor: Sensitive.scrub(helpers.point_value_text(p)),
        unidade: (Units.display_unit(p) if p.capability.in?(%w[measure setpoint])),
        qualidade: QUALIDADE.fetch(p.quality, p.quality),
        mudou_ha: (helpers.time_ago_in_words(p.changed_at) if p.changed_at)
      }.compact
    end

    def nomes(pontos)
      pontos.first(TETO).map { |p| Sensitive.scrub([ p.display_names.first, area(p) ].compact.uniq.join(" · ")) }
    end

    def temperaturas(pontos)
      pontos.select { |p| temperatura?(p) && p.value.is_a?(Numeric) && p.quality == "good" }
            .group_by { |p| area(p) || @site.name }
            .first(TETO)
            .map { |nome, lista| { area: nome, valor: helpers.point_value_text(lista.first) } }
    end

    def area(p) = @query.area_names[p.effective_area_id]
    def url(path) = @base && "#{@base}#{path}"
    def helpers = ApplicationController.helpers
  end
end
