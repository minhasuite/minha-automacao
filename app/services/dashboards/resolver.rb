module Dashboards
  # Dashboard resolvido para quem está vendo (web e GET /api/v1/dashboards/:id):
  # a definição com os widgets que o papel não vê removidos, `visible` (estado,
  # qualidade e hora agora), `data` calculado por widget (contagens, listas,
  # alertas, cenas) e o dicionário `points` com o valor atual de cada ponto
  # usado. O app redesenha um widget trocando só a entrada de `points`.
  class Resolver
    POINT_FIELDS = %i[id key name icon capability unit risk confirm writable options quality changed_at device_class helper].freeze
    LIST_LIMIT = 24

    attr_reader :dashboard, :role

    # `only_view`: resolve só uma visão (abertura mais rápida, `docs/desempenho.md`): o id ou caminho
    # pedido, ou `:open` = a que abriria sem pedido (`open_if`, `start_view`, a primeira). As outras
    # vêm com `lazy: true` e sem widgets; a tela pede cada uma quando a pessoa troca de aba. nil = todas.
    def initialize(dashboard, role:, definition: nil, only_view: nil)
      @dashboard = dashboard
      @site = dashboard.site
      @role = role
      @definition = definition || dashboard.published
      @only_view = only_view
      @used = {}
    end

    # Painel resolvido com cache curto (Dashboards::Cache); a prévia do rascunho não usa.
    # `lazy: true` = só a visão `view` (ou a que abre); as outras sob demanda.
    def self.cached(dashboard, role:, view: nil, lazy: false) = Cache.resolved(dashboard, role: role, view: view, lazy: lazy)

    def call
      target = target_view_id
      views = role_views.map do |view|
        # mobile-ajustes: aba-link não resolve nada (só o atalho na faixa de abas).
        next view.merge("badges" => [], "sections" => []) if Dashboards.link?(view)
        next lazy_view(view) if target && view["id"] != target

        view.merge({ "theme_now" => theme_now(view) }.compact).merge("badges" => Array(view["badges"]).filter_map { |w| resolve(w) },
                   "sections" => Array(view["sections"]).map { |s| s.merge("widgets" => Array(s["widgets"]).filter_map { |w| resolve(w) }) })
      end
      views = views.map { |v| v["lazy"] ? v : Context.arrange(self, v) } # ideia 9: ordem das seções pelo contexto (`order_if`)
      { "id" => dashboard.id, "site_id" => @site.id, "name" => dashboard.name, "kind" => dashboard.kind, "auto" => dashboard.auto,
        "version" => dashboard.version, "schema_version" => @definition["schema_version"], "role" => role,
        "can_edit" => SiteMembership.allowed?(role, :manage), "views" => views, "points" => points_payload,
        "open_view" => Context.open_view(self, @definition, views) }.compact.merge(@definition.slice("theme", "favorites", "card_style"))
        .merge(views.any? { |v| v["id"] == @definition["start_view"] } ? @definition.slice("start_view") : {})
        .merge(CardStyles.now(@definition["card_style"]))
    end

    # Um widget só (o quadro que o tempo real recarrega). nil = não existe ou o papel não vê.
    def widget(id)
      role_views.each do |view|
        found = Resolver.flatten([ *Array(view["badges"]), *Array(view["sections"]).flat_map { |s| Array(s["widgets"]) } ]).find { |w| w["id"] == id }
        return resolve(found) if found
      end
      nil
    end

    # O que os plugins de widget (Dashboards::Widgets) usam para calcular o `data`.
    def point(ref) = ref.is_a?(String) ? (by_id[ref] || by_key[ref]) : nil
    def site = @site
    # Pontos do local: lidos na primeira vez que alguém pede, pelo cache curto do local.
    def points = @all ||= Cache.points(@site)
    # Os pontos de um aparelho (irmãos do tile: brilho, cor, recursos), sem varrer o local a cada widget.
    def device_points(device_id) = (@by_device ||= points.group_by(&:device_id)).fetch(device_id, [])
    # Áreas do local por id (cartão de área, planta), lidas uma vez por resolução.
    def area(id) = (@areas ||= @site.areas.index_by(&:id))[id]
    def definition = @definition
    # Limites do "dado velho" do local (ideia 22; Configurações → Painéis → Padrões), lidos uma vez.
    def stale_limits = @stale_limits ||= Staleness.limits(@site)
    # `pending`/`expect`/`failed`: comando a caminho do aparelho (Points::Inflight), para o
    # tile mostrar o estado pedido com "Enviando…" em vez de voltar ao antigo até o aviso.
    def points_payload
      flight = Points::Inflight.for(@used.values)
      @used.transform_values do |p|
        f = flight[p.id] or next point_json(p)
        f.key?("expect") ? Points::Inflight.as_expected(p, f) { point_json(p) }.merge(f) : point_json(p).merge(f)
      end
    end

    # Filtros do `Points::Query` (Lote 4, G8: também integração, há quanto
    # tempo mudou, faixa, exclusão, ordem e corte). Sem `state`, a lista dos
    # pontos que podem entrar (dependência do tempo real).
    def query(q, with_state: true)
      @queries ||= {}
      @queries[[ q, with_state ]] ||= (@point_query ||= Points::Query.new(@site, points: points)).call(q || {}, with_state: with_state)
    end

    def sort(list, key) = (@point_query ||= Points::Query.new(@site, points: points)).sort(list, key)
    def per_device(list) = (@point_query ||= Points::Query.new(@site, points: points)).per_device(list)

    # Ideia 9: condição do visible_if (sol, presença, hora…) avaliada fora de um widget
    # (`order_if` das visões, `open_if` do painel). Sem condição = vale.
    def condition?(cond) = cond.nil? || (cond.is_a?(Hash) && condition_ok?(cond, {}))

    # Valor calculado uma vez por resolução (ex.: a zona "casa" das condições de presença).
    def memo(key)
      @memo ||= {}
      @memo.key?(key) ? @memo[key] : (@memo[key] = yield)
    end
    def condition_refs(cond) = visibility_refs(cond) # P1.3 (modelos de card): os pontos que a condição cita

    # Põe o ponto no `points` do JSON (o que o widget desenha).
    def use(p)
      @used[p.id] = p if p
      p
    end

    private

    # A visão a resolver quando só uma vale (nil = todas): a mesma escolha do `Dashboards.pick_view`.
    def target_view_id
      return if @only_view.nil?

      views = role_views
      slug = @only_view == :open ? nil : @only_view.to_s
      Dashboards.pick_view({ "views" => views, "open_view" => Context.open_view(self, @definition, views), "start_view" => @definition["start_view"] }, slug)&.dig("id")
    end

    # visao-entrega: as visões que o papel vê (`visible_if.role` da visão; quem não está, ela some do
    # JSON como o widget). Se o papel não vê nenhuma, fica uma visão vazia com o nome do painel (a tela
    # mostra o "painel vazio" em vez de quebrar). Tela e aparelho são da web/app (`Dashboards.view_screens`).
    def role_views
      @role_views ||= begin
        all = Array(@definition["views"])
        mine = all.select { |v| Dashboards.role_ok?(v["visible_if"], role) }
        mine.empty? && all.any? ? [ { "id" => all.first["id"], "title" => dashboard.name, "badges" => [], "sections" => [] } ] : mine
      end
    end

    # Visão ainda não resolvida: o que a aba e o topo usam (título, ícone, caminho, tema), sem widgets.
    def lazy_view(view)
      view.merge({ "theme_now" => theme_now(view) }.compact).merge("lazy" => true, "badges" => [], "sections" => [])
    end

    def by_id = @by_id ||= points.index_by(&:id)
    def by_key = @by_key ||= points.index_by(&:key)

    # app3: o tema que vale agora na visão (painel + visão, noite no fuso do
    # local), já com as cores, para o app desenhar sem repetir a regra.
    def theme_now(view)
      t = Themes.resolve(@definition, view, @site) or return
      th = t["theme"]
      { "key" => th.key, "label" => th.label, "accent" => th.accent, "accent2" => th.accent2, "glass" => t["glass"],
        "night" => t["night"], "image" => t["image"], "blur" => t["blur"], "dark" => (true if t["dark"]),
        # beleza (ideia 15 e P2.4): noite pelo sol/janela, fundo da faixa do dia e o quanto escurece.
        "is_night" => t["is_night"], "wall" => t["wall"], "dim" => t["dim"] }.compact
    end

    def resolve(w)
      return unless Dashboards.role_ok?(w["visible_if"], role)

      return container(w) if w["widgets"].is_a?(Array)

      w = styled(w) # P1.2: as props da regra valem também para o `data` do plugin (rótulo do tile)
      data, deps = Perf.measure("widget", w["type"]) { data_for(w) }
      gestures = Actions.resolve(self, w, [ w["bind"] ].compact.filter_map { |ref| point(ref) })
      deps += gestures.values.filter_map { |g| point(g["point_id"]) }
      out = w.merge("visible" => visible?(w), "data" => data, "deps" => deps.map(&:id).uniq).merge(gestures.any? ? { "gestures" => gestures } : {})
      quick = Actions.resolve_quick(self, w, [ w["bind"] ].compact.filter_map { |ref| point(ref) }) # ideia 12
      decorate(w, quick.present? ? out.merge("quick" => quick) : out)
    end

    # Painel aberto por dado (P1.2 e ideia 22): o estilo que vale agora
    # (`style_if`, a primeira regra que bate) e o selo de "dado velho" dos pontos
    # do widget, já decididos aqui; a web e o app só aplicam. As regras de cor,
    # ícone e rótulo trocam as props do widget (app antigo já desenha); `tone` e
    # `badge` vão em `style`. Ponto citado no `when` vira dependência do tempo real.
    def styled(w)
      rules = Array(w["style_if"]).select { |s| s.is_a?(Hash) }
      rule = rules.find { |s| condition_ok?(s["when"], w) } or return w

      style = rule.slice(*Style::FLAGS).compact_blank
      w.merge(rule.slice(*Style::PROPS).compact_blank).merge(style.any? ? { "style" => style } : {})
    end

    def decorate(w, out)
      rules = Array(w["style_if"]).select { |s| s.is_a?(Hash) }
      out["deps"] = (out["deps"] + rules.flat_map { |s| visibility_refs(s["when"]) }.filter_map { |ref| use(point(ref))&.id }).uniq if rules.any?
      stale = Staleness.for(self, w, [ w["bind"], *Array(w["binds"]) ].compact.filter_map { |ref| point(ref) })
      stale ? out.merge("stale" => stale) : out
    end

    # [data, pontos de que o widget depende (para o tempo real)]: o plugin do
    # tipo (Dashboards::Widgets) calcula; os pontos extras viram dependência.
    def data_for(w)
      binds = [ w["bind"], *Array(w["binds"]) ].compact.filter_map { |ref| use(point(ref)) }
      deps = [ *binds, *visibility_refs(w["visible_if"]).filter_map { |ref| use(point(ref)) } ]
      plugin = Widgets[w["type"]] or return [ {}, deps ]
      data, extra = plugin.data(self, w, binds)
      [ data, deps + Array(extra) ]
    end

    # Pilha/grade (ondaB2 B8): resolve os de dentro; cada um tem o próprio quadro de tempo real.
    def container(w)
      w.merge("visible" => visible?(w), "data" => {}, "deps" => visibility_refs(w["visible_if"]).filter_map { |ref| use(point(ref))&.id },
              "widgets" => w["widgets"].filter_map { |c| resolve(c) })
    end

    # Widgets com os de dentro das pilhas.
    def self.flatten(list) = list.flat_map { |w| [ w, *flatten(Array(w["widgets"])) ] }

    def on?(p) = p.value == true || p.value == "open"

    # Regras do visible_if avaliadas aqui (todas valem: E); `any` = OU. Papel
    # sai em `resolve`; tela (`screen`) e aparelho (`device`) são da tela/app.
    VISIBILITY = { "state" => :state_ok?, "numeric" => :numeric_ok?, "quality" => :quality_ok?, "time" => :time_ok?, "any" => :any_ok?, "all" => :all_ok? }.freeze

    def visible?(w) = condition_ok?(w["visible_if"], w)

    def condition_ok?(cond, w)
      return true unless cond.is_a?(Hash)

      cond.all? { |k, v| (m = VISIBILITY[k]) ? send(m, v, w) : Context.ok?(self, k, v) } # ideia 9: sol e presença no registro
    end

    # `is` (valor ou lista) ou `not` (o "state_not" do HA): ponto que não existe não passa.
    def state_ok?(st, _w)
      p = point(st["point"]) or return false
      return !Array(st["not"]).map(&:to_s).include?(p.value.to_s) if st.key?("not") && !st.key?("is")

      Array(st["is"]).map(&:to_s).include?(p.value.to_s)
    end

    def numeric_ok?(n, _w)
      v = point(n["point"])&.value
      v.is_a?(Numeric) && (n["above"].nil? || v > n["above"]) && (n["below"].nil? || v < n["below"])
    end

    def quality_ok?(q, w) = (p = point(w["bind"] || Array(w["binds"]).first)) && Array(q).include?(p.quality) || false
    def any_ok?(list, w) = Array(list).any? { |c| condition_ok?(c, w) }
    def all_ok?(list, w) = Array(list).all? { |c| condition_ok?(c, w) }

    # Pontos citados no visible_if (dependências do tempo real), inclusive dentro do `any`.
    def visibility_refs(cond)
      return [] unless cond.is_a?(Hash)

      [ cond.dig("state", "point"), cond.dig("numeric", "point"), *Context.refs(self, cond),
        *(Array(cond["any"]) + Array(cond["all"])).flat_map { |c| visibility_refs(c) } ].compact
    end

    # Janela que pode passar da meia-noite ("18:00" a "06:00"), no fuso do local.
    def time_ok?(t, _w = nil)
      now = Time.current.in_time_zone(@site.timezone).strftime("%H:%M")
      after = t["after"] || "00:00"
      before = t["before"] || "24:00"
      after <= before ? now >= after && now < before : now >= after || now < before
    end

    def point_json(p) = self.class.point_json(p, role, runs: automation_runs)

    # Última execução das automações do local (o tile "rodar agora"), numa consulta só.
    def automation_runs = @automation_runs ||= Automation.where(site_id: @site.id).pluck(:id, :last_run_at).to_h

    # O ponto como o app desenha (valor, texto, comandos e se este papel comanda);
    # também é o `?view=app` de GET /devices/:id/points.
    # `runs`: {id da automação → last_run_at} já lido (o Resolver lê uma vez; sem ele, uma consulta por ponto).
    def self.point_json(p, role, runs: nil)
      helpers = ApplicationController.helpers
      on = p.value == true || p.value == "open"
      title, context = p.display_names
      fields = Sensitive.reveal?(role) ? POINT_FIELDS : POINT_FIELDS - %i[key] # issues#126: chave só para técnico ou dono
      json = p.slice(*fields).merge(
        "value" => p.value, "text" => helpers.point_value_text(p), "on" => on, "area_id" => p.effective_area_id,
        "device" => p.device.name, "min" => p.min&.to_f, "max" => p.max&.to_f, "step" => p.step&.to_f,
        "commands" => (cmds = Points::Command.commands_for(p)), "actions" => Points::Command.actions_for(p),
        "mode" => p.address["mode"], "input" => helpers.point_input_type(p),
        "can_command" => (usable = p.writable && !p.disabled && !p.device.disabled && Drivers.supported?(p.device) && cmds.any?) &&
                         (allowed = SiteMembership.allowed?(role, :command, risk: p.risk)),
        # Comandaria, mas o papel de quem vê não deixa (tile com cadeado).
        "locked" => usable && !allowed,
        "title" => title, "context" => context, "status_note" => helpers.point_status_note(p),
        # Automação como ponto: quando rodou pela última vez (o tile "rodar agora" mostra no lugar de ligado/desligado).
        "ran_at" => (ran_at(p, runs)&.iso8601 if AutomationPoints.automation?(p))
      ).compact.stringify_keys
      json.merge("display_icon" => helpers.dw_point_icon(json))
    end

    def self.ran_at(p, runs)
      id = p.address["automation_id"]
      runs ? runs[id] : Automation.where(id: id).pick(:last_run_at)
    end
  end
end
