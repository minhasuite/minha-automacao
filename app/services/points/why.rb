module Points
  # "Por que isso aconteceu?" (issues#125): as últimas mudanças de valor do ponto
  # e a causa de cada uma. Única fonte da explicação (web, API e app leem daqui).
  #
  # Mudança = leitura (`readings`; cada uma é um valor novo pelo Point#report!).
  # Ponto sem histórico (`history: none`) ou com a última mudança cortada pela
  # banda morta/intervalo: sai só a última (`changed_at` + valor atual), sem o "de".
  #
  # Causa = o comando mais recente do mesmo ponto com status `sent`/`confirmed`
  # cujo carimbo (`sent_at`, ou `created_at`) fica até WINDOW antes da mudança
  # (e no máximo SLACK depois dela); o comando que pedia outro valor não conta e
  # cada comando explica uma mudança só. Sem comando que case: o próprio aparelho.
  # Execução em sombra não é causa. Tudo carregado em lote, nenhuma consulta por item.
  #
  # Causa nova = chave em CAUSES (+ texto em `point_why.causes` nos três idiomas)
  # e a regra em ORIGINS (origem interna) ou SOURCES (fonte do comando).
  class Why
    WINDOW = 30.seconds
    SLACK = 2.seconds
    STATUSES = %w[sent confirmed].freeze
    # O comando pode ter sido criado bem antes de sair (nova tentativa do Zigbee regrava o `sent_at`
    # dentro do Command::AUTOMATION_TTL): a busca por `created_at` alarga até aí e o filtro é pelo carimbo.
    LOOKBACK = WINDOW + ::Command::AUTOMATION_TTL
    # Evento de cena gravado logo antes dos comandos dela (liga a cena à agenda que a acionou).
    SCENE_EVENT_GAP = 10.seconds

    # Registro das causas: chave → rótulo no idioma da tela (com %{name}/%{scene}/%{by}).
    CAUSES = LocalizedLabel.for("point_why.causes", %w[person_web person_app api_key automation automation_removed automation_generic
                                                       scene scene_by scene_automation scene_schedule schedule auto_off helper mirror
                                                       alexa google voice push bridge guest eva device])
    # Origem interna gravada no comando (Command::ORIGIN_KINDS) → método que explica.
    ORIGINS = { "scene" => :scene_cause, "schedule" => :schedule_cause, "auto_off" => :auto_off_cause, "helper" => :helper_cause,
                "automation" => :automation_cause }.freeze
    # Fonte do comando → [causa com pessoa, causa sem pessoa].
    SOURCES = { "web" => %w[person_web api_key], "api" => %w[person_app api_key], "automation" => %w[automation_generic automation_generic],
                "alexa" => %w[alexa alexa], "google" => %w[google google], "voice" => %w[voice voice], "push" => %w[push push],
                "bridge" => %w[bridge bridge], "guest" => %w[guest guest],
                # Minha Eva (minhasuite/issues#330): o dono da chave que a pessoa ligou à Eva confirmou o cartão.
                "eva" => %w[eva eva] }.freeze

    Item = Struct.new(:at, :from, :to, :cause, :label, :user, :automation, :scene, :schedule, :origin_point, :helper,
                      keyword_init: true) do
      # `zone:` = fuso do local, para o offset da hora ISO ser o dele (o app lê o fuso por ele).
      def as_json(options = nil)
        zone = options&.dig(:zone)
        iso = ->(t) { (zone ? t.in_time_zone(zone) : t).iso8601 }
        auto = automation && automation.merge(started_at: automation[:started_at] && iso.(automation[:started_at]))
        { at: iso.(at), from: from, to: to, cause: cause, label: label, user: user, automation: auto, scene: scene,
          schedule: schedule, helper: helper, origin_point: origin_point }
      end
    end
    Change = Struct.new(:at, :from, :to, :known_from, keyword_init: true)

    def self.call(point, limit: 5) = new(point, limit).call

    def initialize(point, limit)
      @point = point
      @limit = limit
    end

    def call
      changes = load_changes
      return [] if changes.empty?

      commands = load_commands(changes)
      used = {}
      # Da mais antiga para a mais nova: o comando fica com a primeira mudança depois dele.
      causes = changes.reverse.to_h do |ch|
        c = match(ch, commands, used)
        used[c.id] = true if c
        [ ch, c ]
      end
      @refs = load_refs(causes.values.compact)
      changes.map { |ch| build(ch, causes[ch]) }
    end

    private

    def load_changes
      rows = @point.history == "none" ? [] : Reading.where(point_id: @point.id).order(at: :desc).limit(@limit + 1).to_a
      changed = @point.changed_at
      return [ Change.new(at: changed, to: @point.value, known_from: false) ] if changed && (rows.empty? || rows.first.at < changed - 1.second)

      rows.first(@limit).each_with_index.map do |r, i|
        prev = rows[i + 1]
        Change.new(at: r.at, to: value_of(r), from: prev && value_of(prev), known_from: !prev.nil?)
      end
    end

    # Leitura → valor do ponto (booleano e número em `value`, texto e JSON em `value_text`).
    def value_of(r)
      return r.value.to_i == 1 if @point.bool?
      return (@point.data_type == "integer" ? r.value.to_i : r.value.to_f) if r.value
      return r.value_text unless r.value_text.to_s.start_with?("{", "[")

      JSON.parse(r.value_text)
    rescue JSON::ParserError
      r.value_text
    end

    # Uma consulta só para os comandos (índice point_id, created_at) e uma para as execuções deles.
    def load_commands(changes)
      scope = changes.map { |ch| ::Command.where(point_id: @point.id, created_at: (ch.at - LOOKBACK)..(ch.at + SLACK)) }.reduce(:or)
      list = scope.where(status: STATUSES).to_a
      @runs = AutomationRun.where(id: list.filter_map(&:automation_run_id).uniq).includes(:automation).index_by(&:id)
      list.reject { |c| @runs[c.automation_run_id]&.shadow }
    end

    def match(ch, commands, used)
      commands.select do |c|
        stamp = c.sent_at || c.created_at
        !used[c.id] && stamp <= ch.at + SLACK && stamp >= ch.at - WINDOW && wants?(c, ch.to)
      end.max_by { |c| c.sent_at || c.created_at }
    end

    # Comando que pedia outro valor não é causa (alternar, pulso e afins não dizem o valor).
    def wants?(c, to)
      return to == true if c.command == "on"
      return to == false if c.command == "off"
      return true unless %w[set select].include?(c.command)
      return true if c.value.nil? || c.value.is_a?(Hash) || to.is_a?(Hash)

      to.is_a?(Numeric) ? Float(c.value.to_s, exception: false) == to.to_f : c.value.to_s == to.to_s
    end

    def load_refs(cmds)
      ids = ->(kind) { cmds.select { |c| c.origin_kind == kind }.map(&:origin_id) }
      scene_schedules = scene_schedule_ids(cmds)
      { users: User.where(id: cmds.filter_map(&:user_id).uniq).index_by(&:id),
        scenes: Scene.where(id: ids.("scene").uniq).index_by(&:id),
        schedules: Schedule.where(id: (ids.("schedule") + scene_schedules.values).uniq).index_by(&:id),
        points: Point.where(id: (cmds.filter_map(&:origin_point_id) + ids.("helper")).uniq).index_by(&:id),
        scene_schedules: scene_schedules }
    end

    # Comando de cena sem execução: a agenda que acionou a cena, pelo evento "scene" gravado antes (Scene#activate!).
    def scene_schedule_ids(cmds)
      list = cmds.select { |c| c.origin_kind == "scene" && c.automation_run_id.nil? && c.source == "automation" }
      return {} if list.empty?

      events = list.map { |c| Event.where(site_id: @point.site_id, kind: "scene", at: (c.created_at - SCENE_EVENT_GAP)..(c.created_at + 1.second)) }
                   .reduce(:or).where("payload ? 'schedule_id'").to_a
      list.each_with_object({}) do |c, h|
        ev = events.select { |e| e.payload["scene_id"] == c.origin_id && e.at <= c.created_at + 1.second }.max_by(&:at)
        h[c.id] = ev.payload["schedule_id"] if ev
      end
    end

    def build(ch, cmd)
      item = Item.new(at: ch.at, to: text(ch.to), from: ch.known_from ? text(ch.from) : nil)
      return fill(item, "device") unless cmd

      user = @refs[:users][cmd.user_id]
      item.user = user && { id: user.id, name: user.name }
      run = cmd.automation_run_id && @runs[cmd.automation_run_id]
      item.automation = automation_json(run) if run&.automation
      return send(ORIGINS.fetch(cmd.origin_kind), item, cmd, run) if ORIGINS.key?(cmd.origin_kind)
      return automation_cause(item, cmd, run) if cmd.automation_run_id # comando de antes da origem gravada
      return mirror_cause(item, cmd) if cmd.origin_point_id

      with, without = SOURCES.fetch(cmd.source, %w[automation_generic automation_generic])
      fill(item, item.user ? with : without, name: item.user&.dig(:name))
    end

    # Execução apagada ou automação removida: "Automação removida", sem link.
    def automation_cause(item, _cmd, run)
      run&.automation ? fill(item, "automation", name: run.automation.name) : fill(item, "automation_removed")
    end

    def scene_cause(item, cmd, run)
      scene = @refs[:scenes][cmd.origin_id]
      item.scene = scene && { id: scene.id, name: scene.name }
      sname = scene&.name || I18n.t("point_why.removed_scene")
      return fill(item, "scene_automation", scene: sname, name: run&.automation&.name || I18n.t("point_why.removed_automation")) if cmd.automation_run_id

      if (sch = @refs[:schedules][@refs[:scene_schedules][cmd.id]])
        item.schedule = { id: sch.id, name: sch.name }
        return fill(item, "scene_schedule", scene: sname, name: sch.name)
      end
      item.user ? fill(item, "scene_by", scene: sname, name: item.user[:name]) : fill(item, "scene", scene: sname)
    end

    def schedule_cause(item, cmd, _run)
      sch = @refs[:schedules][cmd.origin_id]
      item.schedule = sch && { id: sch.id, name: sch.name }
      fill(item, "schedule", name: sch&.name || I18n.t("point_why.removed"))
    end

    def auto_off_cause(item, _cmd, _run) = fill(item, "auto_off")

    def helper_cause(item, cmd, _run)
      helper = @refs[:points][cmd.origin_id]
      item.helper = helper && { id: helper.id, name: helper.name }
      fill(item, "helper", name: helper&.name || I18n.t("point_why.removed"))
    end

    def mirror_cause(item, cmd)
      origin = @refs[:points][cmd.origin_point_id]
      item.origin_point = origin && { id: origin.id, name: origin.name }
      fill(item, "mirror", name: origin&.name || I18n.t("point_why.removed"))
    end

    # Rótulo pelo registro CAUSES; `by` = " (Fulano)" quando a causa tem pessoa.
    def fill(item, cause, name: nil, scene: nil)
      item.cause = cause
      vars = { name: name.to_s, scene: scene.to_s, by: name.present? ? I18n.t("point_why.by", name: name) : "" }
      item.label = format(CAUSES.fetch(cause).to_s, **vars).squish
      item
    end

    def automation_json(run)
      { id: run.automation.id, name: run.automation.name, run_id: run.id, status: run.status, status_label: run.status_label.to_s,
        started_at: run.started_at }
    end

    def text(value) = ApplicationController.helpers.point_value_label(@point, value)
  end
end
