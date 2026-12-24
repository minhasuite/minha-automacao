# Entrar na TV sem digitar (minha-automacao-app#35): o pedido de entrada da TV, confirmado no celular ou na web.
# Sem tenant, como o api_tokens (a TV ainda não tem conta). Códigos só em digest SHA-256. Só aditiva.
class CreateTvLogins < ActiveRecord::Migration[8.1]
  def change
    create_table :tv_logins, id: :uuid do |t|
      t.string :device_code_digest, null: false
      t.string :user_code_digest, null: false
      t.string :device_name, null: false
      t.datetime :expires_at, null: false
      t.string :status, null: false, default: "pending"
      t.references :user, type: :uuid, foreign_key: { on_delete: :cascade }
      t.datetime :decided_at
      t.datetime :used_at
      t.timestamps
    end
    add_index :tv_logins, :device_code_digest, unique: true
    add_index :tv_logins, :user_code_digest, unique: true
    add_index :tv_logins, :expires_at
  end
end
