# Modo leve de câmeras por aparelho (minha-automacao-app#29): no aparelho fraco (TV box, Fire TV, tablet antigo) as
# câmeras ficam em foto atualizada e só abre o ao vivo da tocada, uma por vez. Só aditiva; tabela pequena.
class AddCameraLiteToPanelDevices < ActiveRecord::Migration[8.1]
  def change
    add_column :panel_devices, :camera_lite, :boolean, null: false, default: false
  end
end
