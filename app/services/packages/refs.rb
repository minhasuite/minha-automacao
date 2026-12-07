module Packages
  # Referência entre itens do kit (issues#150): `{{ items.<tipo>.<key> }}` num
  # texto de automação, script, cena, regra de alerta ou painel vira o id do
  # registro que o item `<tipo>`/`<key>` do mesmo manifesto gravou nesta
  # instalação (Package#installed, os `refs`):
  #
  #   items.scene.<key>         → id da cena (campo `scene` da ação "Acionar cena")
  #   items.script.<key>        → id do script (campo `script` da ação "Executar script")
  #   items.script.<key>.point  → id do ponto do script (widget, comando por ponto)
  #   items.helper.<key>        → id do ponto do helper (gatilho, condição, passo, alerta, widget)
  #   items.automation.<key>[.point] → id da automação (ou do ponto liga/desliga dela, AutomationPoints)
  #   items.alert_rule.<key>    → id da regra de alerta (campo `alert_rule` das ações)
  #
  # Quem é apontado instala antes (`order`, topológica com o desempate de
  # antes: `position` do tipo e ordem no manifesto); ciclo é erro. Não é
  # Liquid: como o `{{ fields.x }}`, é troca de dado por dado antes de validar.
  module Refs
    MARK = /\{\{\s*items\.([^{}\s]*)\s*\}\}/
    EXACT = /\A\s*\{\{\s*items\.([^{}\s]*)\s*\}\}\s*\z/
    # Tipos que dá para apontar e os que podem apontar.
    # issues#162: a exportação (Packages::KitExport) também aponta para automação
    # (o ponto dela) e regra de alerta, e o helper calculado aponta para outro helper.
    TARGETS = %w[scene script helper automation alert_rule].freeze
    SOURCES = %w[automation script scene alert_rule dashboard helper].freeze
    SUFFIXES = { "script" => %w[point], "automation" => %w[point] }.freeze
    # Id de exemplo enquanto não há instalação (validar, pré-visualizar), como o Kit#sample.
    SAMPLE = "sample".freeze

    module_function

    # Caminhos dos marcadores ("scene.saindo", "script.boa-noite.point"), sem repetir.
    def paths(obj)
      case obj
      when Hash then obj.values.flat_map { |v| paths(v) }.uniq
      when Array then obj.flat_map { |v| paths(v) }.uniq
      when String then obj.scan(MARK).map(&:first).uniq
      else []
      end
    end

    def any?(obj) = paths(obj).any?

    # "script.boa-noite.point" → ["script", "boa-noite", "point"]
    def parse(path)
      type, key, *rest = path.split(".")
      [ type, key, rest.join(".").presence ]
    end

    # Itens apontados → [[tipo, key]].
    def targets(obj) = paths(obj).map { |p| parse(p).first(2) }.uniq

    # Erros de estrutura dos marcadores (tipo, key, sufixo e ciclo). Independe
    # do local: o tipo valida o item só na instalação, já com os ids reais.
    def errors(manifest)
      indexed = Array(manifest.to_h["items"]).each_with_index.select { |i, _n| i.is_a?(Hash) && i["key"].is_a?(String) }
      items = indexed.map(&:first)
      have = items.map { |i| [ i["type"], i["key"] ] }
      list = []
      indexed.each do |item, n|
        where = "item #{n + 1} (#{item['key']})"
        found = paths(item)
        next if found.empty?
        next list << "#{where}: #{I18n.t('packages.refs.errors.source', types: SOURCES.join(', '))}" unless SOURCES.include?(item["type"])

        found.each do |path|
          type, key, suffix = parse(path)
          msg = if TARGETS.exclude?(type) then I18n.t("packages.refs.errors.type", types: TARGETS.join(", "))
          elsif have.exclude?([ type, key ]) then I18n.t("packages.refs.errors.key", type: type, key: key.to_s)
          elsif suffix && Array(SUFFIXES[type]).exclude?(suffix) then I18n.t("packages.refs.errors.suffix", suffix: suffix)
          end
          list << "#{where}: {{ items.#{path} }}: #{msg}" if msg
        end
      end
      cycle = cycle(items)
      list << I18n.t("packages.refs.errors.cycle", items: cycle.map { |t, k| "#{t}:#{k}" }.join(" → ")) if cycle
      list
    end

    # Primeiro ciclo de referências ([[tipo, key], ..., o primeiro de novo]) ou nil.
    def cycle(items)
      graph = items.to_h { |i| [ [ i["type"], i["key"] ], targets(i) ] }
      state = {}
      walk = lambda do |node, stack|
        return stack[stack.index(node)..] + [ node ] if state[node] == :open
        return nil if state[node] == :done || !graph.key?(node)

        state[node] = :open
        found = graph[node].lazy.filter_map { |t| walk.(t, stack + [ node ]) }.first
        state[node] = :done
        found
      end
      graph.keys.lazy.filter_map { |n| walk.(n, []) }.first
    end

    # [[item, índice]] na ordem de instalação: quem é apontado antes de quem
    # aponta; entre os livres, o `position` do tipo e a ordem no manifesto (sem
    # marcador `items`, a mesma ordem da parte 1). Em ciclo (recusado antes), o resto na ordem de sempre.
    def order(items)
      pending = Array(items).each_with_index.select { |i, _n| i.is_a?(Hash) && Packages.item_type(i["type"]) }
                            .sort_by { |i, n| [ Packages.item_type(i["type"]).position, n ] }
      inside = pending.map { |i, _n| [ i["type"], i["key"] ] }
      done = []
      out = []
      until pending.empty?
        nxt = pending.find { |i, _n| (targets(i) & inside - [ [ i["type"], i["key"] ] ] - done).empty? } || pending.first
        pending.delete(nxt)
        done << [ nxt[0]["type"], nxt[0]["key"] ]
        out << nxt
      end
      out
    end

    # Troca os marcadores pelo que o bloco devolver (tipo, key, sufixo). Texto
    # que é só o marcador vira o valor; valor vazio some (chave sai, item de lista sai).
    def fill(obj, &lookup)
      case obj
      when Hash
        obj.each_with_object({}) do |(k, v), h|
          v = fill(v, &lookup)
          h[k] = v unless v.nil?
        end
      when Array then obj.map { |v| fill(v, &lookup) }.compact
      when String
        if (m = obj.match(EXACT)) then lookup.call(*parse(m[1]))
        else obj.gsub(MARK) { lookup.call(*parse(Regexp.last_match(1))).to_s }
        end
      else obj
      end
    end

    # Id do registro gravado nesta instalação (`refs`); nil = não entrou.
    def id(refs, type, key, suffix)
      r = Array(refs).find { |x| x["type"] == type && x["key"] == key } or return nil
      suffix == "point" ? r["point_id"] : r["id"]
    end

    # O item aponta para um que ficou de fora (`gone`: [tipo, key] → item)? → o motivo traduzido.
    def reason(item, gone)
      hit = targets(item).find { |x| gone.key?(x) } or return nil
      t, k = hit
      type = Packages.item_type(t)
      I18n.t("packages.refs.reason", type: type.label.downcase, name: type.title(gone[[ t, k ]]))
    end
  end
end
