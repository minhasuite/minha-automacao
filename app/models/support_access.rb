# Acesso técnico temporário (issues#133): o Dono libera uma pessoa como técnico (`ROLE`) nos locais escolhidos até
# `expires_at`. Fica à parte do papel normal (SiteMembership): o papel efetivo no local é o maior entre os dois
# enquanto a liberação vale (`active`: sem `revoked_at` e `expires_at` no futuro), conferido a cada pedido
# (Site#role_for, Site.visible_to). No fim, volta sozinho o que a pessoa tinha. A varredura
# (SupportAccessSweepJob) só cuida do AuditEvent do vencimento, dos avisos e de derrubar o /cable.
# Regras de quem libera e do prazo no serviço SupportAccesses.
class SupportAccess < ApplicationRecord
  acts_as_tenant :tenant

  ROLE = "technician".freeze
  HOURS = [ 1, 4, 24, 72 ].freeze
  MAX_AHEAD = 30.days
  WARN_BEFORE = 15.minutes

  belongs_to :user
  belongs_to :granted_by, class_name: "User", optional: true
  belongs_to :revoked_by, class_name: "User", optional: true

  validates :expires_at, presence: true
  validate :sites_present
  validate :within_limits, on: :create

  scope :active, ->(now = Time.current) { where(revoked_at: nil).where(arel_table[:expires_at].gt(now)) }
  scope :for_site, ->(site_id) { where("? = ANY(support_accesses.site_ids)", site_id) }
  scope :recent, -> { order(created_at: :desc) }

  # Locais em que a pessoa está com acesso técnico agora.
  def self.active_site_ids(user) = active.where(user_id: user.id).pluck(:site_ids).flatten.uniq
  def self.active_in?(user, site_id) = active.for_site(site_id).exists?(user_id: user.id)

  def active?(now = Time.current) = revoked_at.nil? && expires_at > now
  def revoked? = revoked_at.present?
  def status(now = Time.current) = active?(now) ? "active" : (revoked? ? "revoked" : "expired")
  def remaining_s(now = Time.current) = active?(now) ? (expires_at - now).to_i : 0
  def ended_on = revoked_at || expires_at

  # Memorizado por site_ids: o histórico e a listagem da API chamam sites/zone mais de uma vez por item.
  def sites
    return @sites if @sites_key == site_ids

    @sites_key = site_ids.dup
    @sites = Site.where(id: site_ids).order(:name).to_a
  end

  # Fuso do primeiro local (a hora do selo e dos avisos sai nele).
  def zone = sites.first&.timezone.presence || Time.zone.tzinfo.name

  # "14:00" hoje, "07/12 14:00" em outro dia (no fuso do local).
  def self.time_label(at, zone, now: Time.current)
    local = at.in_time_zone(zone)
    format = local.to_date == now.in_time_zone(zone).to_date ? :support_today : :support_other
    I18n.l(local, format: I18n.t("support_access.formats.#{format}"))
  end

  def until_label(now: Time.current) = self.class.time_label(expires_at, zone, now: now)

  private

  def sites_present
    errors.add(:base, I18n.t("support_access.errors.no_site")) if site_ids.blank?
  end

  def within_limits
    return if expires_at.blank?

    now = Time.current
    errors.add(:base, I18n.t("support_access.errors.past")) if expires_at <= now
    errors.add(:base, I18n.t("support_access.errors.too_far")) if expires_at > now + MAX_AHEAD
  end
end
