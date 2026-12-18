# Ponto exposto numa ponte (integ): o mesmo "Expor para a Alexa", genérico
# para qualquer plugin de `Bridges::PLUGINS` (Matter…). Ponto de risco
# crítico (portão, fechadura, sirene) só entra com a confirmação explícita.
# O nome que a ponte publica (`label`) não se repete na mesma ponte e local, sem
# diferença de caixa e acento (o assistente de voz erraria o aparelho). Registro
# antigo que não mudou não passa pelo save (o controller pula), então nada é
# revalidado à força.
class BridgeExposure < ApplicationRecord
  acts_as_tenant :tenant

  belongs_to :site
  belongs_to :point

  attr_accessor :risk_confirmed

  normalizes :name, with: ->(v) { v.to_s.squish.presence }
  validates :name, length: { maximum: 60 }
  validates :bridge, inclusion: { in: ->(_) { Bridges.keys } }
  validates :point_id, uniqueness: { scope: :bridge }
  validate :critical_confirmed, on: :create
  validate :label_unique

  # Grupos da Alexa (issues#305): entrou ou saiu da ponte Matter.
  after_commit(on: %i[create destroy]) { Alexa::GroupsSync.touch(site_id) if bridge == Alexa::GroupsSync::BRIDGE }
  # Renomear na Alexa (issues#306): só quando o nome publicado muda (criar ou tirar não renomeia).
  after_update_commit(if: :label_changed?) { Alexa::BridgeRename.changed(self) }

  def self.name_key(name) = I18n.transliterate(name.to_s).downcase.squish

  def label = name.presence || point.name

  private

  def label_changed?
    saved_change_to_name? && (name_before_last_save.presence || point.name) != label
  end

  def critical_confirmed
    return unless point&.risk == "critical"
    return if ActiveModel::Type::Boolean.new.cast(risk_confirmed)

    errors.add(:base, :confirm_critical, name: point.name)
  end

  def label_unique
    return unless point && site_id && bridge

    key = self.class.name_key(label)
    others = BridgeExposure.where(site_id: site_id, bridge: bridge).where.not(id: id).includes(:point)
    errors.add(:base, :duplicate_name, name: label) if others.any? { |o| self.class.name_key(o.label) == key }
  end
end
