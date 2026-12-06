# Central do integrador como painel de frota (issues#141): a onda da instalação (Piloto ou Todos; a versão liberada
# por onda fica em `tenants.settings["integrator_waves"]`) e para quem vão os avisos técnicos dela (o cliente lê
# `technical_alerts` na resposta do resumo). Só aditiva.
class AddWaveToInstallations < ActiveRecord::Migration[8.1]
  def change
    add_column :installations, :wave, :string, null: false, default: "all"
    add_column :installations, :technical_alerts_to_integrator, :boolean, null: false, default: true
  end
end
