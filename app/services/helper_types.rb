# Helpers (F8e), como os do HA, abertos para extensão: cada tipo é um plugin
# (`HelperTypes::Plugin`, um arquivo em app/services/helper_types/)
# registrado em `PLUGINS`, com a partial de formulário
# `web/site_helpers/forms/_<key>` (ou, com `form_spec`, a genérica). Nada de
# `case` por tipo fora do plugin.
#
# Um helper é um ponto (`points.helper` = chave do tipo, configuração em
# `points.address`) do dispositivo virtual "Helpers" do local. Por ser ponto,
# automações, painéis, histórico, espelhamento e API funcionam sem código
# novo. Comando: `Points::Command` pergunta ao plugin (`commands`,
# `new_value`) e o driver virtual entrega a ele (`execute`).
module HelperTypes
  # Ordem = ordem do catálogo. Tipo novo: classe + uma linha aqui + partial (ou `form_spec`).
  PLUGINS = %w[Toggle Number Select Text Datetime Button Counter Timer Group Template Statistics DatasetQuery
                UtilityMeter Integral Derivative Threshold Trend Zone Person PresenceSim AlarmPanel Tariff
                HistoryStats TimesOfDay RandomValue Filter SwitchAsX GenericThermostat GenericHygrostat MoldIndicator Bayesian Compensation
                TodoList LocalCalendar Proximity].freeze
  # `external_id` do dispositivo virtual que guarda os helpers do local.
  DEVICE_ID = "helpers".freeze
  # Ícones que o formulário oferece (arquivos de app/assets/images/icons).
  ICONS = Dir[Rails.root.join("app/assets/images/icons/*.svg")].map { |f| File.basename(f, ".svg") }.sort.freeze

  module_function

  def plugins = PLUGINS.map { |name| const_get(name) }
  def plugin(key) = plugins.find { |p| p.key == key.to_s }
  def keys = plugins.map(&:key)
  def for(point) = point&.helper && plugin(point.helper)

  def device(site) = site.devices.find_or_create_by!(driver: "virtual", external_id: DEVICE_ID) { |d| d.name = "Helpers" }

  # Ponto novo do tipo, ainda sem salvar.
  def build(site, plugin) = device(site).points.new(site: site, helper: plugin.key, capability: plugin.capability, history: "on_change", address: { "restore" => true })

  # Formulário → ponto (comum + o do tipo). → true se salvou.
  def save(point, form)
    plugin = self.for(point)
    form = form.to_h.stringify_keys
    point.assign_attributes(form.slice("name", "icon", "area_id", "category").transform_values(&:presence))
    point.label_list = form["label_list"] if form.key?("label_list") # ondaA1 (A2)
    point.icon = nil unless point.icon.nil? || ICONS.include?(point.icon)
    point.address = point.address.merge("restore" => form.key?("restore") ? ActiveModel::Type::Boolean.new.cast(form["restore"]) : point.address.fetch("restore", true))
    plugin.assign(point, form)
    point.key = Integrations.unique_key(point.site, point.device, point.name) if point.new_record? && point.key.blank? && point.name.present?
    fresh = point.new_record?
    return false if point.errors.any? || !point.save

    plugin.refresh!(point) if plugin.sourced?
    point.report!(plugin.initial_value(point)) if fresh && !plugin.sourced?
    plugin.saved(point, fresh) if plugin.respond_to?(:saved)
    true
  end

  # Valor de um ponto mudou: refaz os helpers que dependem dele (grupo, sensor
  # calculado, estatística). Os de origem "*" vão para a fila (`refresh_star_later`);
  # a mudança de um deles não chama a rodada de novo (sem cascata entre eles).
  def on_change(point)
    refresh_exact(point.site_id, [ point.id ])
    refresh_star_later(point.site_id) unless star?(point)
  end

  # Refaz os helpers cuja origem (`address.sources`) inclui um destes ids
  # (ponto ou, no helper Consulta, conjunto de dados), e os "*" pela fila.
  def refresh_dependents(site_id, ids)
    refresh_exact(site_id, ids)
    refresh_star_later(site_id)
  end

  def refresh_exact(site_id, ids)
    Point.where(site_id: site_id).where.not(helper: nil).where.not(id: ids)
         .where("jsonb_exists_any(points.address->'sources', ARRAY[?]::text[])", ids)
         .find_each { |h| self.for(h)&.refresh!(h) }
  end

  # Origem "*" com debounce: refazer os templates a cada leitura (14 importados do
  # HA × cada ponto da nuvem Tuya) travava um núcleo do worker e segurava o pedido
  # web do comando por segundos. Um job por local a cada STAR_DEBOUNCE (15 s), por
  # processo; o job lê o estado de quando roda, então nenhuma mudança se perde.
  # 18/11/2026: 5 → 15 s (132 recálculos por hora na casa, com 14 sensores do HA a cada um).
  STAR_DEBOUNCE = ENV.fetch("HELPER_STAR_DEBOUNCE_S", 15).to_f
  @star_at = Concurrent::Map.new

  def refresh_star_later(site_id)
    now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    last = @star_at[site_id]
    return if last && now - last < STAR_DEBOUNCE

    @star_at[site_id] = now
    HelperStarRefreshJob.set(wait: STAR_DEBOUNCE.seconds).perform_later(site_id)
  end

  def star_helpers(site_id) = Point.where(site_id: site_id).where.not(helper: nil).where("jsonb_exists(points.address->'sources', '*')")
  def star?(point) = point.helper.present? && Array(point.address["sources"]).include?("*")

  # Origem "*" (Lote 4, G8: sensor calculado com consulta ao conjunto de
  # pontos) = refaz em qualquer mudança do local, menos a dele mesmo.
  # ponytail: refaz a cada mudança; filtrar pela consulta se pesar em local grande.
  def dependents(site_id, ids)
    Point.where(site_id: site_id).where.not(helper: nil).where.not(id: ids)
         .where("jsonb_exists_any(points.address->'sources', ARRAY[?]::text[])", ids + [ "*" ])
  end

  # Relógio (Lote 5, G9): helper com "a cada" (`address.every`, segundos) se
  # refaz no minuto em que cai, em vez de quando a origem muda.
  def tick(now = Time.current)
    ActsAsTenant.without_tenant do
      Point.where.not(helper: nil).where("(points.address->>'every')::int > 0").includes(:site).find_each do |p|
        local = now.in_time_zone(ActiveSupport::TimeZone[p.site.timezone])
        next unless (((local.hour * 60) + local.min) % (p.address["every"].to_i / 60)).zero?

        ActsAsTenant.with_tenant(p.tenant) { self.for(p)&.refresh!(p) }
      rescue StandardError => e
        Rails.error.report(e, handled: true)
      end
      # Pacote 2: tipos que andam pelo relógio (`clocked?`) recebem o minuto.
      Point.where(helper: plugins.select(&:clocked?).map(&:key)).find_each do |p|
        ActsAsTenant.with_tenant(p.tenant) { self.for(p).tick(p, now) }
      rescue StandardError => e
        Rails.error.report(e, handled: true)
      end
    end
  end

  # No começo do worker: quem não restaura volta ao valor inicial.
  def boot!
    ActsAsTenant.without_tenant do
      Point.where.not(helper: nil).where("points.address->>'restore' = 'false'").find_each do |p|
        ActsAsTenant.with_tenant(p.tenant) { (plugin = self.for(p)) && !plugin.sourced? && plugin.reset!(p) }
      rescue StandardError => e
        Rails.error.report(e, handled: true)
      end
    end
  end
end
