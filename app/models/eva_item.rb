# Cartão de comando da Minha Eva (minhasuite/issues#330; contrato em minha-eva/docs/INTEGRACAO.md, seção 3.3). A
# ferramenta de escrita (`Eva::Comandos`) só cria o item e devolve o cartão; nada é comandado até a Eva chamar o
# /confirmar. Guarda os ids (pontos ou cena), o comando e o valor (`payload`), o cartão mostrado, a versão do cadastro
# (`versao`), o estado e os ids dos comandos criados. `erro` é só o código do motivo (nunca o nome do ponto nem o
# valor) e `motivo`, o que a Eva mandou no /recusar ("editado").
#
# Vale 10 min (`VALIDADE`); pendente vencido vira `vencido` na consulta e na poda. Resolvido ou vencido há mais de 30
# dias sai na poda diária (ReadingsMaintenanceJob).
class EvaItem < ApplicationRecord
  acts_as_tenant :tenant

  ESTADOS = %w[pendente confirmado cancelado vencido falhou].freeze
  KINDS = %w[ponto cena].freeze
  VALIDADE = 10.minutes
  TETO_PENDENTES = 10
  RETENCAO = 30.days

  belongs_to :site
  belongs_to :user
  belongs_to :service_api_key

  validates :estado, inclusion: { in: ESTADOS }
  validates :kind, inclusion: { in: KINDS }
  validates :versao, :expira_em, presence: true
  validates :idempotency_key, length: { maximum: 200 }, allow_nil: true
  validates :motivo, length: { maximum: 100 }, allow_nil: true

  scope :pendentes, -> { where(estado: "pendente") }
  scope :abertos, -> { pendentes.where("expira_em > ?", Time.current) }

  def pendente? = estado == "pendente"
  def expirado?(agora = Time.current) = pendente? && expira_em <= agora

  # Pendente que passou da validade: vencido (na consulta, no confirmar e na poda).
  def vencer!(erro: nil)
    update!(estado: "vencido", resolvido_em: Time.current, erro: erro)
  end

  def resolver!(estado, erro: nil, command_ids: nil)
    update!({ estado: estado, resolvido_em: Time.current, erro: erro, command_ids: command_ids }.compact)
  end

  # Poda (sem tenant): vence os pendentes vencidos e apaga o que terminou há mais de RETENCAO.
  def self.podar!(agora = Time.current)
    ActsAsTenant.without_tenant do
      pendentes.where(expira_em: ..agora).update_all(estado: "vencido", resolvido_em: agora, updated_at: agora) # rubocop:disable Rails/SkipsModelValidations
      where.not(estado: "pendente").where(resolvido_em: ...(agora - RETENCAO)).delete_all
    end
  end
end
