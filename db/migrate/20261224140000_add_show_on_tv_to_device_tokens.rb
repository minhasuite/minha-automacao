# Avisos na tela da TV (minha-automacao-app#30): "Mostrar na TV" por aparelho `tv` em Meus aparelhos. Só aditiva;
# ligado por padrão (a TV que se registrou quer receber).
class AddShowOnTvToDeviceTokens < ActiveRecord::Migration[8.1]
  def change
    add_column :device_tokens, :show_on_tv, :boolean, null: false, default: true
  end
end
