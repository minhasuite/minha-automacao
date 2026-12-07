# Saúde do sistema (Configurações → Saúde, só administradores). Cada
# verificação é um plugin: classe `< Health::Check` com `describe key:,
# label:, icon:` [, `alerts: false`] e `items(tenant)` → lista de
# `Health::Item` + nome em `CHECKS`. A tela, o aviso (`HealthCheckJob`) e a
# checagem da troca (`rake cutover:check`) só perguntam ao registro.
#
# Reparos (ondaA2 A12, o "Reparos" do HA): o item pode trazer `fix:` com o
# caminho guiado (`{ label:, url: }`) e a verificação pode corrigir com um
# clique (`repair(tenant, item_key)` → mensagem). Problema ignorado fica em
# `tenants.settings["health_ignored"]`: não conta no status nem avisa.
module Health
  CHECKS = %w[Integrations Devices DeviceHealth Reliability Queues Backup Disk Server Services CameraLoad Runtime Performance Shadow Bridges SunLights Secrets Custom Cutover].freeze
  STATUSES = %w[ok warn error].freeze
  LABELS = { "ok" => "Ok", "warn" => "Atenção", "error" => "Com erro" }.freeze
  TONES = { "ok" => "success", "warn" => "warn", "error" => "danger" }.freeze
  BOOTED_AT = Time.current

  # `quiet`: aparece na tela com o status de sempre, mas não vira aviso (aparelho
  # sem sinal: o assunto é só do relatório das 08:00, SignalReport).
  Item = Data.define(:key, :status, :title, :detail, :at, :fix, :ignored, :quiet) do
    def initialize(key:, status:, title:, detail: nil, at: nil, fix: nil, ignored: false, quiet: false)
      raise ArgumentError, "status inválido: #{status}" unless STATUSES.include?(status.to_s)

      super(key: key.to_s, status: status.to_s, title: title, detail: detail, at: at, fix: fix, ignored: ignored, quiet: quiet)
    end

    def problem? = status != "ok"
  end

  Result = Data.define(:check, :items) do
    def status = Health.worst(items.reject(&:ignored).map(&:status))
    def problems = items.select { |i| i.problem? && !i.ignored }
  end

  # Interface comum de uma verificação.
  class Check
    extend PluginTexts
    translates :label
    texts "pt-BR" => { last_ok: "último ok %{at}", failed: "falhou: %{error}", not_run: "Ainda não rodou", none: "Nenhum" },
          en: { last_ok: "last ok %{at}", failed: "failed: %{error}", not_run: "Hasn't run yet", none: "None" },
          es: { last_ok: "último ok %{at}", failed: "falló: %{error}", not_run: "Todavía no se ejecutó", none: "Ninguno" }

    class << self
      attr_reader :key, :icon

      def describe(key:, label:, icon:, alerts: true)
        @key = key
        @label = label
        @icon = icon
        @alerts = alerts
      end

      # false = só informa na tela (ex.: o que falta para a troca), sem aviso.
      def alerts? = @alerts != false

      def items(_tenant) = raise(NotImplementedError)

      # Correção de um clique do item (→ mensagem) ou nil = não corrige sozinha.
      def repair(_tenant, _key) = nil
      def repairs? = method(:repair).owner != Check.singleton_class

      def item(**) = Item.new(**)
    end
  end

  module_function

  def checks = CHECKS.map { |name| Checks.const_get(name) }
  def check(key) = checks.find { |c| c.key == key.to_s }

  def label(status) = I18n.t("health.labels.#{status}", default: LABELS[status].to_s)
  def worst(statuses) = statuses.max_by { |s| STATUSES.index(s) } || "ok"

  # Uma verificação que quebra vira item de erro dela, sem derrubar as outras.
  def run(tenant, only: nil)
    skip = ignored(tenant)
    (only ? Array(only).map { |k| check(k) }.compact : checks).map do |c|
      items = ActsAsTenant.with_tenant(tenant) { c.items(tenant) }
      Result.new(check: c, items: items.map { |i| i.problem? && skip.include?("#{c.key}:#{i.key}") ? i.with(ignored: true) : i })
    rescue StandardError => e
      Result.new(check: c, items: [ Item.new(key: "falha", status: "error", title: I18n.t("health.check_failed"), detail: e.message.truncate(200)) ])
    end
  end

  # Aviso aos administradores (canal do app e push) para cada item com erro: um por problema por dia
  # (item `quiet`, como o de aparelho sem sinal, só na tela).
  # `only`: só essas verificações. `push_now`: entrega o push aqui mesmo, sem o
  # SendPushJob (Reliability::Watchdog: a fila pode estar parada).
  def alert!(tenant, now: Time.current, only: nil, push_now: false)
    # Só roda as verificações que avisam (as só informativas, como o diagnóstico dos aparelhos, ficam para a tela).
    # Ligada à central com os avisos técnicos para o integrador (Integrator.technical_to_integrator?, issues#141): só a
    # verificação "custom" (as da casa) continua avisando o dono; a tela Saúde mostra tudo do mesmo jeito.
    keys = Array(only || checks.select(&:alerts?).map(&:key)).map(&:to_s)
    keys &= [ Checks::Custom.key ] if Integrator.technical_to_integrator?(now)
    return [] if keys.empty?

    run(tenant, only: keys).select { |r| r.check.alerts? }.flat_map do |r|
      r.items.select { |i| i.status == "error" && !i.ignored && !i.quiet }.filter_map do |i|
        ActsAsTenant.with_tenant(tenant) do
          n = Notifier.notify!(kind: "sistema", title: "#{r.check.label}: #{i.title}", body: i.detail, push: !push_now,
                               data: { "url" => "/configuracoes/saude", "tag" => "saude:#{r.check.key}:#{i.key}" },
                               dedup_key: "saude:#{tenant.id}:#{r.check.key}:#{i.key}:#{now.to_date}")
          Push.deliver(n) if n && push_now && FeatureFlag.on?("push")
          n
        end
      end
    end
  end

  def ignored(tenant) = Array(tenant.settings["health_ignored"])

  def ignore!(tenant, ref, on: true)
    list = on ? (ignored(tenant) | [ ref.to_s ]) : ignored(tenant) - [ ref.to_s ]
    tenant.update!(settings: tenant.settings.merge("health_ignored" => list))
  end

  # Correção de um clique: a verificação diz o que fez (ou nil se não sabe corrigir).
  def repair!(tenant, check_key, item_key)
    c = check(check_key) or return nil
    ActsAsTenant.with_tenant(tenant) { c.repair(tenant, item_key.to_s) }
  end
end
