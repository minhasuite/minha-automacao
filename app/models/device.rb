# Dispositivo do local. Executam comando os drivers de `Drivers::REGISTRY`
# (virtual, tuya_local, mqtt, xiaomi_miot e alexa); go2rtc é câmera (só
# visualização) e os outros entram só no cadastro por enquanto. Leitura
# periódica: `poll_s` (padrão 30 min; nulo ou 0 desliga), ver `Polling`.
# Xiaomi: `address` {host, model}, `external_id` = did, `credential` = token.
# Alexa: `integration` (conta), `external_id` = número de série da Echo.
# Tuya local: `address` {host, version, port}, `external_id` = device_id,
# `credential` = local_key (cifrada), `listen` liga o ouvinte persistente.
class Device < ApplicationRecord
  include Auditable
  include Labelable

  acts_as_tenant :tenant

  DRIVERS = LocalizedLabel.for("labels.drivers", %w[virtual tuya_local tuya_cloud xiaomi_miot alexa mqtt modbus_tcp onvif go2rtc])
  STATUSES = %w[online offline error].freeze

  belongs_to :site
  belongs_to :area, optional: true
  belongs_to :integration, optional: true
  has_many :points, dependent: nil # cascade no banco

  encrypts :credential
  include SecretRotation
  secret_attribute :credential
  # issues#148: senha da conta de administrador do DVR só para ler o log (DvrLogs); o usuário fica em
  # `address.log_username` (Sensitive). Nunca vai para serializer, export, HTML nem log.
  encrypts :log_credential

  validates :name, presence: true
  # Pacote 1: driver registrado (Drivers::REGISTRY) ou de plugin de integração também vale, sem mexer aqui.
  validates :driver, inclusion: { in: ->(_) { DRIVERS.keys | Drivers::REGISTRY.keys | Integrations.drivers } }
  validates :status, inclusion: { in: STATUSES }
  validate :area_in_same_site
  # O ponto de bateria precisa ser do mesmo local (senão o resumo e o diagnóstico leriam ponto de outro local).
  validate :battery_point_in_same_site, if: -> { battery_point_id.present? && will_save_change_to_battery_point_id? }

  normalizes :name, with: ->(v) { v.to_s.squish }

  validates :poll_s, numericality: { only_integer: true, greater_than_or_equal_to: 0 }, allow_nil: true

  # Formulário em minutos (vazio ou 0 = não lê).
  def poll_min = poll_s && (poll_s / 60.0).round(2).to_s.delete_suffix(".0")
  def poll_min=(value)
    self.poll_s = value.blank? ? nil : (value.to_s.tr(",", ".").to_f * 60).round
  end

  audited_attributes :name, :driver, :area_id

  # Nome de aparelho de ponte de pareamento (zigbee2mqtt): quem renomeia aqui
  # renomeia lá (`Pairing.renamed`); a descoberta marca `bridge_naming` para o
  # nome que veio da ponte não voltar para ela.
  attr_accessor :bridge_naming

  validate :bridge_name, if: -> { will_save_change_to_name? && !bridge_naming && persisted? }
  # Trocar a conta do log (usuário ou senha) tira a pausa de 1 h depois de uma senha recusada (DvrLogs).
  before_save -> { self.log_state = DvrLogs.unpause(log_state) }, if: :log_account_changed?

  after_update_commit :rename_on_bridge, if: -> { saved_change_to_name? && !bridge_naming }
  # Grupos da Alexa (issues#305): aparelho (ou Echo) trocou de área.
  after_update_commit(if: :saved_change_to_area_id?) { Alexa::GroupsSync.touch(site_id) }

  def virtual? = driver == "virtual"
  def tuya_local? = driver == "tuya_local"
  def driver_label = DRIVERS.fetch(driver) { Integrations.for_driver(driver)&.title || driver }

  # Situação da lista de dispositivos (filtro): removido da conta > com erro >
  # sem resposta > novo (7 dias) > respondendo.
  SITUATIONS = LocalizedLabel.for("labels.device_situations", %w[online offline error new removed])
  # "Novo" = adotado de uma varredura de conta (`discovered_at`) e ainda sem
  # nenhum contato, local ou pela nuvem; os demais seguem o último contato (status/erro).
  NEW_FOR = 7.days
  NEW_SQL = "COALESCE(devices.discovered_at > :since AND devices.last_seen_at IS NULL AND devices.cloud_seen_at IS NULL, false)".freeze

  # Aparelhos virtuais internos (Helpers, Scripts, Automações): têm aba própria e ficam fora das
  # listas, da busca (Search::DevicesSource) e da sugestão da ponte (Bridges::Suggest).
  INTERNAL_IDS = [ HelperTypes::DEVICE_ID, Scripts::DEVICE_ID, AutomationPoints::DEVICE_ID ].freeze
  def internal? = INTERNAL_IDS.include?(external_id)

  scope :listed, -> { where("devices.external_id IS NULL OR devices.external_id NOT IN (?)", INTERNAL_IDS) }

  scope :in_situation, lambda { |s|
    case s
    when "removed" then where.not(removed_at: nil)
    when "error" then where(removed_at: nil).where("devices.last_error IS NOT NULL OR devices.status = 'error'")
    when "offline" then where(removed_at: nil, status: "offline")
    when "new" then where(removed_at: nil, last_error: nil).where.not(status: %w[error offline]).where(NEW_SQL, since: NEW_FOR.ago)
    when "online" then where(removed_at: nil, status: "online", last_error: nil).where.not(NEW_SQL, since: NEW_FOR.ago)
    else all
    end
  }

  def situation
    return "removed" if removed_at
    return "error" if last_error.present? || status == "error"
    return "offline" if status == "offline"

    discovered_at && discovered_at > NEW_FOR.ago && last_seen_at.nil? && cloud_seen_at.nil? ? "new" : "online"
  end

  # Contato local × nuvem (docs/saude-aparelhos.md): no aparelho com IP, `status` e
  # `last_seen_at` são só da rede local; a nuvem grava `cloud_seen_at`. Sem IP, a
  # nuvem também renova `last_seen_at` e `status`.
  def local_address? = address.to_h["host"].present?

  # O contato mais recente, local ou pela nuvem (automação e selo "novo").
  def last_contact_at = [ last_seen_at, cloud_seen_at ].compact.max

  # Endereço na rede (formulário): IP e versão do protocolo Tuya.
  def host = address["host"]
  def protocol_version = address["version"]

  def log_username = address["log_username"]

  def log_account_changed?
    will_save_change_to_log_credential? || attribute_in_database(:address).to_h["log_username"] != log_username
  end

  def log_username=(value)
    self.address = address.merge("log_username" => value.to_s.strip.presence).compact
  end

  # Formulário: em branco mantém a senha guardada; só troca com um valor novo.
  def log_password = nil

  def log_password=(value)
    self.log_credential = value if value.present?
  end

  def host=(value)
    self.address = address.merge("host" => value.to_s.strip.presence).compact
  end

  def protocol_version=(value)
    self.address = address.merge("version" => value.to_s.strip.presence).compact
  end

  # Onde os pontos deste aparelho aparecem: [rótulo, registro], para a página do dispositivo.
  def usages = Point.usages(site, points)

  private

  def bridge_name
    (msg = Pairing.name_error(self, name)) && errors.add(:name, msg)
  end

  def rename_on_bridge = Pairing.renamed(self)

  def area_in_same_site
    errors.add(:area, :other_site) if area && area.site_id != site_id
  end

  def battery_point_in_same_site
    errors.add(:battery_point_id, :other_site) unless Point.exists?(id: battery_point_id, site_id: site_id)
  end
end
