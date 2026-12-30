# Aparelho que abre um painel (ideia 10): "neste aparelho abre o painel X"
# (o tablet da parede, o celular da cozinha). A web identifica o aparelho pelo
# cookie assinado `ma_device` ("web:<id>"); o app manda o cabeçalho
# `X-MA-Device` com o id da instalação ("app:<install_id>"), que também chega
# às telas do servidor (AppScreen). A regra do aparelho vale por cima do padrão
# da pessoa e do local, se a pessoa vê o painel; sem painel, o aparelho só
# fica nomeado na lista. `camera_lite` (minha-automacao-app#29) = modo leve de
# câmeras neste aparelho: foto atualizada em todos os cards e ao vivo só da
# tocada, um por vez (Dashboards::CameraMode, depois do cache do painel).
# `rotation` (minhasuite/issues#409) = rodízio no quiosque: passos {dashboard_id, view, seconds} em ordem, o efeito
# da troca (um nome do registro Ss::SwapComponent.effects, o mesmo do SsSwapEffects do app) e resume_s, os segundos
# parado depois de um toque até voltar a rodar. Sem passos = o painel/visão fixos de sempre. Quem filtra os passos
# pelo papel da pessoa é o Dashboards::Rotation.
class PanelDevice < ApplicationRecord
  include Auditable

  acts_as_tenant :tenant

  KINDS = %w[web app].freeze
  COOKIE = :ma_device
  HEADER = "X-MA-Device".freeze
  KEY = /\A(web|app):[A-Za-z0-9_-]{8,80}\z/
  ROTATION_MAX_STEPS = 20
  ROTATION_SECONDS = (5..3600)
  ROTATION_RESUME = (10..1800)
  ROTATION_RESUME_DEFAULT = 60
  ROTATION_EFFECT_DEFAULT = "fade"

  belongs_to :dashboard, optional: true
  belongs_to :user, optional: true

  validates :name, presence: true, length: { maximum: 60 }
  validates :kind, inclusion: { in: KINDS }
  validates :key, format: { with: KEY }, uniqueness: { scope: :tenant_id }
  validates :view, format: { with: /\A[\w-]{1,100}\z/ }, allow_blank: true

  normalizes :name, with: ->(v) { v.to_s.squish }
  normalizes :view, with: ->(v) { v.presence }
  normalizes :rotation, with: ->(v) { PanelDevice.clean_rotation(v) }
  validate :rotation_valid
  audited_attributes :name, :dashboard_id, :view, :camera_lite, :rotation

  # O rodízio como guardado: chaves em texto, passos com dashboard_id, view (nil = a visão que abre) e seconds inteiros.
  # Valor fora da faixa fica como veio, para a validação acusar.
  def self.clean_rotation(value)
    h = (value.respond_to?(:to_unsafe_h) ? value.to_unsafe_h : value.to_h).deep_stringify_keys
    steps = h["steps"].is_a?(Hash) ? h["steps"].values : h["steps"]
    out = {}
    if steps.present?
      out["steps"] = Array(steps).map do |st|
        st = st.respond_to?(:to_unsafe_h) ? st.to_unsafe_h.stringify_keys : st.to_h.stringify_keys
        { "dashboard_id" => st["dashboard_id"].to_s.presence, "view" => st["view"].to_s.strip.presence,
          "seconds" => Integer(st["seconds"].to_s, 10, exception: false) || st["seconds"] }
      end
    end
    out["effect"] = h["effect"].to_s.presence if h["effect"].to_s.present?
    out["resume_s"] = Integer(h["resume_s"].to_s, 10, exception: false) || h["resume_s"] if h["resume_s"].to_s.present?
    out
  end

  def rotation_steps = Array(rotation.to_h["steps"])
  def rotation? = rotation_steps.any?
  def rotation_effect = rotation.to_h["effect"].presence || ROTATION_EFFECT_DEFAULT
  def rotation_resume_s = (rotation.to_h["resume_s"].presence || ROTATION_RESUME_DEFAULT).to_i

  # A chave do aparelho deste pedido: o cabeçalho do app ou o cookie da web. nil = desconhecido.
  def self.key_for(request, cookies = nil)
    header = request.headers[HEADER].to_s.strip
    return "app:#{header}" if header.match?(/\A[A-Za-z0-9_-]{8,80}\z/)

    id = cookies && cookies.signed[COOKIE].to_s.presence
    "web:#{id}" if id&.match?(/\A[A-Za-z0-9_-]{8,80}\z/)
  end

  def self.current(request, cookies = nil)
    key = key_for(request, cookies) or return
    find_by(key: key)
  end

  # O painel do aparelho no local, se a pessoa (pelo papel) vê.
  def dashboard_for(site, role, user)
    dashboard if dashboard && dashboard.site_id == site.id && dashboard.visible_to?(role, user)
  end

  # Erro de um passo (o campo do formulário mostra embaixo dele).
  def self.step_error_key(index, field) = :"rotation_step_#{index}_#{field}"

  def seen!(user_agent)
    update_columns(last_seen_at: Time.current, user_agent: user_agent.to_s.first(200)) if last_seen_at.nil? || last_seen_at < 5.minutes.ago
  end

  private

  def rotation_valid
    return if rotation.blank?

    steps = rotation_steps
    errors.add(:rotation, I18n.t("panel_devices.rotation.errors.too_many", max: ROTATION_MAX_STEPS)) if steps.size > ROTATION_MAX_STEPS
    effect = rotation["effect"]
    errors.add(:rotation_effect, I18n.t("panel_devices.rotation.errors.effect")) if effect && !Ss::SwapComponent.effect?(effect)
    resume = rotation["resume_s"]
    unless resume.nil? || (resume.is_a?(Integer) && ROTATION_RESUME.cover?(resume))
      errors.add(:rotation_resume_s, I18n.t("panel_devices.rotation.errors.resume", min: ROTATION_RESUME.min, max: ROTATION_RESUME.max))
    end
    steps.each_with_index { |st, i| step_valid(st, i) }
  end

  def step_valid(step, index)
    sec = step["seconds"]
    unless sec.is_a?(Integer) && ROTATION_SECONDS.cover?(sec)
      errors.add(self.class.step_error_key(index, :seconds), I18n.t("panel_devices.rotation.errors.seconds", min: ROTATION_SECONDS.min, max: ROTATION_SECONDS.max))
    end
    # Painel e visão só são conferidos quando o rodízio muda: painel excluído ou editado depois não trava salvar o
    # nome do aparelho (o passo que sumiu é pulado no quiosque e na API).
    return unless will_save_change_to_rotation?

    dashboard = step["dashboard_id"] && Dashboard.find_by(id: step["dashboard_id"])
    return errors.add(self.class.step_error_key(index, :dashboard_id), I18n.t("panel_devices.rotation.errors.dashboard")) unless dashboard
    return unless step["view"]

    unless Dashboards::Rotation.views_of(dashboard).any? { |v| v["id"] == step["view"] || v["path"] == step["view"] }
      errors.add(self.class.step_error_key(index, :view), I18n.t("panel_devices.rotation.errors.view"))
    end
  end
end
