# Acesso técnico temporário (issues#133): o Dono libera a pessoa como técnico em alguns locais por um prazo,
# num registro à parte do papel normal (site_memberships não muda). Só aditiva.
# `warned_at`: aviso de 15 min já saiu; `ended_at`: o fim (vencido ou encerrado) já foi tratado (AuditEvent,
# /cable e avisos), uma vez só.
class CreateSupportAccesses < ActiveRecord::Migration[8.1]
  def change
    create_table :support_accesses, id: :uuid do |t|
      t.references :tenant, type: :uuid, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :user, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.references :granted_by, type: :uuid, foreign_key: { to_table: :users, on_delete: :nullify }, index: false
      t.references :revoked_by, type: :uuid, foreign_key: { to_table: :users, on_delete: :nullify }, index: false
      t.uuid :site_ids, array: true, null: false, default: []
      t.datetime :expires_at, null: false
      t.datetime :revoked_at
      t.datetime :warned_at
      t.datetime :ended_at
      t.timestamps
    end
    add_index :support_accesses, %i[tenant_id expires_at]
  end
end
