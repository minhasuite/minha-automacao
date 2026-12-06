# Cofre de segredos (issues#146): quando o segredo do aparelho, da conta de integração e da conta de IA mudou pela
# última vez. Preenchida pelo `SecretRotation` (callback do model) sempre que o valor muda; nula = conta a criação.
# Só aditiva, sem backfill.
class AddSecretRotatedAt < ActiveRecord::Migration[8.1]
  def change
    add_column :devices, :secret_rotated_at, :datetime
    add_column :integrations, :secret_rotated_at, :datetime
    add_column :ai_accounts, :secret_rotated_at, :datetime
  end
end
