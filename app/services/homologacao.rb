# Aparelhos homologados (issues#130, docs/aparelhos-homologados.md): o que foi testado de verdade na casa piloto, o que
# só passou em simulador e o que nunca foi testado, por driver/integração e modelo. A fonte é config/homologacao.yml
# (só dado, mudança por PR); aqui ela é lida, validada e completada: toda chave do universo (Drivers::REGISTRY menos
# `virtual` + o `key` de cada plugin de Integrations.plugins) aparece, e a que não tem linha entra como `nao_testado`
# com modelo "qualquer". Chave fora do universo, status fora dos três, data inválida ou no futuro e campo faltando
# quebram com Homologacao::Error (no spec e na tela da central).
module Homologacao
  class Error < StandardError; end

  # Ordem = do mais confiável ao menos (filtro e selo).
  STATUSES = %w[testado_em_casa so_simulador nao_testado].freeze
  FIELDS = %w[chave modelo status data onde obs].freeze
  ANY_MODEL = "qualquer".freeze
  INTERNAL = %w[virtual].freeze # driver interno, não é aparelho que se vende

  Entry = Data.define(:key, :name, :model, :status, :tested_on, :where, :note)

  module_function

  def path = Rails.root.join("config/homologacao.yml")

  # { chave => nome exibido }: título do plugin (no idioma da tela) ou, driver sem plugin, a própria chave.
  def universe
    names = (Drivers::REGISTRY.keys - INTERNAL).index_with(&:itself)
    Integrations.plugins.each { |p| names[p.key] = p.title }
    names
  end

  # Todas as linhas, validadas e completadas, ordenadas por nome e modelo.
  def entries(file = path, today: Date.current)
    names = universe
    rows = read(file).each_with_index.map { |row, i| build(row, i + 1, names, today) }
    missing = names.keys - rows.map(&:key)
    rows += missing.map { |k| Entry.new(key: k, name: names[k], model: ANY_MODEL, status: "nao_testado", tested_on: nil, where: nil, note: nil) }
    rows.sort_by { |e| [ e.name.downcase, e.key, e.model.downcase ] }
  end

  # Filtro da tela: status (um dos três; outro valor = todos) e busca no nome, na chave e no modelo.
  def filter(list, status: nil, q: nil)
    list = list.select { |e| e.status == status } if STATUSES.include?(status)
    term = q.to_s.strip.downcase
    return list if term.empty?

    list.select { |e| [ e.name, e.key, e.model ].any? { |v| v.to_s.downcase.include?(term) } }
  end

  def read(file)
    data = YAML.safe_load_file(file, permitted_classes: [ Date ]) || {}
    list = data.is_a?(Hash) ? data["aparelhos"] : nil
    raise Error, "#{file}: falta a lista `aparelhos`" unless list.is_a?(Array)

    list
  rescue Psych::Exception => e
    raise Error, "#{file}: YAML inválido (#{e.message})"
  end

  def build(row, n, names, today)
    raise Error, "linha #{n}: esperado um item com #{FIELDS.join(', ')}" unless row.is_a?(Hash)

    extra = row.keys.map(&:to_s) - FIELDS
    raise Error, "linha #{n}: campo desconhecido #{extra.join(', ')}" if extra.any?

    key, model, status = row["chave"].to_s, row["modelo"].to_s.strip, row["status"].to_s
    raise Error, "linha #{n}: chave #{key.inspect} não é driver nem integração (Drivers::REGISTRY sem virtual + Integrations.plugins)" unless names.key?(key)
    raise Error, "linha #{n} (#{key}): status #{status.inspect} inválido (#{STATUSES.join(' | ')})" unless STATUSES.include?(status)
    raise Error, "linha #{n} (#{key}): falta o modelo" if model.empty?

    date = parse_date(row["data"], n, key)
    raise Error, "linha #{n} (#{key}): data #{date} no futuro" if date && date > today
    raise Error, "linha #{n} (#{key}): #{status} exige a data do último teste" if date.nil? && status != "nao_testado"

    where = row["onde"].to_s.strip.presence
    raise Error, "linha #{n} (#{key}): testado_em_casa exige onde testou" if status == "testado_em_casa" && where.nil?

    Entry.new(key: key, name: names[key], model: model, status: status, tested_on: date, where: where, note: row["obs"].to_s.strip.presence)
  end

  def parse_date(value, n, key)
    return nil if value.blank?
    return value if value.is_a?(Date)

    Date.strptime(value.to_s, "%Y-%m-%d")
  rescue Date::Error
    raise Error, "linha #{n} (#{key}): data #{value.inspect} fora do formato AAAA-MM-DD"
  end
end
