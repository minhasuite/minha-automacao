require "digest"

# Sessão web no servidor (docs/seguranca.md, parte 4: P1-01 e P1-02). A sessão em cookie e o `ma_remember`
# levam só o token aleatório (`session[:sid]`, `"s"` do lembrado); aqui fica o digest SHA-256. Sem registro
# ativo, o cookie não entra: Sair revoga a do navegador; desativar, reativar e trocar ou redefinir a senha
# revogam todas as da pessoa (callback do User). Tenant-scoped (entra no "Zerar dados"), mas a autenticação
# roda antes de existir empresa: a busca é sem tenant e sempre pelo digest + pessoa.
class WebSession < ApplicationRecord
  acts_as_tenant :tenant
  belongs_to :user

  # Atualiza `last_seen_at` no máximo a cada TOUCH_EVERY (não grava no banco a cada pedido).
  TOUCH_EVERY = 5.minutes
  # Sessão e `ma_remember` de antes desta tabela (sem o token) ainda entram por LEGACY_GRACE depois do
  # primeiro registro (ganham um registro novo). O `ma_remember` dura 30 dias: passado isso, já venceu.
  LEGACY_GRACE = 30.days

  scope :active, -> { where(revoked_at: nil) }

  def self.digest(token) = Digest::SHA256.hexdigest(token.to_s)

  # Nova sessão da pessoa → o token em claro (vai só no cookie cifrado).
  def self.start!(user)
    token = SecureRandom.urlsafe_base64(32)
    ActsAsTenant.without_tenant do
      create!(tenant_id: user.tenant_id, user: user, token_digest: digest(token), last_seen_at: Time.current)
    end
    token
  end

  # Registro ativo do token desta pessoa, ou nil (revogado, apagado ou de outra pessoa).
  def self.find_active(user, token)
    return if token.blank?

    session = ActsAsTenant.without_tenant { active.find_by(user_id: user.id, token_digest: digest(token)) }
    session&.touch_seen!
    session
  end

  def self.revoke!(token)
    return if token.blank?

    ActsAsTenant.without_tenant { active.where(token_digest: digest(token)).update_all(revoked_at: Time.current) } # rubocop:disable Rails/SkipsModelValidations
  end

  def self.revoke_all!(user)
    ActsAsTenant.without_tenant { active.where(user_id: user.id).update_all(revoked_at: Time.current) } # rubocop:disable Rails/SkipsModelValidations
  end

  # Cookie sem token (anterior à atualização) ainda vale? Só na janela depois do primeiro registro.
  def self.legacy_open?
    first = ActsAsTenant.without_tenant { unscoped.minimum(:created_at) }
    first.nil? || first > LEGACY_GRACE.ago
  end

  def touch_seen!
    return if last_seen_at > TOUCH_EVERY.ago

    update_column(:last_seen_at, Time.current) # rubocop:disable Rails/SkipsModelValidations
  end
end
