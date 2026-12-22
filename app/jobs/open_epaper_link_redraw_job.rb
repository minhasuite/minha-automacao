# Redesenho da etiqueta e-ink (issues#317): os comandos de Nome, Preço, Preço antigo e Promoção gravam o valor e
# agendam este job com espera curta (Drivers::OpenEpaperLink::DEBOUNCE), um por etiqueta na fila; ele desenha com os
# valores do momento e manda uma imagem só. AP sem resposta: etiqueta fora e nova tentativa (5 s, 30 s, 2 min).
class OpenEpaperLinkRedrawJob < ApplicationJob
  queue_as :commands

  retry_on Integrations::Error, wait: ->(executions) { Transient::WAITS[executions - 1] || Transient::WAITS.last }, attempts: Transient::WAITS.size + 1 do |job, error|
    Rails.logger.warn("[open_epaper_link] redesenho do aparelho #{job.arguments.first} desistiu: #{error.message}")
  end

  def perform(device_id)
    device = ActsAsTenant.without_tenant { Device.find_by(id: device_id) } or return
    return if device.removed_at || device.disabled

    ActsAsTenant.with_tenant(device.tenant) do
      Drivers::OpenEpaperLink.redraw!(device)
      Integrations::DebugLog.log(device.integration, "etiqueta #{device.name}: imagem enviada ao access point")
    end
  end
end
