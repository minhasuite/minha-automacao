module Packages
  # Exportar a casa como kit (issues#162): o caminho de ida do importador de
  # kits (Packages::Kit + Packages::Refs). Do local sai um manifesto com
  # automações, cenas, scripts, helpers, regras de alerta e painéis, no mesmo
  # formato que `Packages.install!` lê:
  #
  # - ponto ou área fixos viram **papéis** (`fields`, um `Dashboards::Export::Refs`
  #   para o kit inteiro: o mesmo ponto em vários itens = um papel só);
  # - id de cena, script, helper, automação ou regra de alerta que vai no kit
  #   (inclusive o ponto do helper, do script e da automação) vira o marcador
  #   `{{ items.<tipo>.<key>[.point] }}`, nunca papel;
  # - registro citado e fora da escolha entra junto sozinho (fechamento
  #   transitivo) e aparece em `added`;
  # - segredo, cabeçalho, URL com usuário/senha, IP ou token e texto com IP/MAC
  #   saem vazios (ou com `[preencher]` no texto) e anotados em `fill` do item;
  #   canal de mensageiro e aviso para uma pessoa saem, com aviso;
  # - cada item sai da versão publicada; automação, script ou painel nunca
  #   publicado fica fora, com aviso. Item que ainda cita um registro que não
  #   vai no kit (conjunto de dados, integração, etiqueta…) também fica fora.
  #
  # Ponto citado pela chave dentro de texto Liquid (`points["sala.luz"]`)
  # continua como texto. `KitExport.call(site, types:, ids:)` → Result.
  class KitExport
    TYPES = %w[helper script scene automation alert_rule dashboard].freeze
    FILL = "[preencher]".freeze
    UUID = /\h{8}-\h{4}-\h{4}-\h{4}-\h{12}/
    UUID_EXACT = /\A#{UUID}\z/
    # Chaves que guardam endereço: só saem quando não têm nada da rede (URL pública).
    URL_KEYS = %w[url stream_url rtsp image_url].freeze
    # Chaves de credencial e de rede (Sensitive::KEYS sem as de URL): o valor nunca sai.
    SECRET_KEYS = (Sensitive::KEYS - URL_KEYS + %w[headers]).freeze
    PRIVATE_HOST = /\A(localhost|[^.]+|.+\.(local|lan|home|internal|localdomain))\z/i
    SKIP = /\A(user:#{UUID}|messenger:#{UUID})\z/

    Result = Struct.new(:kit, :added, :warnings, :fill, :roles, :error, keyword_init: true) do
      def ok? = error.nil?
      def filename = "#{kit['key']}.json"
      def json = JSON.pretty_generate(kit)
    end

    def self.call(site, types: nil, ids: nil) = new(site, types: types, ids: ids).call

    # O que dá para escolher na tela: tipo → [registro, publicado?].
    def self.choices(site)
      TYPES.index_with { |t| scope(site, t).to_a.map { |r| [ r, exportable?(t, r) ] } }
    end

    def self.scope(site, type)
      case type
      when "automation" then site.automations.ordered
      when "script" then site.scripts.ordered
      when "scene" then site.scenes.order(:name)
      when "helper" then site.points.helpers.order(:name)
      when "alert_rule" then site.alert_rules.order(:name)
      when "dashboard" then site.dashboards.where(auto: false).order(:position, :name)
      end
    end

    def self.exportable?(type, record)
      case type
      when "automation", "script" then record.published?
      when "dashboard" then record.version.positive?
      else true
      end
    end

    def self.label(type) = Packages.item_type(type).label

    attr_reader :site

    def initialize(site, types: nil, ids: nil)
      @site = site
      @ids = ids.respond_to?(:to_h) && ids.present? ? ids.to_h.to_h { |k, v| [ k.to_s, Array(v).map(&:to_s) ] } : nil
      list = types.nil? ? (@ids ? @ids.keys : TYPES) : Array(types).map(&:to_s)
      @types = TYPES & list
      @warnings = []
      @added = []
    end

    def call
      index!
      selected = @types.flat_map do |t|
        rows = self.class.scope(site, t).to_a
        rows = rows.select { |r| @ids[t].include?(r.id.to_s) } if @ids&.key?(t)
        rows.filter_map do |r|
          next [ t, r ] if self.class.exportable?(t, r)

          warn(:unpublished, t, r)
          nil
        end
      end
      collect(selected)
      items = build
      finish(items)
    end

    private

    def name_of(_type, rec) = rec.name.to_s
    def warn(key, type, rec, **) = @warnings << I18n.t(key, scope: "packages.export.warnings", type: self.class.label(type).downcase, name: name_of(type, rec), **)

    # id → dono: registros que podem ir no kit e o ponto do helper/script/automação.
    def index!
      @records = {}
      @owner = {}
      TYPES.each do |type|
        self.class.scope(site, type).each do |r|
          next unless self.class.exportable?(type, r)

          @records[[ type, r.id ]] = r
          @owner[r.id.to_s] = [ type, r.id, nil ] if Refs::TARGETS.include?(type) # painel não é apontado por id
        end
      end
      site.points.where("points.address ? 'script_id' OR points.address ? 'automation_id'").find_each do |p|
        if (sid = p.address["script_id"]) && @records[[ "script", sid ]] then @owner[p.id] = [ "script", sid, "point" ]
        elsif (aid = p.address["automation_id"]) && @records[[ "automation", aid ]] then @owner[p.id] = [ "automation", aid, "point" ]
        end
      end
    end

    # Fechamento transitivo: o registro citado entra junto (visitados = `@keys`).
    def collect(selected)
      @keys = {}
      @raw = []
      chosen = selected.map { |ty, r| [ ty, r.id ] }
      queue = selected.dup
      taken = Hash.new { |h, k| h[k] = [] }
      until queue.empty?
        type, rec = queue.shift
        next if @keys.key?([ type, rec.id ])

        raw = raw_item(type, rec) or next
        key = Dashboards::Export.slug(name_of(type, rec), type.tr("_", "-"))
        base = key
        n = 1
        key = "#{base.first(56)}-#{n += 1}" while taken[type].include?(key)
        taken[type] << key
        @keys[[ type, rec.id ]] = key
        @raw << [ type, rec, key, raw ]
        @added << { "type" => type, "key" => key, "name" => name_of(type, rec) } unless chosen.include?([ type, rec.id ])
        ids_in(raw).each do |id|
          owner = @owner[id] or next
          ot, oid, = owner
          queue << [ ot, @records[[ ot, oid ]] ] unless @keys.key?([ ot, oid ])
        end
      end
    end

    def ids_in(obj)
      case obj
      when Hash then obj.values.flat_map { |v| ids_in(v) }
      when Array then obj.flat_map { |v| ids_in(v) }
      when String, Integer then obj.to_s.scan(UUID)
      else []
      end.uniq
    end

    # O item como o importador lê, ainda com os ids do local; nil = não dá para levar.
    def raw_item(type, rec)
      base = { "type" => type, "name" => name_of(type, rec) }
      case type
      when "automation", "script"
        item = base.merge("description" => rec.description.presence, "mode" => rec.mode, "definition" => rec.definition.deep_dup)
        type == "script" ? item.merge("icon" => rec.icon.presence, "fields" => rec.fields.presence).compact : item.compact
      when "scene"
        base.merge("items" => rec.items.map { |i| { "point" => i["point_id"], "command" => i["command"], "value" => i["value"] }.compact })
      when "helper" then helper_item(base, rec)
      when "alert_rule"
        steps = Array(rec.escalation)
        warn(:escalation, type, rec) if steps.size > 1
        base.merge("point" => rec.point_id, "operator" => rec.operator, "value" => rec.value, "for_s" => rec.for_s, "severity" => rec.severity,
                   "message" => rec.message.presence, "auto_resolve" => rec.auto_resolve, "repeat_s" => rec.repeat_s,
                   "channels" => Array(steps.first&.dig("channels")).presence).compact
      when "dashboard"
        base.merge("icon" => rec.icon.presence, "definition" => rec.published.deep_dup).compact
      end
    end

    # O formulário do helper a partir do ponto (o caminho inverso do `assign`
    # do plugin), conferido pelo próprio importador; se não serve, o helper não
    # vai e quem o cita recebe um papel no lugar.
    def helper_item(base, point)
      plugin = HelperTypes.for(point) or return nil
      a = point.address.to_h
      names = (plugin.fields.map(&:to_s) + plugin.form_spec.map { |n, *| n.to_s }).uniq
      form = names.each_with_object({}) do |n, h|
        spec = plugin.form_spec.find { |s| s.first.to_s == n }
        v = if spec&.dig(2, :value) then spec[2][:value].call(point)
        elsif n == "source" then Array(a["sources"]).first
        elsif a.key?(n) then a[n]
        elsif point.has_attribute?(n) then point[n]
        elsif point.respond_to?(n) then point.public_send(n)
        end
        v = v.map { |k, x| "#{k}: #{x}" }.join("\n") if v.is_a?(Hash)
        v = v.to_f % 1 == 0 ? v.to_i : v.to_f if v.is_a?(BigDecimal)
        h[n] = v unless v.nil?
      end
      form["icon"] = point.icon if point.icon.present?
      form["restore"] = a.fetch("restore", true)
      item = base.merge("helper" => point.helper, "form" => form)
      return item if Items::HelperItem.errors(site, item).empty?

      warn(:helper, "helper", point)
      nil
    end

    # Segredos e rede fora, ids trocados; item que ainda cita registro de fora sai (em cascata).
    def build
      @refs = Dashboards::Export::Refs.new(site)
      @fill = []
      items = @raw.map do |type, rec, key, raw|
        @paths = []
        @loose = false
        body = clean(raw.except("type", "name"), [])
        body = swap(body, [])
        item = { "type" => type, "key" => key, "name" => raw["name"] }.merge(body)
        item["fill"] = @paths if @paths.any?
        [ item, rec, @loose ]
      end
      out = items.reject { |item, rec, loose| warn(:loose, item["type"], rec) if loose }.map(&:first)
      loop do
        have = out.map { |i| [ i["type"], i["key"] ] }
        gone = out.select { |i| (Refs.targets(i) - have).any? }
        break if gone.empty?

        gone.each { |i| @warnings << I18n.t("packages.export.warnings.cascade", type: self.class.label(i["type"]).downcase, name: i["name"]) }
        out -= gone
      end
      out
    end

    def finish(items)
      used = items.flat_map { |i| Dashboards::Placeholders.names(i, "fields") }.uniq
      roles = @refs.fields.select { |f| used.include?(f["key"]) }.map { |f| f.merge("required" => false) }
      kept = items.map { |i| [ i["type"], i["key"] ] }
      @added.select! { |a| kept.include?([ a["type"], a["key"] ]) }
      ordered = Refs.order(items.sort_by.with_index { |i, n| [ TYPES.index(i["type"]), n ] }).map(&:first)
      @warnings << I18n.t("packages.export.warnings.cycle", items: Refs.cycle(ordered).map { |ty, k| "#{ty}:#{k}" }.join(" → ")) if Refs.cycle(ordered)
      fill = ordered.flat_map do |i|
        Array(i["fill"]).map { |p| { "type" => i["type"], "key" => i["key"], "name" => i["name"], "path" => p, "label" => fill_label(p) } }
      end
      kit = Dashboards::Export.manifest(Dashboards::Export.slug(site.name, "kit"), site.name, I18n.t("packages.export.description", site: site.name), ordered)
      kit["fields"] = roles if roles.any?
      Result.new(kit: kit, added: @added, warnings: @warnings.uniq, fill: fill, roles: roles, error: limit_error(kit))
    end

    def limit_error(kit)
      n = kit["items"].size
      return I18n.t("packages.export.errors.empty") if n.zero?
      return I18n.t("packages.export.errors.items", n: n, max: MAX_ITEMS) if n > MAX_ITEMS
      return I18n.t("packages.export.errors.roles", n: kit["fields"].size, max: Dashboards::Presets::DataPreset::MAX_FIELDS) if Array(kit["fields"]).size > Dashboards::Presets::DataPreset::MAX_FIELDS

      size = JSON.pretty_generate(kit).bytesize
      I18n.t("packages.export.errors.bytes", kb: (size / 1024.0).ceil, max: MAX_BYTES / 1024) if size > MAX_BYTES
    end

    def fill_label(path)
      last = path.split(".").reject { |s| s.match?(/\A\d+\z/) }.last.to_s
      I18n.t("packages.export.fields.#{last}", default: last)
    end

    # Segredo, credencial e dado de rede → vazio (ou [preencher] no texto) + caminho em `fill`.
    def clean(obj, path, key = nil)
      case obj
      when Hash
        return blank(path) if obj.keys == [ "enc" ]

        obj.each_with_object({}) do |(k, v), h|
          v = clean(v, path + [ k ], k)
          h[k] = v unless v.equal?(:drop)
        end
      when Array
        list = obj.reject { |v| v.is_a?(String) && SKIP.match?(v) && skip!(v) }
        list = Notifier.default_channels if list.empty? && obj.any? && key.to_s == "channels"
        list.each_with_index.map { |v, i| clean(v, path + [ i.to_s ], key) }
      when String
        k = key.to_s.downcase
        return skip!(obj) && :drop if SKIP.match?(obj)
        return obj.empty? ? obj : blank(path) if SECRET_KEYS.include?(k)
        return private_url?(obj) ? blank(path) : obj if URL_KEYS.include?(k)

        scrub(obj, path)
      else obj
      end
    end

    def skip!(value)
      @warnings << (value.start_with?("user:") ? I18n.t("packages.export.warnings.person") : I18n.t("packages.export.warnings.messenger"))
      true
    end

    def blank(path)
      @paths << path.join(".")
      ""
    end

    def scrub(text, path)
      out = text.gsub(Sensitive::PATTERNS[2]) { |url| private_url?(url) ? FILL : url }
      out = out.gsub(Sensitive::PATTERNS[0], FILL).gsub(Sensitive::PATTERNS[1], FILL)
      @paths << path.join(".") if out != text
      out
    end

    # URL com usuário/senha, com IP ou host da rede local, ou com parâmetro sensível.
    def private_url?(url)
      s = url.to_s
      return true if s.match?(%r{\A[a-z][a-z0-9+.-]*://[^/\s?#]*@}i)
      return true if s.match?(Sensitive::PATTERNS[0]) || s.match?(/\[[0-9a-f:]+\]/i)

      host = s[%r{\A[a-z][a-z0-9+.-]*://([^/\s?#:]+)}i, 1]
      return true if host && !host.include?("{{") && host.match?(PRIVATE_HOST)

      query = s.split("?", 2)[1].to_s
      query.split(/[&;]/).any? { |pair| Sensitive::KEYS.include?(CGI.unescape(pair.split("=", 2).first.to_s).downcase) }
    end

    # Id do local → marcador `items` (registro do kit) ou papel (ponto/área); o que sobrar marca o item.
    # Endereço com id que não vai no kit ("/paineis/<id>" no toque do aviso) sai vazio para preencher, em vez de tirar o item.
    def swap(obj, path, key = nil)
      case obj
      when Hash then obj.to_h { |k, v| [ k, swap(v, path + [ k ], k) ] }
      when Array then obj.each_with_index.map { |v, i| swap(v, path + [ i.to_s ], key) }
      when Integer then (m = marker(obj.to_s)) ? m : obj
      when String
        return obj unless obj.match?(UUID)
        return marker(obj) || loose!(obj) if obj.match?(UUID_EXACT)
        return blank(path) if URL_KEYS.include?(key.to_s) && obj.scan(UUID).any? { |id| marker(id).nil? }

        obj.gsub(UUID) { |id| marker(id) || loose!(id) }
      else obj
      end
    end

    def loose!(id)
      @loose = true
      id
    end

    def marker(id)
      if (o = @owner[id]) && (key = @keys[o.first(2)])
        "{{ items.#{o[0]}.#{key}#{".#{o[2]}" if o[2]} }}"
      elsif (role = @refs.entry(id))
        "{{ fields.#{role} }}"
      end
    end
  end
end
