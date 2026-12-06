# Acesso técnico (issues#133), a cada minuto pelo recurring.yml: aviso de 15 min, AuditEvent do vencimento, /cable
# derrubado e aviso do fim (SupportAccesses.sweep!). O corte do acesso não depende dela (Site#role_for).
class SupportAccessSweepJob < ApplicationJob
  queue_as :default

  def perform = SupportAccesses.sweep!
end
