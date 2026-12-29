# Leva para a rede local os aparelhos Tuya da nuvem (issues#416, Tuya::GoLocal):
# anúncio UDP e, sem ele, a sonda da sub-rede (até ~2 min). Só leitura.
class GoLocalJob < ApplicationJob
  include SlowJob

  def perform(device_ids, mode = "auto", versions = {}, claimed = false, user_id = nil)
    ActsAsTenant.without_tenant do
      tenant = Device.find_by(id: device_ids)&.tenant
      next [] unless tenant

      ActsAsTenant.with_tenant(tenant) do
        Tuya::GoLocal.run(device_ids, mode: mode, versions: versions, claimed: claimed, user: (User.find_by(id: user_id) if user_id))
      end
    end
  end
end
