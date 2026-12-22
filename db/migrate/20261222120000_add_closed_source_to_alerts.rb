# Alerta fechado pelo Meu Gestor (minhasuite/issues#327): de onde veio o fechamento, o desfecho do chamado
# (done|cancelled) e quem concluiu lá. Só aditiva, sem default e sem mexer nos alertas que existem: roda na casa
# de cada um na atualização.
class AddClosedSourceToAlerts < ActiveRecord::Migration[8.1]
  def change
    add_column :alerts, :closed_source, :string
    add_column :alerts, :closed_outcome, :string
    add_column :alerts, :closed_by_name, :string
  end
end
