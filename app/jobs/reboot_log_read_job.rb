# Lê o log de reinícios de um aparelho pelo plugin da integração (RebootLogs, issues#149) e guarda no cache.
# Fila slow (chamada de rede com timeout); erro vira [] no cache, sem nova tentativa.
class RebootLogReadJob < ApplicationJob
  include SlowJob

  def perform(device_id, since)
    device = ActsAsTenant.without_tenant { Device.find_by(id: device_id) } or return

    ActsAsTenant.with_tenant(device.tenant) { RebootLogs.read!(device, since: Time.zone.parse(since.to_s) || 7.days.ago) }
  end
end
