# Entradas por hora de uma integração "Meu Gestor · Movimento da loja" (minhasuite/issues#325): `starts_at` é o começo
# da hora (UTC no banco; a hora cheia do fuso do local) e `entries` quantas pessoas entraram nela. Grava o FootTraffic
# (contagem) e lê o MeuGestorTrafficJob (envio). Sai com a integração (on_delete cascade).
class FootTrafficHour < ApplicationRecord
  acts_as_tenant :tenant

  belongs_to :integration

  validates :starts_at, presence: true
  validates :entries, numericality: { only_integer: true, greater_than_or_equal_to: 0 }

  # Soma `count` na hora, numa instrução só (dois eventos ao mesmo tempo não se perdem).
  def self.add!(integration, starts_at, count)
    upsert({ tenant_id: integration.tenant_id, integration_id: integration.id, starts_at: starts_at, entries: count },
           unique_by: %i[integration_id starts_at],
           on_duplicate: Arel.sql("entries = foot_traffic_hours.entries + EXCLUDED.entries, updated_at = EXCLUDED.updated_at"))
  end
end
