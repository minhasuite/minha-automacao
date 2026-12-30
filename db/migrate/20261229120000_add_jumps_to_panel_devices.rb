# Salto do aparelho para um painel (minhasuite/issues#411): linhas {point_id, dashboard_id, view, seconds} em que um ponto
# que acende (ou a campainha que toca) leva o quiosque para um painel por N segundos. Só aditiva; vazia = nada salta.
class AddJumpsToPanelDevices < ActiveRecord::Migration[8.1]
  def change
    add_column :panel_devices, :jumps, :jsonb, null: false, default: []
  end
end
