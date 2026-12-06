# Sessão web revogável no servidor (docs/seguranca.md, parte 4): o cookie leva só um token aleatório e aqui
# fica o digest. Sair revoga a do navegador; desativar, reativar e trocar ou redefinir a senha revogam todas
# as da pessoa. Só aditiva: sessão antiga sem o token ganha um registro na primeira vez (ninguém é deslogado).
class CreateWebSessions < ActiveRecord::Migration[8.1]
  def change
    create_table :web_sessions, id: :uuid do |t|
      t.references :tenant, type: :uuid, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :user, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.string :token_digest, null: false
      t.datetime :last_seen_at, null: false
      t.datetime :revoked_at
      t.timestamps
    end
    add_index :web_sessions, :token_digest, unique: true
    add_index :web_sessions, %i[tenant_id created_at]
  end
end
