# Diagnóstico com IA no resumo diário (issues#137): até 3 leituras de padrão por local e por dia, geradas pelo
# DigestDiagnosisJob de madrugada. O resumo, a tela e a API só leem a linha guardada. Só aditiva.
class CreateDigestDiagnoses < ActiveRecord::Migration[8.1]
  def change
    create_table :digest_diagnoses, id: :uuid do |t|
      t.references :tenant, type: :uuid, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :site, type: :uuid, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.date :date, null: false
      t.jsonb :readings, null: false, default: []
      t.string :locale, null: false, default: "pt-BR"
      t.timestamps
    end
    add_index :digest_diagnoses, %i[site_id date], unique: true
    add_index :digest_diagnoses, %i[tenant_id date]
  end
end
