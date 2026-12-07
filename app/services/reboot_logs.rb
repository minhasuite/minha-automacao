# Motivo do reinício lido do log de cada fabricante (issues#149): o `reboot_log` do plugin da integração
# do aparelho (FRITZ!Box, UniFi, Sistema...). A Saúde dos aparelhos e o HealthCheckJob nunca chamam a rede:
# leem só o cache (`Rails.cache`, uma chave por aparelho, TTL), e quem lê o aparelho é o RebootLogReadJob
# (fila slow), posto na fila sem repetir quando a regra "Reiniciou" acha reinício e o cache está vazio ou
# vencido. Erro de rede ou de login vira [] no cache (não insiste até vencer) e uma linha no log de
# depuração da integração. O log nunca vai para tabela: só para o cache (e o arquivo do servidor, no Sistema).
module RebootLogs
  TTL = 10.minutes
  QUEUED_FOR = 10.minutes

  module_function

  def key(device) = "reboot_log:v1:#{device.id}"

  def plugin(device)
    p = device.integration&.plugin
    p if p&.reboot_log?
  end

  def supported?(device) = plugin(device).present?

  # Entradas guardadas (do mais novo ao mais antigo), ou nil = sem leitura no cache.
  def cached(device)
    list = Rails.cache.read(key(device))
    list.is_a?(Array) ? list : nil
  end

  # Cache vazio ou vencido → leitura na fila (uma por aparelho enquanto a anterior não termina).
  def request!(device, since:)
    return false unless supported?(device)
    return false unless cached(device).nil?
    return false unless Rails.cache.write("#{key(device)}:queued", true, expires_in: QUEUED_FOR, unless_exist: true)

    RebootLogReadJob.perform_later(device.id, since.iso8601)
    true
  end

  # A leitura de verdade (no job): chama o plugin e guarda no cache, mesmo vazio.
  def read!(device, since:)
    p = plugin(device) or return []
    list = begin
      Array(p.reboot_log(device, since: since))
    rescue StandardError => e
      p.debug(device.integration, "reboot_log: #{e.class.name.demodulize}: #{e.message}")
      []
    end
    list = list.filter_map { |e| normalize(e) }.sort_by { |e| -e[:at].to_i }
    Rails.cache.write(key(device), list, expires_in: TTL)
    Rails.cache.delete("#{key(device)}:queued")
    list
  end

  def normalize(entry)
    e = entry.to_h.symbolize_keys
    at = e[:at].is_a?(String) ? Time.zone.parse(e[:at]) : e[:at]
    return nil unless at.respond_to?(:to_i)

    Integrations::Plugin.reboot_entry(at.in_time_zone, e[:cause], e[:text])
  rescue ArgumentError
    nil
  end
end
