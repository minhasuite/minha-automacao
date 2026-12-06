# "Por que isso aconteceu?" (issues#125): de onde veio o comando de origem
# interna (cena, agenda, desligar automático, helper). Colunas nulas, sem
# default, FK nem índice: no Postgres é só metadado, a tabela de 365 dias não é
# reescrita. A busca usa o índice (point_id, created_at) que já existe.
class AddOriginToCommands < ActiveRecord::Migration[8.1]
  def change
    add_column :commands, :origin_kind, :string
    add_column :commands, :origin_id, :uuid
  end
end
