# Regra de alerta que abre chamado no Meu Gestor (minhasuite/issues#319): desligada por padrão. Só aditiva.
class AddMaintenanceCallToAlertRules < ActiveRecord::Migration[8.1]
  def change
    add_column :alert_rules, :maintenance_call, :boolean, default: false, null: false
  end
end
