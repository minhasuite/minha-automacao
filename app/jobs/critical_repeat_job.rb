# Repetição `step` do push de um aviso crítico (Notifications::Repeat). Job atrasado ou repetido não age.
class CriticalRepeatJob < ApplicationJob
  queue_as :default

  def perform(notification_id, step) = Notifications::Repeat.run(notification_id, step)
end
