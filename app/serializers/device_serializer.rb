class DeviceSerializer < ApplicationSerializer
  EDITABLE = [ :area_id, :driver, :name, :manufacturer, :model, :serial, :external_id, :firmware, :battery_point_id, :disabled, :listen, :poll_s, { address: {} } ].freeze

  attributes :id, :site_id, :area_id
  # issues#126: driver e id externo são nomes técnicos, só para técnico ou dono (`reveal`).
  attributes :driver, if: proc { params[:reveal] }
  attributes :name, :manufacturer, :model
  attributes :external_id, if: proc { params[:reveal] }
  # IP, usuário, MAC e afins só com `params: { reveal: true }` (técnico ou dono; Sensitive).
  attribute(:serial) { |d| params[:reveal] || d.serial.nil? ? d.serial : Sensitive::MASK }
  attribute(:address) { |d| params[:reveal] ? d.address : Sensitive.mask(d.address) }
  # Ar IR (issues#414): conjunto de códigos e transporte escolhidos (nil sem conjunto; o resto em GET /devices/:id/ir_climate).
  attribute(:ir_climate) { |d| IrClimate.summary(d) if IrClimate.local?(d) }
  attributes :firmware, :status, :last_seen_at, :cloud_seen_at, :battery_point_id, :disabled, :listen, :poll_s, :polled_at, :created_at, :updated_at
  # issues#416: selo "Rede local"/"Nuvem" para qualquer papel (texto comum, não o driver); nil fora do Tuya.
  attribute(:connection_mode) { |d| Tuya::GoLocal.connection_mode(d) }
  # Busca do "Usar a rede local" ({status: searching|ok|not_found, at, host}); o IP só com `reveal`.
  # Só no aparelho sozinho (`detail`): na lista seria uma leitura do cache por aparelho.
  attribute(:local_search, if: proc { params[:detail] }) do |d|
    s = Tuya::GoLocal.tuya?(d) ? Tuya::GoLocal.search(d) : nil
    s && (params[:reveal] ? s : s.except("host"))
  end
  # O botão "Usar a rede local": técnico+ no local (`manage`) e aparelho da nuvem com local_key, sem hub.
  attribute(:can_go_local) { |d| params[:manage] ? Tuya::GoLocal.eligible?(d) : false }
end
