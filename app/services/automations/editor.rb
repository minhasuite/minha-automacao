module Automations
  # Operações do editor visual no rascunho: cada bloco (gatilho, condição,
  # ação, opção) tem um caminho ("actions.2.then.0") e o formulário dele
  # manda os campos como texto; aqui viram o JSON da DSL pelo tipo do campo
  # (os campos do plugin do bloco, Automations::Block). Bloco pela metade
  # pode ficar no rascunho: a validação completa barra só a publicação.
  class Editor
    # Nome da lista → tipo de bloco que ela aceita.
    LISTS = { "triggers" => :triggers, "conditions" => :conditions, "while" => :conditions, "until" => :conditions,
              "actions" => :actions, "then" => :actions, "else" => :actions, "default" => :actions, "options" => :options }.freeze

    attr_reader :definition

    def initialize(definition, site)
      @definition = definition.deep_dup.presence || Dsl.empty
      @site = site
    end

    def self.list_kind(path) = LISTS.fetch(path.to_s.split(".").last) { raise KeyError, "lista" }

    # Novo bloco no fim da lista; devolve o caminho dele.
    def add(list_path, type)
      kind = self.class.list_kind(list_path)
      node = kind == :options ? { "conditions" => [], "actions" => [] } : new_block(kind, type)
      list = list_at(list_path, create: true)
      list << node
      "#{list_path}.#{list.size - 1}"
    end

    # Campos do formulário (texto) → valores do bloco. Campo vazio some.
    def update(path, form)
      node = dig(path)
      kind = self.class.list_kind(path.split(".")[0..-2].join("."))
      spec = Dsl.spec(kind, node["type"]) or raise KeyError, "tipo"
      form = form.to_h.stringify_keys
      point = @site.points.find_by(id: node["point"]) if node["point"]
      spec.fields.each do |fd|
        next if Dsl.list_kind?(fd.kind) || !form.key?(fd.name)
        next if fd.kind == :secret && form[fd.name].blank? # vazio = mantém o guardado

        value = fd.kind == :script_fields ? script_fields(form[fd.name], node) : cast(fd, form[fd.name], point)
        point = @site.points.find_by(id: value) if fd.kind.in?(%i[point writable_point])
        value.nil? ? node.delete(fd.name) : node[fd.name] = value
      end
      path
    end

    def move(path, dir)
      list, i = parent(path)
      j = dir == "up" ? i - 1 : i + 1
      return path unless j.between?(0, list.size - 1)

      list[i], list[j] = list[j], list[i]
      path.sub(/\d+\z/, j.to_s)
    end

    # ondaA1 (A7): liga/desliga o bloco (`enabled: false`) sem apagar.
    def toggle(path)
      node = dig(path)
      node["enabled"] == false ? node.delete("enabled") : node["enabled"] = false
      path
    end

    # Cópia do bloco logo abaixo dele (o menu do bloco); devolve o caminho da cópia.
    def duplicate(path)
      list, i = parent(path)
      list.insert(i + 1, list[i].deep_dup)
      path.sub(/\d+\z/, (i + 1).to_s)
    end

    def remove(path)
      list, i = parent(path)
      list.delete_at(i)
    end

    # issues#124: "Usar pôr do sol" — o gatilho de horário vira o do sol com o
    # deslocamento sugerido (SunSuggestion), com os mesmos dias e id.
    def use_sunset(path, offset_min)
      list, i = parent(path)
      raise KeyError, "sol" unless path.start_with?("triggers.") && SunSuggestion.fixed_time?(list[i])

      list[i] = SunSuggestion.sun_trigger(list[i], offset_min)
      path
    end

    private

    def new_block(kind, type)
      spec = Dsl.spec(kind, type) or raise KeyError, "tipo"
      { "type" => type }.merge(spec.defaults.deep_dup)
    end

    # Campos do script chamado: texto do formulário → tipo do campo (vazio some).
    def script_fields(raw, node)
      script = @site.scripts.find_by(id: node["script"]) if node["script"].is_a?(String)
      return nil unless script && raw.respond_to?(:to_h)

      raw.to_h.stringify_keys.slice(*script.fields.pluck("name")).compact_blank.presence&.then { |h| script.cast_fields(h) }
    end

    def cast(fd, raw, point)
      raw = raw.compact_blank if raw.is_a?(Array)
      return nil if raw.blank? && raw != false

      case fd.kind
      when :number then Float(raw.to_s.tr(",", "."), exception: false)&.then { |n| n % 1 == 0 ? n.to_i : n } || raw
      when :value then point ? point.cast(raw.to_s) : raw
      when :bool then ActiveModel::Type::Boolean.new.cast(raw)
      when :days
        days = Array(raw).map(&:to_i).uniq.sort
        days.size == 7 ? nil : days
      when :channels, :cameras, :points, :areas, :tags then Array(raw)
      when :buttons then buttons(raw)
      when :ai_output then Ai::Output.parse(raw)
      when :kv then kv(raw)
      else raw.to_s.strip.presence
      end
    end

    # "campo: texto {{ liquid }}", um por linha → {campo => texto}.
    def kv(raw)
      raw.to_s.lines.filter_map { |l| k, v = l.split(":", 2); [ k.strip, v.strip ] if v && k.strip.present? }.to_h.presence
    end

    # "sim: Sim" e "nao: Agora não", um por linha → [{id, title}] (linha sem ":" usa o texto como id e título).
    # "fechar: Fechar -> garagem.portao pulse" → o botão também comanda o ponto (+ valor opcional).
    def buttons(raw)
      raw.to_s.lines.filter_map do |line|
        line, cmd = line.split(" -> ", 2)
        id, title = line.include?(":") ? line.split(":", 2).map(&:strip) : [ line.strip.parameterize(separator: "_"), line.strip ]
        point, command, value = cmd.to_s.strip.split(/\s+/, 3)
        { "id" => id.downcase, "title" => title, "point" => point, "command" => command, "value" => value }.compact if id.present? && title.present?
      end.presence
    end

    def parent(path)
      parts = path.split(".")
      list = list_at(parts[0..-2].join("."))
      i = Integer(parts.last)
      raise KeyError, "bloco" unless list && i < list.size

      [ list, i ]
    end

    def list_at(path, create: false)
      parts = path.split(".")
      holder = parts.size == 1 ? @definition : dig(parts[0..-2].join("."))
      raise KeyError, "lista" unless holder.is_a?(Hash)

      holder[parts.last] = [] if create && !holder[parts.last].is_a?(Array)
      holder[parts.last]
    end

    def dig(path)
      path.split(".").reduce(@definition) do |node, part|
        next_node = node.is_a?(Array) ? node[Integer(part)] : node.fetch(part)
        raise KeyError, path if next_node.nil?

        next_node
      end
    rescue ArgumentError, TypeError, IndexError
      raise KeyError, path
    end
  end
end
