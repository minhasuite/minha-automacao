# Leitura periódica (ESQUEMA-V1, supervisor de driver): só lê, nunca comanda.
# Dispositivo com `poll_s` > 0 (padrão 30 min; nulo ou 0 desliga) e
# integração idem. Uma leitura por vez, com `GAP` segundos entre uma e outra
# para não encher a rede. Roda numa thread do processo worker
# (on_worker_start; POLLING=off desliga); "Atualizar agora" passa pelo
# PollDeviceJob. Tuya com ouvinte ligado fica de fora (o ouvinte já lê).
module Polling
  TICK = 15
  GAP = 2
  DEVICES = { "tuya_local" => "Drivers::TuyaLocal", "xiaomi_miot" => "Drivers::XiaomiMiot",
              "esphome" => "Drivers::Esphome", "shelly" => "Drivers::Shelly", "matter" => "Drivers::Matter", "broadlink" => "Drivers::Broadlink",
              "cast" => "Drivers::Cast", "webos" => "Drivers::Webos", "tizen" => "Drivers::Tizen", "adb" => "Drivers::Adb", "spotify" => "Drivers::Spotify",
              # integ: câmeras com IA (só leitura) e luz e casa.
              "frigate" => "Frigate", "reolink" => "Reolink", "unifi_protect" => "UnifiProtect",
              "hue" => "Drivers::Hue", "wled" => "Drivers::Wled", "yeelight" => "Drivers::Yeelight", "switchbot" => "Drivers::Switchbot",
              # integ2: ar-condicionado, solar, casa, mídia, Z-Wave e Bluetooth.
              "daikin" => "Drivers::Daikin", "midea" => "Drivers::Midea", "lg_thinq" => "Drivers::LgThinq", "sunspec" => "Drivers::Sunspec",
              "growatt" => "Drivers::Growatt", "dirigera" => "Drivers::Dirigera", "sonos" => "Drivers::Sonos", "govee" => "Drivers::Govee",
              "zwave_js" => "Drivers::ZwaveJs", "ble_proxy" => "Drivers::BleProxy",
              # ondaC1: Bluetooth do próprio servidor.
              "bluetooth" => "Drivers::Bluetooth", "homekit" => "Drivers::Homekit",
              # ondaC2: reprodutor DLNA. tapo: câmera do go2rtc com controle (o plugin lê; sem controle, nada).
              "dlna" => "Drivers::Dlna", "go2rtc" => "Drivers::Camera",
              # issues#317: etiqueta e-ink de gôndola (access point OpenEPaperLink).
              "open_epaper_link" => "Drivers::OpenEpaperLink" }.freeze
  # Integração de conta: varredura (`Integrations.sync!`; Alexa = lista de Echo).
  DUE = "COALESCE(poll_s, 0) > 0 AND (polled_at IS NULL OR polled_at <= now() - make_interval(secs => poll_s))".freeze

  module_function

  # catalogo: aparelho de plugin de integração que é o próprio driver também é lido.
  def driver_for(name) = DEVICES[name]&.constantize || Integrations.device_driver(name)
  def supported?(device) = !driver_for(device.driver).nil?

  def start
    return if @thread&.alive?

    @thread = Thread.new do
      loop do
        run_due
        sleep TICK
      end
    end
  end

  def run_due(gap: GAP)
    ids = wrap { Device.where(driver: DEVICES.keys | Integrations.device_kinds, disabled: false).where.not(driver: "tuya_local", listen: true).where(DUE).order(:polled_at).pluck(:id) }
    ids.each_with_index do |id, i|
      sleep gap if i.positive?
      poll_device(id)
    end
    wrap { Integration.where(driver: Integrations.drivers).where(DUE).pluck(:id) }.each { |id| poll_integration(id) }
  rescue StandardError => e
    Rails.error.report(e, handled: true)
  end

  # true = leu. Falha marca o aparelho e os pontos como indisponíveis.
  # `reconnect`: Tuya tenta as outras versões do protocolo e grava a que respondeu.
  def poll_device(id, reconnect: false)
    wrap do
      device = Device.find_by(id: id) or next false
      next false unless supported?(device)

      ActsAsTenant.with_tenant(device.tenant) do
        device.update_columns(polled_at: Time.current)
        driver = driver_for(device.driver)
        reconnect && driver.respond_to?(:reconnect) ? driver.reconnect(device) : driver.poll(device)
        Integrations::DebugLog.log(device.integration, "leitura #{device.name}: #{device.points.reload.map { |p| "#{p.name}=#{p.value.inspect}" }.join(", ")}") if Integrations::DebugLog.on?(device.integration)
        device.update_columns(last_error: nil) if device.last_error
        true
      rescue StandardError => e
        Rails.logger.warn("[polling] #{device.name}: #{e.class}: #{e.message}")
        Integrations::DebugLog.log(device.integration, "leitura #{device.name} falhou: #{e.class}: #{e.message}")
        device.update_columns(last_error: "#{l_now} #{e.message}".truncate(255))
        driver.unavailable!(device)
        false
      end
    end
  end

  def poll_integration(id)
    wrap do
      integration = Integration.find_by(id: id) or next false
      ActsAsTenant.with_tenant(integration.tenant) do
        integration.update_columns(polled_at: Time.current)
        Integrations.sync!(integration)
        true
      rescue StandardError => e # o próprio sync! grava o erro na integração
        Rails.logger.warn("[polling] #{integration.name}: #{e.message}")
        false
      end
    end
  end

  def l_now = I18n.l(Time.current, format: :short)

  def wrap(&) = Rails.application.executor.wrap { ActsAsTenant.without_tenant(&) }
end
