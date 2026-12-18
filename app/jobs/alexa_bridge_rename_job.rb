# Renomear na Alexa o aparelho da ponte Matter (issues#306; Alexa::BridgeRename).
# Enfileirado só pela mudança do nome publicado (BridgeExposure/Point). Lê o
# nome atual na hora de rodar: várias trocas seguidas mandam só o último, e
# o que já foi aceito não sai de novo. Ritmo por conta no Alexa::Throttle do
# cliente; recusa passageira (429/5xx, conexão que nem abriu) tenta de novo
# pelo Transient (5 s, 30 s, 2 min, ou o Retry-After); 400/404 é erro sem nova
# tentativa.
class AlexaBridgeRenameJob < ApplicationJob
  include SlowJob

  def perform(exposure_id, attempt = 1)
    exposure = ActsAsTenant.without_tenant { BridgeExposure.find_by(id: exposure_id) } or return
    ActsAsTenant.with_tenant(exposure.tenant) do
      Alexa::BridgeRename.new(exposure).call
    rescue StandardError => e
      raise unless Transient.retryable?(e)

      wait = Transient.wait(attempt, e)
      next Alexa::BridgeRename.mark(exposure, "error", reason: e.message) unless wait

      Alexa::BridgeRename.mark(exposure, "pending")
      self.class.set(wait: wait.seconds).perform_later(exposure_id, attempt + 1)
    end
  end
end
