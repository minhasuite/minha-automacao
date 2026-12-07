# Troca automática dos segredos do servidor (issues#160): a instalação reinicia no meio da troca, então o resultado
# (data, AuditEvent `secret.rotated`, revogar a chave velha ou a nova) é aplicado aqui, a cada minuto, depois que o
# web e o worker voltam. Cada operação é aplicada uma vez só (Secrets::ServerRotation.sync!).
class SecretRotationSyncJob < ApplicationJob
  queue_as :default
  queue_with_priority 10

  def perform = Secrets::ServerRotation.sync!
end
