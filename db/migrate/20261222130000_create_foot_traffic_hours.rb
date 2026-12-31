# Contagem de entradas por hora da integração "Meu Gestor · Movimento da loja" (minhasuite/issues#325). Fica no banco
# até ir ao Gestor (reenvio de até 7 dias, sobrevive a reinício). Só número: nada de imagem nem pessoa. Só aditiva.
class CreateFootTrafficHours < ActiveRecord::Migration[8.1]
  def change
    create_table :foot_traffic_hours, id: :uuid do |t|
      t.references :tenant, type: :uuid, null: false, foreign_key: true, index: false
      t.references :integration, type: :uuid, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.datetime :starts_at, null: false
      t.integer :entries, null: false, default: 0
      t.timestamps
    end
    add_index :foot_traffic_hours, %i[integration_id starts_at], unique: true
    add_index :foot_traffic_hours, :tenant_id
  end
end
