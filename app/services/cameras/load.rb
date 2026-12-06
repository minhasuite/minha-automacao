require "net/http"

module Cameras
  # Carga que o MA põe nas câmeras e no DVR (issues#140): o que o go2rtc tem aberto agora, lido de
  # `GET /api/streams`. Usado na Saúde (`Health::Checks::CameraLoad`, por aparelho) e no Sistema (os totais do local,
  # `Integrations::SystemPlugin`), e daí no resumo do integrador.
  #
  # Formato do go2rtc 1.9.9 (a imagem do compose; conferido no JSON real em 06/12/2026): cada stream tem
  # `producers` e `consumers`. Produtor parado é só `{"url": ...}`; com a conexão aberta (RTSP com a câmera ou o
  # DVR) ele vira a conexão inteira (`id`, `format_name`, `protocol`, `remote_addr`, `medias`, `bytes_recv`…).
  # Consumidor é sempre conexão, com o `user_agent` de quem pediu: o MA manda o seu (KINDS) e o resto é pessoa
  # assistindo (WebRTC, MSE e HLS passam pelo Rails com "MA-Live").
  #
  # Só conta stream de ponto do tenant (nome = id do ponto) e reprodução `pb_` com dono dele. Nada de IP, URL ou
  # usuário sai daqui: só ids, contagens e o tipo do consumidor.
  module Load
    KINDS = { Warmer::AGENT => "preload", Recordings::AGENT => "recording", Drivers::Go2rtc::FRAME_AGENT => "frame" }.freeze
    # Stream com produtor e sem consumidor por 5 min ou mais (entre leituras) vira atenção na Saúde.
    IDLE_WARN = 5.minutes
    IDLE_TTL = 30.minutes # marca de ocioso esquecida (a Saúde roda a cada 10 min e refaz)

    Stream = Data.define(:name, :point, :consumers) do
      def idle? = consumers.empty?
    end

    module_function

    # Hash cru do go2rtc. Levanta Drivers::Go2rtc::Error (fora do ar, resposta ruim).
    def raw
      JSON.parse(Drivers::Go2rtc.request(Net::HTTP::Get, "/api/streams").body.presence || "{}")
    rescue JSON::ParserError
      raise Drivers::Go2rtc::Error, "go2rtc respondeu sem JSON."
    end

    # Streams com produtor ativo dos pontos `points` (do tenant), com o tipo de cada consumidor.
    def streams(points, data = raw)
      by_id = points.index_by(&:id)
      data.filter_map do |name, s|
        next unless s.is_a?(Hash) && Array(s["producers"]).any? { |pr| active?(pr) }

        point = by_id[name] || ((owner = Drivers::Go2rtc.playback_owner(name)) && by_id[owner["point"]])
        next unless point

        Stream.new(name: name, point: point, consumers: Array(s["consumers"]).map { |c| kind(c) })
      end
    end

    def active?(producer) = producer.is_a?(Hash) && producer["id"].present?

    def kind(consumer) = KINDS.fetch(consumer.is_a?(Hash) ? consumer["user_agent"].to_s : "", "person")

    # Totais do local para o Sistema: {active:, idle:} ou nil (sem GO2RTC_URL ou go2rtc fora do ar).
    def totals(points)
      return unless Drivers::Go2rtc.url

      list = streams(points)
      { active: list.size, idle: list.count(&:idle?) }
    rescue Drivers::Go2rtc::Error
      nil
    end

    # Marca a primeira vez que o stream foi visto ocioso; devolve desde quando (nil = tem consumidor).
    def idle_since(stream, now: Time.current)
      key = "cameras:ocioso:#{stream.name}"
      return Rails.cache.delete(key) && nil unless stream.idle?

      since = Rails.cache.read(key) || now
      Rails.cache.write(key, since, expires_in: IDLE_TTL)
      since
    end

    # Apaga a marca dos pontos que não estão com produtor ativo nesta leitura: o produtor fechou, e ocioso de novo
    # depois recomeça a contagem (senão uma reabertura sem consumidor herdaria a marca antiga e daria atenção falsa).
    def forget_idle(points, list)
      open = list.map(&:name).to_set
      points.each { |p| Rails.cache.delete("cameras:ocioso:#{p.id}") unless open.include?(p.id) }
    end

    def idle_too_long?(stream, now: Time.current)
      (since = idle_since(stream, now: now)) && now - since >= IDLE_WARN
    end
  end
end
