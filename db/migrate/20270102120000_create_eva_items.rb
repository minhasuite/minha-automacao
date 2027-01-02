# Cartão de comando da Minha Eva (minhasuite/issues#330): o pedido que a Eva monta pelas ferramentas de escrita
# (comandar_ponto, acionar_cena) e que só comanda quando a pessoa confirma no cartão. Guarda os ids (pontos ou cena),
# o comando e o valor, a versão do cadastro, o estado e os ids dos comandos criados. Só aditiva.
class CreateEvaItems < ActiveRecord::Migration[8.1]
  def change
    create_table :eva_items, id: :uuid do |t|
      t.references :tenant, type: :uuid, null: false, foreign_key: true
      t.references :site, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.references :service_api_key, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.string :idempotency_key
      t.string :kind, null: false
      t.jsonb :payload, null: false, default: {}
      t.jsonb :cartao, null: false, default: {}
      t.string :versao, null: false
      t.string :estado, null: false, default: "pendente"
      t.datetime :expira_em, null: false
      t.datetime :resolvido_em
      t.jsonb :command_ids, null: false, default: []
      t.string :erro
      t.string :motivo
      t.timestamps
    end
    add_index :eva_items, %i[service_api_key_id idempotency_key], unique: true, where: "idempotency_key IS NOT NULL"
    add_index :eva_items, %i[site_id estado]
    add_index :eva_items, :resolvido_em
  end
end
