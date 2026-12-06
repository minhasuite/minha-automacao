module Cameras
  # Quadro para a IA ("Pedir à IA") e para o aviso com foto (issues#140): um ponto só, na ordem
  #   1. o plugin da integração (`Integrations.snapshot`, ex.: detecção com IA que já traz o quadro);
  #   2. o snapshot HTTP do DVR/NVR, quando o perfil do fabricante tem `snapshot` (config/device_maps/dvr.yml):
  #      um JPEG por pedido, sem abrir RTSP no DVR;
  #   3. o go2rtc (`Drivers::Go2rtc.snapshot`, que abre o RTSP do canal), como antes.
  # A tela (quadro e ao vivo) não passa por aqui: segue no `Drivers::Go2rtc.frame`.
  #
  # Senha errada (401) põe o aparelho em AUTH_HOLD no cache, sem novo pedido ao DVR até vencer (o DVR bloqueia o
  # usuário depois de algumas senhas erradas); qualquer falha cai no go2rtc. A senha só vai no Digest do
  # `Cameras::Http`: nunca no log, na mensagem de erro nem na URL.
  module Still
    AUTH_HOLD = 15.minutes
    TIMEOUT = 8 # s: DVR lento cai no go2rtc em vez de segurar a automação
    JPEG = "\xFF\xD8".b

    module_function

    def fetch(point)
      Integrations.snapshot(point) || dvr(point) || Drivers::Go2rtc.snapshot(point)
    end

    # JPEG pelo HTTP do DVR, ou nil (sem perfil, na espera do 401 ou falhou: quem chama vai ao go2rtc).
    def dvr(point)
      path, port = target(point)
      return if path.nil? || held?(point.device)

      file = Drivers::Go2rtc::SNAPSHOT_DIR.join("#{point.id}.jpg")
      return file.binread if file.exist? && file.mtime > Drivers::Go2rtc::SNAPSHOT_TTL.seconds.ago

      d = point.device
      jpeg = Http.new(host: d.address["host"], port: port, username: d.address["username"], password: d.credential,
                      read_timeout: TIMEOUT).get(path).b
      raise Error, I18n.t("cameras.playback.http", code: "não-JPEG") unless jpeg.start_with?(JPEG)

      FileUtils.mkdir_p(file.dirname)
      file.binwrite(jpeg)
      jpeg
    rescue AuthError => e
      Rails.cache.write(hold_key(point.device), true, expires_in: AUTH_HOLD)
      Rails.logger.warn("[câmeras] quadro do DVR #{point.id}: #{e.message} (espera de #{AUTH_HOLD.inspect})")
      nil
    rescue Error => e
      Rails.logger.info("[câmeras] quadro do DVR #{point.id}: #{e.message}")
      nil
    end

    # [caminho, porta] do snapshot do canal, ou nil (sem perfil com `snapshot`, sem canal, `address.snapshot: "off"`,
    # câmera MQTT ou usuário sem senha, que o DVR recusaria e contaria como tentativa errada).
    def target(point)
      d = point.device
      return if d.address["snapshot"] == "off" || point.address["image"] == "mqtt" || d.address["host"].blank?
      return if d.address["username"].present? && d.credential.blank?

      _, profile = Playback.profile(point)
      return if profile.nil? || profile["snapshot"].blank?

      ch = Playback.channel(point) or return
      [ profile["snapshot"].gsub("{channel}", ch.to_s), (d.address["http_port"].presence || profile["http_port"] || 80).to_i ]
    end

    def held?(device) = Rails.cache.read(hold_key(device)).present?
    def hold_key(device) = "cameras:quadro-dvr:401:#{device.id}"
  end
end
