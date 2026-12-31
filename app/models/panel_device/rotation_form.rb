# O formulário do rodízio na tela Aparelhos (minhasuite/issues#409): dá ao f.ss_* um objeto com um método por campo
# (effect, resume_s, step_<i>_target, step_<i>_seconds) e os erros do PanelDevice nesses nomes, para cada erro sair
# embaixo do campo dele.
class PanelDevice::RotationForm
  include ActiveModel::Model

  STEP_FIELD = /\Astep_(\d+)_(target|seconds)\z/

  attr_reader :device

  # [dashboards]: os painéis dos passos já lidos ({id => Dashboard}, a tela lê de todos os aparelhos numa consulta).
  def initialize(device, dashboards: nil)
    @device = device
    @dashboards = dashboards
    super()
    device.errors.each do |e|
      key = e.attribute.to_s.delete_prefix("rotation_").presence
      key = "base" if key == "rotation"
      key = key.sub(/_dashboard_id\z/, "_target").sub(/_view\z/, "_target") if key&.start_with?("step_")
      errors.add(key.to_sym, e.message) if key
    end
    stale_views
  end

  def steps = device.rotation_steps
  def effect = device.rotation.to_h["effect"].presence || PanelDevice::ROTATION_EFFECT_DEFAULT
  def resume_s = device.rotation.to_h["resume_s"].presence || PanelDevice::ROTATION_RESUME_DEFAULT

  # O valor do select do passo: "<painel>" ou "<painel>|<visão>".
  def target(index)
    st = steps[index] or return
    [ st["dashboard_id"], st["view"] ].compact.join("|")
  end

  # Visão do passo que sumiu do painel: o erro já aparece ao abrir a tela, embaixo do passo.
  def stale_views
    with_view = steps.select { |st| st["view"].present? }
    return if with_view.empty?

    dashboards = @dashboards || Dashboard.where(id: with_view.map { |st| st["dashboard_id"] }).index_by(&:id)
    steps.each_with_index do |st, i|
      next if st["view"].blank? || errors[:"step_#{i}_target"].any?

      d = dashboards[st["dashboard_id"]] or next
      next if Dashboards::Rotation.views_of(d).any? { |v| v["id"] == st["view"] || v["path"] == st["view"] }

      errors.add(:"step_#{i}_target", I18n.t("panel_devices.rotation.errors.view"))
    end
  end

  def method_missing(name, *args)
    m = STEP_FIELD.match(name.to_s) or return super
    m[2] == "target" ? target(m[1].to_i) : steps.dig(m[1].to_i, "seconds")
  end

  def respond_to_missing?(name, include_private = false) = STEP_FIELD.match?(name.to_s) || super
end
