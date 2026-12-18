# Grupos da Alexa (issues#305; Alexa::GroupsSync). Duas entradas:
# - automática (Alexa::GroupsSync.touch, com debounce por local): só com a
#   chave ligada, a conta sem erro de credencial e a ponte Matter ligada;
# - "Sincronizar agora" da tela (`digest:` = a prévia que o dono viu): aplica
#   só se a conta e o MA ainda estão como na prévia.
# Fila lenta; uma conta por vez pelo Alexa::Throttle do cliente; recusa
# passageira (429/5xx) volta para a fila depois do Retry-After.
class AlexaGroupsSyncJob < ApplicationJob
  include SlowJob

  def perform(integration_id, digest = nil, user_id = nil)
    integration = ActsAsTenant.without_tenant { Integration.find_by(id: integration_id, driver: "alexa") } or return
    ActsAsTenant.with_tenant(integration.tenant) do
      next if digest.nil? && !Alexa::GroupsSync.auto_ready?(integration)

      user = User.find_by(id: user_id) if user_id
      Alexa::GroupsSync.new(integration).apply!(user: user, source: digest ? "manual" : "auto", expected: digest)
    rescue Alexa::Client::Busy => e
      return retry_job(wait: (e.retry_after || Alexa::GroupsSync::DEBOUNCE).to_f.seconds)
    rescue Alexa::GroupsSync::Stale, Shadow::Blocked, Integrations::Error, Drivers::Alexa::Error => e
      integration.merge_settings!("groups_sync" => { "at" => Time.current.iso8601, "ok" => false, "source" => digest ? "manual" : "auto",
                                                     "error" => e.message.truncate(200) })
    rescue Alexa::Client::Error => e # já ficou em groups_sync (e na integração, se não for passageiro)
      Rails.logger.warn("[alexa] grupos: #{e.message.truncate(160)}")
    ensure
      integration.merge_settings!("groups_running" => nil) unless e.is_a?(Alexa::Client::Busy)
    end
  end
end
