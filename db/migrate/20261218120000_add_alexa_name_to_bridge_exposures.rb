# Renomear na Alexa o aparelho da ponte Matter (issues#306): situação da última
# renomeação por exposição ({status, sent, reason, at}). Só aditiva.
class AddAlexaNameToBridgeExposures < ActiveRecord::Migration[8.1]
  def change
    add_column :bridge_exposures, :alexa_name, :jsonb, default: {}, null: false
  end
end
