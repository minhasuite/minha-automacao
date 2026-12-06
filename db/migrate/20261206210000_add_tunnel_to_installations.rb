# Acesso remoto pela central do integrador (issues#143): o túnel Cloudflare de cada instalação, criado pela central
# na conta da MinhaSuite. Só aditiva (tabela pequena). O token vai cifrado (encrypts :tunnel_token) e só sai na
# resposta do resumo; o id do registro DNS é o único que a central apaga (nunca por nome).
class AddTunnelToInstallations < ActiveRecord::Migration[8.1]
  def change
    add_column :installations, :tunnel_id, :string
    add_column :installations, :tunnel_hostname, :string
    add_column :installations, :tunnel_dns_record_id, :string
    add_column :installations, :tunnel_token, :text
    add_column :installations, :tunnel_state, :string
    add_column :installations, :tunnel_error, :string
    add_column :installations, :tunnel_checked_at, :datetime
    add_index :installations, :tunnel_hostname, unique: true, where: "tunnel_hostname IS NOT NULL"
  end
end
