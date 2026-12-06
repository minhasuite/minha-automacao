# Leitura do log do DVR (issues#148): a senha da conta de administrador só para ler o log (cifrada, separada da
# `credential` do vídeo e dos eventos) e o que a leitura guardou (últimos reinícios e o estado da última leitura).
# Só aditiva.
class AddLogReaderToDevices < ActiveRecord::Migration[8.1]
  def change
    add_column :devices, :log_credential, :text
    add_column :devices, :log_state, :jsonb
  end
end
