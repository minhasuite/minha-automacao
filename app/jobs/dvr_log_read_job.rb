# Leitura do log do DVR (issues#148): "Ler agora" na página do aparelho e a volta do DVR (DvrEvents.restore).
# Só leitura, com o limite do DvrLogs; erro vira o estado da leitura, sem nova tentativa automática.
class DvrLogReadJob < ApplicationJob
  queue_as :default

  def perform(device_id, since = nil)
    device = ActsAsTenant.without_tenant { Device.find_by(id: device_id) } or return

    ActsAsTenant.with_tenant(device.tenant) { DvrLogs.read!(device, since: DvrLogs.time(since)) }
  end
end
