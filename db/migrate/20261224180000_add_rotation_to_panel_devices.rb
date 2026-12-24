# Rodízio de painéis no aparelho (minhasuite/issues#409): passos (painel, visão, tempo), efeito de troca e tempo de
# pausa depois de um toque. Só aditiva; vazio = o aparelho abre o painel/visão fixos de antes.
class AddRotationToPanelDevices < ActiveRecord::Migration[8.1]
  def change
    add_column :panel_devices, :rotation, :jsonb, null: false, default: {}
  end
end
