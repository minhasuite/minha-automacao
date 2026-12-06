# Registro da instalação na central por código (issues#142): o código curto (uso único, 7 dias) que o instalador
# digita no cliente em vez de copiar o token para o .env. Só o digest HMAC e a validade. Só aditiva.
class AddRegistrationCodeToInstallations < ActiveRecord::Migration[8.1]
  def change
    add_column :installations, :code_digest, :string
    add_column :installations, :code_expires_at, :datetime
    add_index :installations, :code_digest, unique: true, where: "code_digest IS NOT NULL"
  end
end
