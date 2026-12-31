# Drivers que executam comando (ESQUEMA-V1 §4.2). Interface mínima:
# `execute(point, command, value)` aplica no aparelho e reporta o valor novo
# com `point.report!`; erro levanta exceção (o comando vira `failed`).
module Drivers
  REGISTRY = { "virtual" => "Drivers::Virtual", "tuya_local" => "Drivers::TuyaLocal", "tuya_cloud" => "Drivers::TuyaCloud", "mqtt" => "Drivers::Mqtt",
               "xiaomi_miot" => "Drivers::XiaomiMiot", "alexa" => "Drivers::Alexa",
               # Pacote 1: aparelhos da rede, mídia, Matter, IR/RF e Spotify.
               "esphome" => "Drivers::Esphome", "shelly" => "Drivers::Shelly", "matter" => "Drivers::Matter", "broadlink" => "Drivers::Broadlink",
               "cast" => "Drivers::Cast", "webos" => "Drivers::Webos", "tizen" => "Drivers::Tizen", "adb" => "Drivers::Adb", "spotify" => "Drivers::Spotify",
               # integ: luz e casa.
               "hue" => "Drivers::Hue", "wled" => "Drivers::Wled", "yeelight" => "Drivers::Yeelight", "switchbot" => "Drivers::Switchbot",
               # integ2: ar-condicionado, solar, casa, mídia, Z-Wave e Bluetooth.
               "daikin" => "Drivers::Daikin", "midea" => "Drivers::Midea", "lg_thinq" => "Drivers::LgThinq", "sunspec" => "Drivers::Sunspec",
               "growatt" => "Drivers::Growatt", "dirigera" => "Drivers::Dirigera", "sonos" => "Drivers::Sonos", "govee" => "Drivers::Govee",
               "zwave_js" => "Drivers::ZwaveJs", "ble_proxy" => "Drivers::BleProxy",
              # ondaC1: Bluetooth do próprio servidor.
              "bluetooth" => "Drivers::Bluetooth", "homekit" => "Drivers::Homekit",
              # ondaC2: reprodutor DLNA e câmeras do go2rtc (PTZ, gravar, falar).
              "dlna" => "Drivers::Dlna", "go2rtc" => "Drivers::Camera",
              # issues#317: etiqueta e-ink de gôndola (access point OpenEPaperLink).
              "open_epaper_link" => "Drivers::OpenEpaperLink" }.freeze

  # catalogo: driver de plugin de integração (`Integrations.device_driver`) vale sem linha aqui.
  def self.klass(driver) = REGISTRY[driver.to_s]&.constantize || Integrations.device_driver(driver)
  def self.supported?(device) = !klass(device.driver).nil?

  # Leitura falhou (Polling): aparelho fora e pontos indisponíveis (integ: comum aos drivers novos).
  def self.offline!(device)
    device.update_columns(status: "offline")
    device.points.each { |p| p.report!(p.value, quality: "unavailable") unless p.quality == "unavailable" }
  end
  # Estado logo depois da varredura e da adoção (integ2: `refresh` dos plugins novos).
  def self.refresh(integration)
    integration.devices.where(removed_at: nil, disabled: false).find_each do |d|
      klass(d.driver).poll(d)
    rescue StandardError => e
      Rails.logger.warn("[#{d.driver}] estado de #{d.name}: #{e.message}")
    end
  end

  # Ar IR com conjunto de códigos (issues#414): o comando sai pelo transporte local escolhido, não pelo driver do aparelho.
  def self.for(device)
    return IrClimate::Driver.new if IrClimate.local?(device)

    (klass(device.driver) or raise(KeyError, "driver #{device.driver}")).new
  end
end
