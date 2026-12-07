class Current < ActiveSupport::CurrentAttributes
  attribute :user
  # ondaA1 (A4): sistema de unidades por local, lido uma vez por requisição.
  attribute :unit_systems
  # ondaB2 (B11): o tema da pessoa (aparelho ou perfil), por cima do tema do painel.
  attribute :theme_key
  # issues#147: a chave de integração (X-Api-Key) da requisição, para o vigia contar o comando por ela (SecurityWatch).
  attribute :service_api_key
end
