# O que a rotina diária de aparelhos sem sinal (SignalReport) tentou num
# aparelho num dia local da instalação: `steps` = [{"step", "result", "detail", "at"}]
# na ordem (reconnect, apply_ip, scan e, no fim da rotina, probe: a sonda da
# sub-rede de todos os tuya_local daquela instalação numa varredura só, issues#416);
# `recovered` = voltou depois do reparo.
# Retenção curta (SignalReport::KEEP).
class DeviceRepair < ApplicationRecord
  acts_as_tenant :tenant

  belongs_to :site
  belongs_to :device

  def step!(step, result, detail = nil, at: Time.current)
    self.steps = steps + [ { "step" => step, "result" => result, "detail" => detail, "at" => at.iso8601 }.compact ]
    save!
  end

  def step(key) = steps.find { |s| s["step"] == key }
end
