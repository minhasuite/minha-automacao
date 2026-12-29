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
end
