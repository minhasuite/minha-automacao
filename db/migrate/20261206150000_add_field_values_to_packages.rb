# Kits de instalação (issues#129): os valores do de-para (papel do kit → ponto,
# lista de pontos ou área) ficam no pacote e voltam na atualização. Tabela
# pequena (um registro por pacote instalado), coluna com default constante.
class AddFieldValuesToPackages < ActiveRecord::Migration[8.1]
  def change
    add_column :packages, :field_values, :jsonb, default: {}, null: false
  end
end
