# Biblioteca aberta de códigos IR (issues#414): conjuntos por marca/modelo em
# config/ir_codes/<tipo>/<id>.json (hoje só `climate`, do SmartIR; origem,
# licença e como somar marca no README de lá). A busca lê só o `index.yml`;
# o JSON é lido (e guardado em memória) quando o conjunto é usado.
module IrCodes
  class Error < StandardError; end

  ROOT = Rails.root.join("config/ir_codes")
  LIMIT = 50

  module_function

  def index(kind = "climate")
    @index ||= {}
    @index[kind] ||= Array(YAML.safe_load_file(ROOT.join(kind, "index.yml"))[kind]).map { |e| e.transform_values { |v| v.is_a?(Array) ? v.map(&:to_s) : v.to_s } }.freeze
  end

  def mapping(kind = "climate")
    @mapping ||= {}
    @mapping[kind] ||= YAML.safe_load_file(ROOT.join(kind, "mapping.yml")).freeze
  end

  def entry(id, kind = "climate") = index(kind).find { |e| e["id"] == id.to_s }

  # Busca por marca, modelo ou id (todas as palavras, sem diferença de maiúsculas e acentos).
  def search(q, kind = "climate", limit: LIMIT)
    words = fold(q).split
    index(kind).select { |e| words.all? { |w| fold([ e["id"], e["manufacturer"], *e["models"] ].join(" ")).include?(w) } }.first(limit)
  end

  def fold(text) = I18n.transliterate(text.to_s).downcase

  # Texto do conjunto na tela: "Midea · MSY-12HRDN1 (1382)"; sem modelo, o aviso no lugar dele.
  def label(e) = "#{e['manufacturer']} · #{e['models'].presence&.join(', ') || I18n.t('ir_climate.no_model')} (#{e['id']})"

  def climate(id)
    e = entry(id) or return nil
    @climate ||= {}
    @climate[e["id"]] ||= Climate.new(e, JSON.parse(ROOT.join("climate", "#{e['id']}.json").read, allow_duplicate_key: true)) # o SmartIR tem chave repetida; vale a última
  end
end
