# Rotina diária de aparelhos sem sinal (issues#115, docs/confiabilidade.md):
# o que o reparo tentou em cada aparelho, por dia local da instalação
# (retenção curta: SignalReport::KEEP), e o IP que o próprio aparelho Tuya
# anunciou na rede (UDP 6666/6667/6699, bin/tuya-udp-watch), sem trocar o
# address.host: a troca é do reparo e do "Usar o IP novo".
class CreateDeviceRepairs < ActiveRecord::Migration[8.1]
  def change
    create_table :device_repairs, id: :uuid do |t|
      t.references :tenant, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.references :site, type: :uuid, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :device, type: :uuid, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.date :day, null: false
      t.jsonb :steps, null: false, default: []
      t.boolean :recovered, null: false, default: false
      t.timestamps
    end
    add_index :device_repairs, %i[device_id day], unique: true
    add_index :device_repairs, %i[tenant_id day]

    add_column :devices, :announced_host, :string
    add_column :devices, :announced_at, :datetime
  end
end
