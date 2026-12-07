# Vigia de acesso incomum (issues#147, docs/seguranca.md "Avisos de acesso incomum"): as marcas conhecidas
# (só digests HMAC de rede + aparelho da pessoa e de rede da chave de integração), lista limitada. Só aditiva.
class AddSecurityMarks < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :security_marks, :jsonb, default: [], null: false
    add_column :service_api_keys, :security_networks, :jsonb, default: [], null: false
  end
end
