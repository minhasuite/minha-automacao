# Loja de pacotes (Pacote 3; o HACS do HA, só declarativo). Um pacote é um
# manifesto versionado (JSON ou YAML) num repositório git ou numa URL, com
# itens que entram nos registros que já existem: mapas de dados de aparelho,
# blueprints, modelos de painel, helpers e, nos kits (Packages::Kit, papéis
# com de-para), automações, scripts, cenas e regras de alerta, ligados entre si
# por `{{ items.<tipo>.<key> }}` (Packages::Refs). **Nunca código** (Ruby, JS,
# shell): só há os tipos de item de `ITEMS`, cada um vira registro validado
# pelo próprio registro, e nada do pacote é executado.
#
# Formato (docs/pacotes.md):
#   { "format": 1, "key": "luzes-basicas", "name": "...", "version": "1.2.0",
#     "description": "...", "items": [ { "type": "blueprint", "key": "...", ... } ] }
#
# Fonte nova (outro host de git) = classe em Packages::Sources + nome em
# `SOURCES`; tipo de item novo = classe em Packages::Items + nome em `ITEMS`.
module Packages
  class Error < StandardError; end

  FORMAT = 1
  MAX_BYTES = 512 * 1024
  MAX_ITEMS = 100
  KEY = /\A[a-z0-9][a-z0-9_-]{1,59}\z/
  VERSION = /\A\d+(\.\d+){0,3}([-+.][0-9A-Za-z.]+)?\z/
  FILES = %w[minha-automacao.json minha-automacao.yml minha-automacao.yaml].freeze
  SOURCES = %w[GithubRepo GitlabRepo ManifestUrl].freeze
  ITEMS = %w[DeviceMapItem BlueprintItem DashboardItem HelperItem CardItem PanelItem CardTemplateItem PresetItem AutomationItem ScriptItem SceneItem AlertRuleItem].freeze

  module_function

  def sources = SOURCES.map { |n| Sources.const_get(n) }
  def items = ITEMS.map { |n| Items.const_get(n) }
  def item_type(key) = items.find { |i| i.key == key.to_s }

  # URL do repositório ou do manifesto → [manifesto, url de onde veio].
  def fetch(url)
    url = url.to_s.strip
    source = sources.find { |s| s.match?(url) } or raise Error, I18n.t("packages.errors.url")
    last = nil
    source.candidates(url).each do |candidate|
      res = SafeHttp.get(candidate, timeout: 15)
      next last = I18n.t("packages.errors.status", url: candidate, status: res.status) if res.status == 404
      raise Error, "#{I18n.t('packages.errors.status', url: candidate, status: res.status)}." if res.status >= 400
      raise Error, I18n.t("packages.errors.too_big") if res.body.bytesize > MAX_BYTES

      return [ parse(res.body, candidate), candidate ]
    end
    raise Error, "#{I18n.t('packages.errors.not_found', files: FILES.join(', '))} #{last}".strip
  rescue SafeHttp::Error => e
    raise Error, I18n.t("packages.errors.download", error: e.message)
  end

  def parse(body, name = "")
    data = name.to_s.match?(/\.ya?ml\z/) ? YAML.safe_load(body, permitted_classes: [], aliases: false) : JSON.parse(body)
    raise Error, I18n.t("packages.errors.object") unless data.is_a?(Hash)

    data
  rescue JSON::ParserError, Psych::Exception => e
    raise Error, I18n.t("packages.errors.invalid", error: e.message.truncate(120))
  end

  # O de-para do manifesto no local (Packages::Kit): `given` = valores do pedido
  # (nil = não veio de-para), o guardado vem do pacote instalado.
  def kit(site, manifest, package = nil, given = nil, ai: nil) = Kit.new(site, manifest, given: given, stored: package&.field_values, ai: ai)

  # Erros do manifesto (vazio = válido). Cada item é validado pelo tipo dele,
  # já com os valores do de-para; item que espera papel obrigatório vazio só é
  # validado com os valores de exemplo (quando o tipo aceita, `sample?`). Item
  # com marcador `items` aqui só tem a estrutura conferida (Refs.errors): o
  # tipo dele valida na instalação, com os ids reais (`install!`).
  def errors(manifest, site, kit = nil)
    m = manifest.to_h
    kit ||= Kit.new(site, m)
    list = []
    list << I18n.t("packages.errors.format", expected: FORMAT) unless m["format"] == FORMAT
    list << I18n.t("packages.errors.key") unless m["key"].is_a?(String) && KEY.match?(m["key"])
    list << I18n.t("packages.errors.name") unless m["name"].is_a?(String) && m["name"].strip.present?
    list << I18n.t("packages.errors.version") unless m["version"].is_a?(String) && VERSION.match?(m["version"])
    items = m["items"]
    return list << I18n.t("packages.errors.items", max: MAX_ITEMS) unless items.is_a?(Array) && items.size.between?(1, MAX_ITEMS)

    list.concat(Kit.errors(m))
    list.concat(Refs.errors(m))
    keys = []
    items.each_with_index do |item, i|
      where = "item #{i + 1}"
      next list << "#{where}: #{I18n.t('packages.errors.item_object')}" unless item.is_a?(Hash)

      type = item_type(item["type"])
      next list << "#{where}: #{I18n.t('packages.errors.type', type: item['type'], types: ITEMS.map { |n| Items.const_get(n).key }.join(', '))}" unless type
      next list << "#{where}: #{I18n.t('packages.errors.item_key')}" unless item["key"].is_a?(String) && KEY.match?(item["key"])

      list << "#{where}: #{I18n.t('packages.errors.repeated', key: item['key'])}" if keys.include?([ type.key, item["key"] ])
      keys << [ type.key, item["key"] ]
      next if Refs.any?(item)

      filled = if kit.blocked?(item)
        type.sample? ? resolve(type, item, m, kit, values: kit.sample) : nil
      else
        resolve(type, item, m, kit)
      end
      list.concat(type.errors(site, filled).map { |e| "#{where} (#{item['key']}): #{e}" }) if filled
    end
    list + kit.errors
  end

  # O item pronto para o tipo: marcadores trocados pelos valores e o vínculo
  # com o resto do manifesto (`link`). nil = fica de fora (papel opcional
  # vazio ou aponta para item que ficou de fora, `gone`). `refs`: o que já
  # entrou nesta instalação (nil = sem instalação: o `items` vira o id de exemplo).
  def resolve(type, item, manifest, kit, refs: nil, values: nil, gone: {})
    if kit.names(item).any?
      item, vals = kit.expand(item, values || kit.values)
      item = type.fill(item, vals) or return nil
    end
    if Refs.any?(item)
      item = type.cut(item, gone) or return nil
      item = Refs.fill(item) { |t, k, suffix| refs ? Refs.id(refs, t, k, suffix) : Refs::SAMPLE }
    end
    type.link(item, manifest, refs)
  end

  # O que entra, muda, sai ou fica de fora se instalar/atualizar este
  # manifesto, na ordem do manifesto. `reason`: por que ficou de fora quando
  # aponta (`items`) para um item que ficou de fora (poda em cascata).
  def preview(site, manifest, package = nil, kit = nil)
    kit ||= Kit.new(site, manifest, stored: package&.field_values)
    items = Array(manifest["items"]).select { |i| i.is_a?(Hash) && item_type(i["type"]) }
    gone = {}
    rows = Refs.order(manifest["items"]).to_h do |item, n|
      type = item_type(item["type"])
      exists = package&.ref(type.key, item["key"])
      out = !kit.blocked?(item) && resolve(type, item, manifest, kit, gone: gone).nil?
      reason = (Refs.reason(item, gone) if out)
      gone[[ type.key, item["key"] ]] = item if out
      action = if out then exists ? "remove" : "skip"
      else exists ? "update" : "add"
      end
      note = type.note(site, exists) if exists && action == "update"
      [ n, { "type" => type.key, "type_label" => type.label, "key" => item["key"], "label" => type.title(item), "action" => action, "note" => note, "reason" => reason }.compact ]
    end
    plan = rows.sort.map(&:last)
    left = Array(package&.installed).reject { |r| items.any? { |i| i["type"] == r["type"] && i["key"] == r["key"] } }
    plan + left.map { |r| { "type" => r["type"], "type_label" => item_type(r["type"])&.label, "key" => r["key"], "label" => r["key"], "action" => "remove" } }
  end

  # Automações e scripts do pacote que a pessoa editou depois de instalar (saem junto ao remover).
  def edited(package, refs = edited_refs(package)) = refs.map { |r| item_type(r["type"]).title(package.items.find { |i| i["type"] == r["type"] && i["key"] == r["key"] } || { "key" => r["key"] }) }
  def edited_refs(package) = Array(package.installed).select { |r| item_type(r["type"])&.edited?(package.site, r) }

  # P2.3: o manifesto veio de um arquivo (exportado de outro painel), não de uma fonte.
  def local?(url) = !url.to_s.start_with?("https://")

  # Instala ou atualiza (mesma key no local). Tudo ou nada. `fields`: os
  # valores do de-para (papel → ponto, lista de pontos ou área); sem eles,
  # valem os guardados no pacote e as sugestões. Os itens que criam registro a
  # partir de outro (automação de blueprint) entram depois (`position`), e o
  # apontado por `items` antes de quem aponta (Refs.order). Cada registro é
  # reaproveitado por tipo + key, então os ids e as ligações não mudam.
  def install!(site, manifest, url, fields: nil)
    package = site.packages.find_or_initialize_by(key: manifest["key"])
    kit = Kit.new(site, manifest, given: fields, stored: package.field_values)
    errs = errors(manifest, site, kit)
    raise Error, errs.first(5).join(" ") if errs.any?

    ActiveRecord::Base.transaction do
      refs = []
      gone = {}
      package.edited_refs = edited_refs(package)
      Refs.order(manifest["items"]).each do |item, n|
        type = item_type(item["type"])
        ready = resolve(type, item, manifest, kit, refs: refs, gone: gone)
        next gone[[ type.key, item["key"] ]] = item unless ready

        # Com `items`, a validação do tipo só agora, com os ids desta instalação; o erro desfaz tudo.
        if Refs.any?(item) && (errs = type.errors(site, ready)).any?
          raise Error, errs.first(3).map { |e| "item #{n + 1} (#{item['key']}): #{e}" }.join(" ")
        end

        old = package.ref(type.key, item["key"])
        out = type.install!(site, ready, package, old&.dig("id"))
        refs << { "type" => type.key, "key" => item["key"] }.merge(out.is_a?(Hash) ? out : { "id" => out })
      end
      Array(package.installed).each do |r|
        next if refs.any? { |n| n["type"] == r["type"] && n["key"] == r["key"] }

        item_type(r["type"])&.uninstall!(site, r)
      end
      package.update!(name: manifest["name"].to_s.strip.first(120), version: manifest["version"], source_url: url, manifest: manifest, installed: refs,
                      field_values: kit.field_values)
    end
    DeviceMaps.reset!
    package
  end

  def uninstall!(package)
    ActiveRecord::Base.transaction do
      Array(package.installed).each { |r| item_type(r["type"])&.uninstall!(package.site, r) }
      package.destroy!
    end
    DeviceMaps.reset!
  end

  # Versão nova na fonte? → [manifesto, url, mais nova?]
  def check(package)
    manifest, url = fetch(package.source_url)
    [ manifest, url, newer?(manifest["version"], package.version) ]
  end

  def newer?(a, b)
    Gem::Version.new(a.to_s.tr("-+", "..")) > Gem::Version.new(b.to_s.tr("-+", ".."))
  rescue ArgumentError
    a.to_s != b.to_s
  end

  module Sources
    # https://github.com/dono/repo[.git][/tree/ref] → manifesto na raiz (raw).
    class GithubRepo
      RE = %r{\Ahttps://github\.com/([\w.-]+)/([\w.-]+?)(?:\.git)?(?:/tree/([\w./-]+?))?/?\z}

      def self.match?(url) = RE.match?(url)

      def self.candidates(url)
        owner, repo, ref = RE.match(url).captures
        FILES.map { |f| "https://raw.githubusercontent.com/#{owner}/#{repo}/#{ref || 'HEAD'}/#{f}" }
      end
    end

    # https://gitlab.com/grupo/repo[.git] → manifesto na raiz (raw).
    class GitlabRepo
      RE = %r{\Ahttps://gitlab\.com/([\w./-]+?)(?:\.git)?/?\z}

      def self.match?(url) = RE.match?(url) && !url.include?("/-/")
      def self.candidates(url) = FILES.map { |f| "https://gitlab.com/#{RE.match(url)[1]}/-/raw/HEAD/#{f}" }
    end

    # URL https direta do manifesto (.json, .yml ou .yaml).
    class ManifestUrl
      def self.match?(url) = url.match?(%r{\Ahttps://[^\s]+\.(json|ya?ml)(\?[^\s]*)?\z}i)
      def self.candidates(url) = [ url ]
    end
  end

  module Items
    class Base
      extend PluginTexts
      translates :label

      class << self
        attr_reader :key

        def describe(key:, label:)
          @key = key
          @label = label
        end

        def title(item) = item["name"].presence || item["key"]
        def errors(_site, _item) = []
        # Kits (issues#129): o item com os valores do de-para; nil = fica de
        # fora (usa papel opcional vazio). O tipo decide o que dá para podar.
        def fill(item, values)
          used = Dashboards::Placeholders.names(item, "fields")
          return nil if used.any? { |k| Dashboards::Placeholders.empty?(values[k]) }

          Dashboards::Placeholders.fill(item, "fields") { |path| values[path.split(".").first] }
        end

        # Liga o item ao resto do manifesto (`refs` = o que já entrou nesta instalação).
        def link(item, _manifest, _refs) = item
        # Marcador `items` que aponta para item que ficou de fora (`gone`): o
        # item sai junto (nil). Cena e painel podam só o passo ou o widget.
        def cut(item, gone) = Refs.targets(item).any? { |t| gone.key?(t) } ? nil : item
        # Valida com os valores de exemplo enquanto o papel obrigatório está vazio?
        def sample? = true
        # Ordem de instalação (maior = depois).
        def position = 0
        # Aviso do plano para o item instalado que vai ser atualizado.
        def note(_site, _ref) = nil
        # A pessoa mudou o registro depois de instalar?
        def edited?(_site, _ref) = false
        # → id do registro criado/atualizado (ou nil quando não há registro próprio).
        def install!(_site, _item, _package, _old_id) = nil
        def uninstall!(_site, _ref) = nil
        # Onde abrir o registro instalado (nil = sem tela própria).
        def path(_ref) = nil
        def routes = Rails.application.routes.url_helpers
      end
    end

    # Mapa de dados de aparelho (código Tuya, propriedade MIoT → ponto): só
    # dados, nas seções que `DeviceMaps::MERGEABLE` deixa (nada de regex).
    class DeviceMapItem < Base
      describe key: "device_map", label: "Mapa de dados"
      texts "pt-BR" => { or: "ou", map: "map precisa ser %{maps}.", data: "data precisa ser um objeto.", sections: "seções não permitidas: %{extra} (só %{allowed}).",
                         plain: "%{key} precisa ser objeto ou lista de dados simples." },
            en: { label: "Data map", or: "or", map: "map must be %{maps}.", data: "data must be an object.", sections: "sections not allowed: %{extra} (only %{allowed}).",
                  plain: "%{key} must be an object or a list of plain data." },
            es: { label: "Mapa de datos", or: "o", map: "map debe ser %{maps}.", data: "data debe ser un objeto.", sections: "secciones no permitidas: %{extra} (solo %{allowed}).",
                  plain: "%{key} debe ser un objeto o una lista de datos simples." }

      def self.title(item) = "#{item['name'].presence || item['key']} (#{item['map']})"

      def self.errors(_site, item)
        allowed = DeviceMaps::MERGEABLE[item["map"].to_s] or return [ text(:map, maps: DeviceMaps::MERGEABLE.keys.join(" #{text(:or)} ")) ]
        data = item["data"]
        return [ text(:data) ] unless data.is_a?(Hash) && data.any?

        extra = data.keys - allowed
        return [ text(:sections, extra: extra.join(", "), allowed: allowed.join(", ")) ] if extra.any?

        data.filter_map { |k, v| text(:plain, key: k) unless DeviceMaps.plain?(v) }
      end
    end

    # Blueprint (modelo de automação ou script): valida pelo próprio Blueprint.
    class BlueprintItem < Base
      describe key: "blueprint", label: "Blueprint"
      texts en: { label: "Blueprint" }, es: { label: "Blueprint" }

      def self.build(site, item, record = nil)
        record ||= site.blueprints.new
        record.assign_attributes(name: item["name"], description: item["description"], domain: item["domain"] || "automation",
                                 mode: item["mode"] || "single", inputs: item["inputs"] || [], definition: item["definition"] || {})
        record
      end

      def self.errors(site, item) = build(site, item).tap(&:valid?).errors.full_messages

      def self.install!(site, item, package, old_id)
        record = (old_id && site.blueprints.find_by(id: old_id)) || site.blueprints.new
        build(site, item, record).tap { |b| b.source = "package:#{package.key || item['key']}" }.save!
        record.id
      end

      def self.uninstall!(site, ref) = site.blueprints.find_by(id: ref["id"])&.destroy!
      def self.path(ref) = routes.blueprint_path(ref["id"])
    end

    # Modelo de painel: um dashboard novo do local (o formato da F5).
    class DashboardItem < Base
      describe key: "dashboard", label: "Modelo de painel"
      texts en: { label: "Dashboard template" }, es: { label: "Plantilla de panel" }

      def self.errors(_site, item)
        return [ I18n.t("packages.errors.name") ] if item["name"].blank?

        Dashboards::Schema.errors(item["definition"].to_h)
      end

      # Kits: as mesmas regras de poda do painel pronto (widget de papéis vazios sai, seção vazia sai).
      def self.fill(item, values)
        rest = Dashboards::Placeholders.fill(item.except("definition"), "fields") { |path| values[path.split(".").first] }
        rest.merge("definition" => Dashboards::Presets::DataPreset.fill(item["definition"].to_h, values))
      end

      # issues#150: widget que aponta para um item que ficou de fora sai (a
      # mesma poda do papel vazio; o id dele não existe, então não dá para
      # deixar o widget pela metade); seção sem widget sai.
      def self.cut(item, gone)
        pruned = ->(w) { Refs.targets(w.is_a?(Hash) ? w.except("widgets") : w).any? { |x| gone.key?(x) } }
        prune = lambda do |widgets|
          Array(widgets).filter_map do |w|
            next nil if pruned.(w)

            w.is_a?(Hash) && w.key?("widgets") ? w.merge("widgets" => prune.(w["widgets"])) : w
          end
        end
        views = Array(item.dig("definition", "views")).map do |v|
          next v unless v.is_a?(Hash)

          v = v.merge("badges" => prune.(v["badges"])) if v.key?("badges")
          v.merge("sections" => Array(v["sections"]).filter_map { |s| s.is_a?(Hash) && (w = prune.(s["widgets"])).any? ? s.merge("widgets" => w) : nil })
        end
        item = item.merge("definition" => item["definition"].merge("views" => views)) if item["definition"].is_a?(Hash)
        super
      end

      def self.install!(site, item, _package, old_id)
        record = (old_id && site.dashboards.find_by(id: old_id)) || site.dashboards.new(kind: "custom")
        record.update!(name: item["name"], icon: item["icon"].presence_in(HelperTypes::ICONS), definition: item["definition"])
        record.id
      end

      def self.uninstall!(site, ref) = site.dashboards.find_by(id: ref["id"])&.destroy!
      def self.path(ref) = routes.dashboard_path(ref["id"])
    end

    # Helper (qualquer tipo de HelperTypes): `helper` = tipo, `form` = os
    # campos do formulário dele. Validado pelo plugin do tipo.
    class HelperItem < Base
      describe key: "helper", label: "Helper"
      texts "pt-BR" => { unknown: "helper \"%{helper}\" não existe (%{list})." },
            en: { label: "Helper", unknown: "helper \"%{helper}\" doesn't exist (%{list})." },
            es: { label: "Helper", unknown: "el helper \"%{helper}\" no existe (%{list})." }

      def self.form(item) = item["form"].to_h.stringify_keys.merge("name" => item["name"])

      def self.errors(site, item)
        plugin = HelperTypes.plugin(item["helper"]) or return [ text(:unknown, helper: item["helper"], list: HelperTypes.keys.join(", ")) ]
        point = HelperTypes.build(site, plugin)
        point.assign_attributes(name: item["name"])
        plugin.assign(point, form(item))
        point.errors.full_messages + (point.name.blank? ? [ I18n.t("packages.errors.name") ] : [])
      end

      def self.install!(site, item, _package, old_id)
        point = (old_id && site.points.helpers.find_by(id: old_id)) || HelperTypes.build(site, HelperTypes.plugin(item["helper"]))
        raise Error, "Helper #{item['name']}: #{point.errors.full_messages.to_sentence}" unless HelperTypes.save(point, form(item))

        point.id
      end

      def self.uninstall!(site, ref) = site.points.helpers.find_by(id: ref["id"])&.destroy!
      def self.path(ref) = routes.edit_helper_path(ref["id"])
    end
  end
end

module Packages
  module Items
    # ondaA2 A20: card de painel de terceiros (JS), conferido pelo SHA-256 e
    # isolado num iframe sandbox (Cards). O registro é o próprio hash.
    class CardItem < Base
      describe key: "card", label: "Card de painel"
      texts "pt-BR" => { url: "url precisa ser https e terminar em .js.", element: "element precisa ser o nome do elemento do card (ex.: meu-card)." },
            en: { label: "Dashboard card", url: "url must be https and end in .js.", element: "element must be the card element name (e.g. my-card)." },
            es: { label: "Tarjeta de panel", url: "url debe ser https y terminar en .js.", element: "element debe ser el nombre del elemento de la tarjeta (ej.: mi-tarjeta)." }

      def self.errors(_site, item)
        list = []
        list << text(:url) unless item["url"].to_s.match?(%r{\Ahttps://\S+\.js(\?\S*)?\z})
        list << I18n.t("cards.errors.sha") unless Cards.hex(item["sha256"])
        list << text(:element) unless item["element"].to_s.match?(Cards::ELEMENT)
        list
      end

      def self.install!(_site, item, _package, _old_id) = Cards.fetch!(item["url"], item["sha256"])
    end

    # resto (grupo 9, panel_custom do HA): painel lateral de terceiro. Mesmo
    # cuidado do card (JS pelo hash, iframe sandbox), ocupando a tela toda e
    # com um item no menu lateral de quem vê o local.
    class PanelItem < CardItem
      describe key: "panel", label: "Painel lateral"
      texts en: { label: "Sidebar panel", url: "url must be https and end in .js.", element: "element must be the panel element name (e.g. my-panel)." },
            es: { label: "Panel lateral", url: "url debe ser https y terminar en .js.", element: "element debe ser el nombre del elemento del panel (ej.: mi-panel)." },
            "pt-BR" => { url: "url precisa ser https e terminar em .js.", element: "element precisa ser o nome do elemento do painel (ex.: meu-painel)." }

      def self.path(ref) = ref["panel_path"]
    end
  end
end

module Packages
  module Items
    # P1.3: modelo de card declarativo (`Dashboards::CardTemplates`). A chave do
    # item é a chave do modelo no local; validado pelo próprio registro.
    class CardTemplateItem < Base
      describe key: "card_template", label: "Modelo de card"
      texts en: { label: "Card template", taken: "there is already a card template \"%{key}\" that is not from this package." },
            es: { label: "Plantilla de tarjeta", taken: "ya existe una plantilla de tarjeta \"%{key}\" que no es de este paquete." },
            "pt-BR" => { taken: "já existe um modelo de card \"%{key}\" que não é deste pacote." }

      def self.attrs(item)
        { key: item["key"], name: Dashboards::CardTemplates.loc(item["name"]).first(80), description: Dashboards::CardTemplates.loc(item["description"]).presence,
          layout: item["layout"], slots: item["slots"].is_a?(Hash) ? item["slots"] : {}, params: Array(item["params"]) }
      end

      def self.build(site, item, record = nil) = (record || site.card_templates.new).tap { |r| r.assign_attributes(attrs(item)) }

      def self.errors(site, item) = build(site, item, site.card_templates.find_by(key: item["key"])).tap(&:valid?).errors.full_messages

      def self.install!(site, item, package, old_id)
        record = (old_id && site.card_templates.find_by(id: old_id)) || site.card_templates.find_by(key: item["key"])
        raise Error, text(:taken, key: item["key"]) if record && record.id != old_id && record.source != "package:#{package.key}"

        template = build(site, item, record).tap { |t| t.source = "package:#{package.key}" }
        template.save!
        template.id
      end

      def self.uninstall!(site, ref) = site.card_templates.find_by(id: ref["id"])&.destroy!
      def self.path(ref) = routes.edit_card_template_path(ref["id"])
    end

    # P2.2: predefinição de painel como dado (`Dashboards::Presets::DataPreset`):
    # não cria registro; aparece em Painéis prontos, onde a pessoa escolhe os
    # pontos (as entradas) e cria o painel.
    class PresetItem < Base
      describe key: "preset", label: "Painel pronto"
      texts en: { label: "Ready-made dashboard" }, es: { label: "Panel listo" }

      def self.title(item) = Dashboards::CardTemplates.loc(item["name"]).presence || item["key"]
      def self.errors(_site, item) = Dashboards::Presets::DataPreset.errors(item)
    end
  end
end

module Packages
  module Items
    # Kits (issues#129): automação pronta, por um blueprint (`blueprint` = key
    # de um item blueprint do mesmo manifesto ou `builtin:<chave>` de
    # config/blueprints; `inputs` = os valores) ou pela DSL (`definition`).
    # **Instalar não aciona nada:** nasce desligada (como o
    # Blueprint#create_automation!); com ponto crítico fica só no rascunho
    # (como o "Usar" do blueprint). O ref guarda o digest do que o kit gravou:
    # se a pessoa mudou a publicada ou o rascunho, a atualização põe a versão
    # nova só no rascunho, com aviso.
    class AutomationItem < Base
      describe key: "automation", label: "Automação"
      texts "pt-BR" => { one: "use blueprint ou definition (um dos dois).", blueprint: "blueprint \"%{key}\" não existe no manifesto nem em config/blueprints.",
                         domain: "o blueprint \"%{key}\" é de script; aqui só automação.", edited: "Você mudou esta automação: a versão nova vai para o rascunho dela.",
                         warn: "%{name}: você tinha mudado esta automação, então a versão nova ficou no rascunho." },
            en: { label: "Automation", one: "use blueprint or definition (one of them).", blueprint: "blueprint \"%{key}\" is not in the manifest nor in config/blueprints.",
                  domain: "blueprint \"%{key}\" is a script one; only automations here.", edited: "You changed this automation: the new version goes to its draft.",
                  warn: "%{name}: you had changed this automation, so the new version is in its draft." },
            es: { label: "Automatización", one: "usa blueprint o definition (uno de los dos).", blueprint: "el blueprint \"%{key}\" no está en el manifiesto ni en config/blueprints.",
                  domain: "el blueprint \"%{key}\" es de script; aquí solo automatización.", edited: "Cambiaste esta automatización: la versión nueva va a su borrador.",
                  warn: "%{name}: habías cambiado esta automatización, así que la versión nueva quedó en su borrador." }

      def self.sample? = false
      def self.position = 1
      # O que o item grava (o ScriptItem troca por script).
      def self.kind = "automation"
      def self.records(site) = site.automations
      def self.fields_of(_item) = nil

      # O blueprint vai junto no item (só dado): o do manifesto ou o embutido; na instalação, o id dele.
      def self.link(item, manifest, refs)
        ref = item["blueprint"].to_s
        return item if ref.empty?

        attrs = if ref.start_with?("builtin:") then Blueprints.builtin[ref]
        else Array(manifest["items"]).find { |i| i.is_a?(Hash) && i["type"] == "blueprint" && i["key"] == ref }
        end
        id = Array(refs).find { |r| r["type"] == "blueprint" && r["key"] == ref }&.dig("id")
        item.merge("_blueprint" => attrs, "_blueprint_id" => id).compact
      end

      # → [definição, blueprint (só na instalação), entradas limpas, erros]
      def self.definition(site, item, record: nil)
        return [ item["definition"], nil, nil, [] ] if item["blueprint"].blank?
        return [ nil, nil, nil, [ text(:blueprint, key: item["blueprint"]) ] ] unless item["_blueprint"].is_a?(Hash)
        return [ nil, nil, nil, [ text(:domain, key: item["blueprint"]) ] ] if (item["_blueprint"]["domain"].presence || "automation") != kind

        bp = record || BlueprintItem.build(site, item["_blueprint"])
        definition, clean, errs = bp.instantiate(item["inputs"].to_h)
        [ definition, bp, clean, errs ]
      end

      def self.errors(site, item)
        return [ I18n.t("packages.errors.name") ] if item["name"].to_s.strip.empty?
        return [ text(:one) ] unless item["blueprint"].present? ^ item.key?("definition")
        return [ I18n.t("automations.dsl.errors.not_object") ] if item.key?("definition") && !item["definition"].is_a?(Hash)

        definition, _bp, _clean, errs = definition(site, item)
        return errs if errs.any?

        mode = item["mode"] || item.dig("_blueprint", "mode") || "single"
        definition = with_fill(definition.deep_dup, item, FILL_SAMPLE)
        (Automation::MODES.key?(mode) ? [] : [ I18n.t("packages.kit.errors.mode", mode: mode) ]) + record_errors(site, item) +
          Automations::Dsl.errors(Automations::Dsl.normalize(definition, site), site, fields: fields_of(item))
      end

      # issues#162: `fill` = caminhos ("definition.actions.0.url") que a
      # exportação esvaziou (segredo, cabeçalho, URL da rede local) e quem
      # importa preenche. Validar usa um texto de exemplo; gravar deixa vazio e
      # só no rascunho (nunca publica com campo a preencher).
      FILL_SAMPLE = "preencher".freeze

      def self.pending(item) = Array(item["fill"]).grep(String).filter_map { |p| p.delete_prefix("definition.").split(".") if p.start_with?("definition.") }

      def self.with_fill(definition, item, value)
        pending(item).each do |path|
          *dirs, last = path
          node = dirs.reduce(definition) { |n, k| n.is_a?(Array) ? n[k.to_i] : (n.is_a?(Hash) ? n[k] : nil) }
          next unless node.is_a?(Hash) && Dashboards::Placeholders.empty?(node[last])

          node[last] = value
        end
        definition
      end

      def self.record_errors(_site, _item) = []
      # Atributos próprios do tipo na gravação (o script tem campos e ícone).
      def self.extra(_item) = {}

      def self.install!(site, item, package, old_id)
        bp_record = (site.blueprints.find_by(id: item["_blueprint_id"]) if item["_blueprint_id"])
        if item["blueprint"].to_s.start_with?("builtin:") && !bp_record
          Blueprints.sync_builtin!(site)
          bp_record = site.blueprints.find_by(source: item["blueprint"])
        end
        definition, bp, clean, errs = definition(site, item, record: bp_record)
        raise Error, "#{title(item)}: #{errs.to_sentence}" if errs.any?

        definition = with_fill(definition, item, "")
        publish = pending(item).empty? && Automations::Dsl.max_risk(Automations::Dsl.normalize(definition.deep_dup, site), site) != "critical"
        attrs = { name: item["name"].to_s.squish.first(120), description: item["description"].presence || bp&.description, mode: item["mode"] || bp&.mode || "single",
                  blueprint: bp, blueprint_inputs: clean }.compact.merge(extra(item))
        record = (old_id && records(site).find_by(id: old_id))
        if record.nil?
          record = if bp
            bp.create_automation!(name: attrs[:name], values: item["inputs"].to_h, publish: false).tap { |r| r.update!(attrs.except(:name, :blueprint, :blueprint_inputs)) }
          else records(site).create!(attrs.merge(draft: definition))
          end
          record.publish!(record.draft) if publish && record.errors_in(record.draft).empty?
        elsif package.edited?(key, item["key"])
          record.update!(draft: definition)
          package.warnings << text(:warn, name: record.name)
        else
          record.update!(attrs.merge(draft: definition))
          record.publish!(record.draft) if publish && record.errors_in(record.draft).empty?
        end
        record.reload
        ref(record).merge("digest" => digest(record.draft.presence || record.definition))
      end

      # O ponto liga/desliga da automação vai no ref, para o `{{ items.automation.<key>.point }}` (issues#162).
      def self.ref(record) = { "id" => record.id, "point_id" => AutomationPoints.point_for(record)&.id }.compact

      def self.digest(definition) = Digest::SHA256.hexdigest(JSON.generate(definition.to_h))

      # Publicada ou rascunho diferente do que o kit gravou.
      def self.edited?(site, ref)
        return false unless ref && ref["digest"]

        a = records(site).find_by(id: ref["id"]) or return false
        [ a.definition.presence, a.draft.presence ].compact.any? { |d| digest(d) != ref["digest"] }
      end

      def self.note(site, ref) = (text(:edited) if edited?(site, ref))
      def self.uninstall!(site, ref) = records(site).find_by(id: ref["id"])&.destroy!
      def self.path(ref) = routes.edit_automation_path(ref["id"])
    end

    # issues#150: script pronto (só ações; `fields` = os campos tipados dele),
    # pela DSL (`definition`) ou por um blueprint de domínio script. Mesmas
    # regras da automação: **instalar nunca executa** (nenhum run_script!,
    # nenhum Command), com ponto crítico fica só no rascunho, e o ref guarda o
    # digest para o aviso de "você mudou". O ponto de capacidade script nasce
    # pelo after_save (Scripts.sync!) e vai no ref (`point_id`), para o
    # `{{ items.script.<key>.point }}` do painel.
    class ScriptItem < AutomationItem
      describe key: "script", label: "Script"
      texts "pt-BR" => { domain: "o blueprint \"%{key}\" é de automação; aqui só script.", edited: "Você mudou este script: a versão nova vai para o rascunho dele.",
                         warn: "%{name}: você tinha mudado este script, então a versão nova ficou no rascunho." },
            en: { label: "Script", domain: "blueprint \"%{key}\" is an automation one; only scripts here.", edited: "You changed this script: the new version goes to its draft.",
                  warn: "%{name}: you had changed this script, so the new version is in its draft." },
            es: { label: "Script", domain: "el blueprint \"%{key}\" es de automatización; aquí solo script.", edited: "Cambiaste este script: la versión nueva va a su borrador.",
                  warn: "%{name}: habías cambiado este script, así que la versión nueva quedó en su borrador." }

      def self.kind = "script"
      def self.records(site) = site.scripts
      def self.fields_of(item) = item["fields"].is_a?(Array) ? item["fields"] : []
      def self.extra(item) = { fields: fields_of(item), icon: item["icon"].presence_in(HelperTypes::ICONS) }.compact

      # Campos tipados pelo próprio Automation#fields_valid.
      # Fora da associação do local (`site.scripts.new` ficava na coleção e o
      # autosave do Package gravava um script vazio a cada validação; issues#162).
      def self.record_errors(site, item)
        Automation.new(site: site, tenant_id: site.tenant_id, kind: "script", name: item["name"], fields: item.fetch("fields", []))
                  .tap(&:valid?).errors.full_messages_for(:fields)
      end

      def self.ref(record) = { "id" => record.id, "point_id" => Scripts.point_for(record)&.id }.compact
    end

    # Kits: cena só gravada (nunca acionada ao instalar). `items`: [{point,
    # value}] (ou `command`); passo de papel opcional vazio sai, e a cena some
    # se ficar sem passos. Validada pelo Scene.
    class SceneItem < Base
      describe key: "scene", label: "Cena"
      texts en: { label: "Scene" }, es: { label: "Escena" }

      def self.sample? = false
      def self.position = 1

      def self.fill(item, values)
        steps = Array(item["items"]).select { |s| Dashboards::Placeholders.names(s, "fields").none? { |k| Dashboards::Placeholders.empty?(values[k]) } }
        steps.empty? ? nil : super(item.merge("items" => steps), values)
      end

      # issues#150: passo que aponta para item que ficou de fora sai; sem passos, a cena sai.
      def self.cut(item, gone)
        steps = Array(item["items"]).reject { |s| Refs.targets(s).any? { |t| gone.key?(t) } }
        steps.empty? ? nil : super(item.merge("items" => steps), gone)
      end

      def self.steps(site, item)
        Array(item["items"]).filter_map do |s|
          next unless s.is_a?(Hash)

          ref = s["point"].to_s
          point_id = (Automation::UUID.match?(ref) ? site.points.find_by(id: ref) : site.points.find_by(key: ref))&.id || ref
          value = s["value"]
          command = s["command"].presence || (value == true ? "on" : (value == false ? "off" : "set"))
          { "point_id" => point_id, "command" => command, "value" => ([ true, false ].include?(value) ? nil : value) }
        end
      end

      def self.build(site, item, record = nil)
        (record || site.scenes.new).tap { |r| r.assign_attributes(name: item["name"], items: steps(site, item)) }
      end

      def self.errors(site, item) = build(site, item).tap(&:valid?).errors.full_messages

      def self.install!(site, item, _package, old_id)
        build(site, item, (old_id && site.scenes.find_by(id: old_id))).tap(&:save!).id
      end

      def self.uninstall!(site, ref) = site.scenes.find_by(id: ref["id"])&.destroy!
      def self.path(ref) = routes.edit_scene_path(ref["id"])
    end

    # Kits: regra de alerta (entra ligada: avisar não comanda aparelho).
    # `point`, `operator`, `value`, `for_s`, `severity`, `message`,
    # `auto_resolve`, `repeat_s` e `channels`, só entre os canais padrão da
    # instalação (Notifier.default_channels): Echo e mensageiro dependem de
    # registro do local e a pessoa põe depois.
    class AlertRuleItem < Base
      describe key: "alert_rule", label: "Regra de alerta"
      texts "pt-BR" => { channels: "channels só aceita %{list} e Echo/tocador de um ponto do local (mensageiro a pessoa acrescenta depois)." },
            en: { label: "Alert rule", channels: "channels only accepts %{list} and an Echo/player point of this site (messengers are added later by the person)." },
            es: { label: "Regla de alerta", channels: "channels solo acepta %{list} y Echo/reproductor de un punto del sitio (los mensajeros los agrega la persona después)." }

      def self.sample? = false
      def self.position = 1

      def self.build(site, item, record = nil)
        ref = item["point"].to_s
        point = Automation::UUID.match?(ref) ? site.points.find_by(id: ref) : site.points.find_by(key: ref)
        channels = item["channels"].presence
        (record || site.alert_rules.new).tap do |r|
          r.assign_attributes(name: item["name"], point: point, operator: item["operator"] || "eq", value: item["value"], for_s: item["for_s"] || 0,
                              severity: item["severity"] || "warning", message: item["message"].presence, auto_resolve: item["auto_resolve"] != false,
                              repeat_s: item["repeat_s"], escalation: channels ? [ { "wait_s" => 0, "channels" => Array(channels) } ] : [], enabled: true)
        end
      end

      # issues#162: Echo e tocador (`alexa:`/`player:` + ponto) entram quando o
      # ponto é do local (o papel do kit já trocado pelo aparelho escolhido).
      def self.channel_ok?(site, channel)
        return true if Notifier.default_channels.include?(channel)

        m = channel.to_s.match(/\A(alexa|player):(\h{8}-\h{4}-\h{4}-\h{4}-\h{12})\z/) or return false
        Notifier.channel_for(channel).present? && site.points.exists?(id: m[2])
      end

      def self.errors(site, item)
        allowed = Notifier.default_channels
        list = item.key?("channels") && !(item["channels"].is_a?(Array) && item["channels"].any? && item["channels"].all? { |c| channel_ok?(site, c) }) ? [ text(:channels, list: allowed.join(", ")) ] : []
        list + build(site, item).tap(&:valid?).errors.full_messages
      end

      def self.install!(site, item, _package, old_id)
        build(site, item, (old_id && site.alert_rules.find_by(id: old_id))).tap(&:save!).id
      end

      def self.uninstall!(site, ref) = site.alert_rules.find_by(id: ref["id"])&.destroy!
      def self.path(ref) = routes.edit_alert_rule_path(ref["id"])
    end
  end
end
