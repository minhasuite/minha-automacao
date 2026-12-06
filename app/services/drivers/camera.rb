module Drivers
  # Comandos das câmeras do go2rtc (ondaC2, C10): `ptz` pelo ONVIF da câmera
  # (anda ~1 s e para; ou posição salva "preset:<token>"), `record` (grava
  # N segundos na fila, Recordings) e `play_media` (o go2rtc toca o áudio no
  # alto-falante da câmera: fala, aviso, interfone pelo app). O ao vivo e o
  # quadro seguem pelo Drivers::Go2rtc. tapo: ponto que não é vídeo
  # (privacidade, LED, sirene) comanda e lê pelo plugin da integração
  # (`camera_command`/`camera_poll`); câmera sem integração não lê nada.
  class Camera
    class Error < StandardError; end

    # Cofre de segredos (issues#146): troca guiada da senha da câmera/DVR. Teste só de leitura com a senha nova, sem
    # gravar: um GET autenticado no `info` (ou no `snapshot`) do perfil do fabricante (config/device_maps/dvr.yml),
    # uma tentativa só (senha errada repetida bloqueia o usuário no DVR). Sem perfil com caminho, sem troca guiada.
    def self.secret_required?(device) = device.address["username"].present?
    def self.secret_hint = I18n.t("secrets.hints.go2rtc")
    def self.secret_testable?(device) = device.address["username"].present? && secret_probe(device).present?

    def self.secret_test(device, value)
      path, port = secret_probe(device) || raise(Error, I18n.t("secrets.errors.no_test"))
      Cameras::Http.new(host: device.address["host"], port: port, username: device.address["username"], password: value, read_timeout: 8).get(path)
    end

    # [caminho, porta] da leitura de teste: `info` do perfil, senão o `snapshot` do primeiro canal.
    def self.secret_probe(device)
      return if device.address["host"].blank?

      streams = if device.points.loaded? # inventário pré-carrega os pontos: sem consulta por aparelho
        device.points.select { |p| p.capability == "stream" }.sort_by(&:created_at)
      else
        device.points.where(capability: "stream").order(:created_at)
      end
      streams.each do |point|
        _, profile = Cameras::Playback.profile(point)
        next unless profile

        port = (device.address["http_port"].presence || profile["http_port"] || 80).to_i
        return [ profile["info"], port ] if profile["info"].present?

        ch = profile["snapshot"].present? && Cameras::Playback.channel(point)
        return [ profile["snapshot"].gsub("{channel}", ch.to_s), port ] if ch
      end
      nil
    end

    SPEED = 0.5
    MOVES = { "left" => [ -SPEED, 0, 0 ], "right" => [ SPEED, 0, 0 ], "up" => [ 0, SPEED, 0 ], "down" => [ 0, -SPEED, 0 ],
              "zoom_in" => [ 0, 0, SPEED ], "zoom_out" => [ 0, 0, -SPEED ] }.freeze

    def execute(point, command, value)
      return self.class.plugin(point.device).camera_command(point, command, value) unless point.capability == "stream"

      value = Points::Command.new(point, command, value).tap(&:new_value).value
      case command
      when "ptz" then self.class.ptz(point, value)
      when "record" then CameraRecordJob.perform_later(point.id, value, "manual")
      when "play_media" then Go2rtc.play_audio(point, value)
      end
    rescue Onvif::Error, Go2rtc::Error => e
      raise Error, e.message
    end

    class << self
      def plugin(device) = device.integration&.plugin || Integrations::Plugin

      def poll(device) = plugin(device).camera_poll(device)

      # Leitura falhou: só os pontos que vêm da leitura (o vídeo é do go2rtc, o movimento do ONVIF).
      def unavailable!(device)
        device.points.each do |p|
          next if p.capability == "stream" || p.address["onvif"].present? || p.quality == "unavailable"

          p.report!(p.value, quality: "unavailable")
        end
      end

      # [cliente ONVIF, URL do PTZ, perfil] da câmera do ponto.
      def onvif(point)
        d = point.device
        client = Onvif::Client.new(host: d.address["host"], port: d.address["onvif_port"], username: d.address["username"], password: d.credential).sync_clock!
        url = client.services["ptz"] or raise Error, "A câmera não tem PTZ (ONVIF)."
        profile = point.address["profile"].presence || first_profile(client)
        [ client, url, profile ]
      end

      def first_profile(client)
        media = client.services["media"] or raise Error, "A câmera não informou o serviço de vídeo."
        client.profiles(media).first&.dig("token") or raise Error, "A câmera não tem perfil de vídeo."
      end

      def ptz(point, move)
        client, url, profile = onvif(point)
        if move == "home" then client.ptz_home(url, profile)
        elsif move.start_with?("preset:") then client.ptz_preset(url, profile, move.delete_prefix("preset:"))
        else
          pan, tilt, zoom = MOVES.fetch(move)
          client.ptz_move(url, profile, pan: pan, tilt: tilt, zoom: zoom, seconds: 1)
        end
      end

      def presets(point)
        client, url, profile = onvif(point)
        client.ptz_presets(url, profile)
      rescue Onvif::Error, Error
        []
      end
    end
  end
end
