# Local: casa, loja ou fábrica (ESQUEMA-V1 §4.1). Dono e administradores da
# empresa são donos de todos os locais; os demais entram por SiteMembership.
class Site < ApplicationRecord
  include Auditable

  acts_as_tenant :tenant

  KINDS = LocalizedLabel.for("labels.site_kinds", %w[home store plant])

  has_many :areas, dependent: nil # cascade no banco
  has_many :devices, dependent: nil
  has_many :points, dependent: nil
  has_many :memberships, class_name: "SiteMembership", dependent: nil
  has_many :point_links, dependent: nil
  has_many :scenes, dependent: nil
  has_many :schedules, dependent: nil
  has_many :notify_rules, dependent: nil
  has_many :alert_rules, dependent: nil
  has_many :alerts, dependent: nil
  has_many :dashboards, dependent: nil
  has_many :automations, -> { where(kind: "automation") }, dependent: nil, inverse_of: :site
  has_many :scripts, -> { where(kind: "script") }, class_name: "Automation", dependent: nil, inverse_of: :site
  has_many :blueprints, dependent: nil
  has_many :integrations, dependent: nil
  has_many :datasets, dependent: nil
  has_many :packages, dependent: nil
  has_many :card_templates, dependent: nil # P1.3 (cascade no banco)
  has_many :eva_items, dependent: nil # cartões de comando da Minha Eva (issues#330; cascade no banco)

  # Ponte Matter ligada pela tela: o local novo entra na chave do serviço.
  after_create_commit -> { Bridges::MatterService.site_added(self) }

  validates :name, presence: true
  validates :kind, inclusion: { in: KINDS.keys }
  validates :timezone, inclusion: { in: ActiveSupport::TimeZone::MAPPING.values }
  validates :latitude, numericality: { in: -90..90 }, allow_nil: true
  validates :longitude, numericality: { in: -180..180 }, allow_nil: true
  # ondaA1 (A4): configuração geral como a do HA.
  validates :unit_system, inclusion: { in: ->(_) { Units::SYSTEMS.keys } }
  validates :currency, format: { with: /\A[A-Z]{3}\z/ }
  validates :elevation, numericality: { only_integer: true, in: -500..9000 }, allow_nil: true
  validates :country, format: { with: /\A[A-Z]{2}\z/ }, allow_blank: true
  validates :language, inclusion: { in: ->(_) { I18n.available_locales.map(&:to_s) } }, allow_blank: true
  normalizes :currency, :country, with: ->(v) { v.to_s.strip.upcase.presence }

  normalizes :name, with: ->(v) { v.to_s.squish }

  audited_attributes :name, :shadow

  # Locais que a pessoa vê (membro com acesso válido, acesso técnico ativo ou admin da empresa).
  def self.visible_to(user)
    return all if user.admin?

    where(id: SiteMembership.active.where(user_id: user.id).select(:site_id))
      .or(where(id: SupportAccess.active.where(user_id: user.id).select(Arel.sql("unnest(support_accesses.site_ids)"))))
  end

  # Papel da pessoa no local (nil = sem acesso). Com acesso técnico ativo (issues#133), o maior entre o papel
  # normal e o de técnico; o prazo é conferido aqui, a cada pedido (web, API e /cable).
  def role_for(user)
    return "owner" if user.admin?

    role = memberships.active.find_by(user_id: user.id)&.role
    SupportAccess.active_in?(user, id) ? SiteMembership.max_role(role, SupportAccess::ROLE) : role
  end

  def kind_label = KINDS.fetch(kind, kind)
end
