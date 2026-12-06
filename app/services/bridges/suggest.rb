# Sugestões da tela da ponte (issues#118), iguais para toda ponte de `Bridges::PLUGINS`:
#   points  → ids que valem expor ("Marcar sugeridos", ?sugerir=1): ponto que a ponte entende,
#             de aparelho real (fora os virtuais internos, `Device::INTERNAL_IDS`), sem risco
#             crítico e fora da skill da Alexa (senão aparece duas vezes lá);
#   names   → nome falado sugerido por ponto, sem repetir na ponte;
#   alexa   → plano do "Copiar da skill da Alexa": o que entra (com o nome que a Alexa já ouve)
#             e o que fica de fora (crítico, nome repetido).
# Nomes comparados como a ponte publica (`BridgeExposure.name_key`: sem caixa nem acento).
module Bridges
  module Suggest
    module_function

    LIMIT = 60 # tamanho máximo de `BridgeExposure#name`; corta antes de comparar, senão o corte repete nome.

    # candidates: [[ponto, tipo]] de `Bridges.candidates`.
    def points(candidates)
      candidates.filter_map { |p, _| p.id if suggest?(p) }.to_set
    end

    def suggest?(point) = !point.device&.internal? && point.risk != "critical" && !point.alexa_exposed

    # {ponto.id => nome} para os pontos sem nome salvo na ponte (exposed: {ponto.id => BridgeExposure}).
    # O nome salvo dos outros fica reservado; dois pontos com o mesmo nome viram "título contexto".
    def names(candidates, exposed)
      taken = exposed.values.filter_map { |e| BridgeExposure.name_key(e.name) if e.name.present? }.to_set
      open = candidates.map(&:first).reject { |p| exposed[p.id]&.name.present? }
      base = open.to_h { |p| [ p.id, p.alexa_name.presence || p.display_names.first ] }
      counts = base.values.map { |n| BridgeExposure.name_key(n) }.tally
      open.to_h do |p|
        name = base[p.id]
        key = BridgeExposure.name_key(name)
        name = [ p.display_names.first, p.display_names.last || p.name ].uniq.join(" ") if counts[key] > 1 || taken.include?(key)
        name = unique(name.truncate(LIMIT, omission: ""), taken)
        taken << BridgeExposure.name_key(name)
        [ p.id, name ]
      end
    end

    def unique(name, taken)
      return name unless taken.include?(BridgeExposure.name_key(name))

      (2..).lazy.map { |i| "#{name.truncate(LIMIT - " #{i}".size, omission: "")} #{i}" }.find { |n| !taken.include?(BridgeExposure.name_key(n)) }
    end

    # Plano da cópia: { copy: [[ponto, nome]], critical: [ponto], duplicate: [[ponto, nome]] }.
    # Os pontos copiados que já estão na ponte trocam de nome, então o nome antigo deles não conta.
    def alexa(candidates, exposed)
      skill = candidates.map(&:first).select(&:alexa_exposed)
      critical, rest = skill.partition { |p| p.risk == "critical" }
      moving = rest.to_set(&:id)
      taken = exposed.values.reject { |e| moving.include?(e.point_id) }.to_set { |e| BridgeExposure.name_key(e.label) }
      plan = { copy: [], critical: critical, duplicate: [] }
      rest.each do |p|
        key = BridgeExposure.name_key(p.alexa_label)
        (taken.include?(key) ? plan[:duplicate] : plan[:copy]) << [ p, p.alexa_label ]
        taken << key
      end
      plan
    end
  end
end
