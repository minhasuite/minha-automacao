module Drivers
  # Etiqueta eletrônica de gôndola (e-ink) pelo access point OpenEPaperLink (issues#317). Um AP (integração) tem
  # várias etiquetas; cada etiqueta é um aparelho com Nome, Preço, Preço antigo e Promoção (comandáveis), Reenviar
  # (botão), Aplicada e Bateria (só leitura). API HTTP do firmware do AP (github.com/OpenEPaperLink/OpenEPaperLink,
  # ESP32_AP-Flasher `src/web.cpp` e `src/tag_db.cpp`; conferida num AP 3.04 BLE_ONLY_AP com uma etiqueta Gicisky
  # BLE 2,13" BWR em 21/12/2026):
  #   GET  /get_db[?pos=N|?mac=MAC] → {"tags": [{mac, alias, hwType, pending, lastseen, updatelast, updatecount,
  #                                   batteryMv…}], "continu": N}
  #   GET  /tagtypes/<hwType em hex, 2 dígitos>.json → {name, width, height, colortable}
  #   POST /imgupload (multipart: mac, dither=0, file=JPEG) → "Ok, saved"; a etiqueta recebe quando acordar.
  #   POST /tag_cmd (formulário: mac, cmd=refresh) → reenvia a imagem atual.
  # A imagem é desenhada aqui (`Picture`, ruby-vips): as fontes do AP não têm "R$", vírgula nem acento.
  #
  # Mudar Nome, Preço, Preço antigo ou Promoção grava o valor na hora (o comando confirma se o AP respondeu) e agenda
  # um redesenho com espera curta (`DEBOUNCE`, `OpenEpaperLinkRedrawJob`), um por etiqueta na fila: os três comandos
  # de "preço, preço antigo e promoção" seguidos viram uma transferência só (cada uma gasta bateria da etiqueta).
  # Aplicada = sem pendência no AP **e** a etiqueta recebeu depois do envio (`updatelast` ≥ hora do envio ou
  # `updatecount` maior que no envio): AP que reinicia no meio zera o `pending` sem entregar.
  # Endereço do aparelho {host, port, mac, hw_type, width, height, accent, offline_after_s, redraw_at, sent_at,
  # sent_count}; ponto {field}.
  class OpenEpaperLink
    FIELDS = %w[name price old_price promo].freeze
    OFFLINE_AFTER = 3600
    MAX_PAGES = 50
    DEBOUNCE = 2.seconds
    # Redesenho agendado que não rodou nesse tempo (fila parada, servidor reiniciado) é agendado de novo.
    STALE_REDRAW = 1.minute
    RED = [ 255, 0, 0 ].freeze
    YELLOW = [ 255, 255, 0 ].freeze
    # Tipos conhecidos quando o AP não informa o tamanho (hwType → [nome, largura, altura, destaque]).
    HW_TYPES = { 0x00 => [ "1,54\"", 152, 152, RED ], 0x01 => [ "2,9\"", 296, 128, RED ], 0x02 => [ "4,2\"", 400, 300, RED ],
                 0x11 => [ "2,9\"", 296, 128, RED ], 0x12 => [ "4,2\"", 400, 300, RED ],
                 0xB1 => [ "Gicisky BLE EPD BWR 2.13\"", 250, 128, RED ] }.freeze
    DEFAULT_SIZE = [ 296, 128 ].freeze
    # Bateria baixa (tela Etiquetas, issues#333): abaixo disto, em V, a linha ganha o selo de alerta. As etiquetas
    # usam duas pilhas de 1,5 V (ou uma CR2450 de 3 V); perto de 2,6 V o e-ink começa a falhar no redesenho.
    LOW_BATTERY_V = 2.6

    class << self
      def base(address) = "http://#{address['host']}:#{address['port'].presence || 80}"
      def mac(device) = device.address["mac"].presence || device.external_id

      # Etiquetas do AP (todas as páginas do /get_db). Resposta sem "tags" = AP inválido.
      def tags(address)
        list = []
        pos = 0
        MAX_PAGES.times do
          j = LanHttp.get("#{base(address)}/get_db?pos=#{pos}")
          raise Integrations::Error, "#{address['host']} não respondeu como um access point OpenEPaperLink." unless j.is_a?(Hash) && j["tags"].is_a?(Array)

          list.concat(j["tags"].select { |t| t.is_a?(Hash) && t["mac"].present? })
          break if j["continu"].to_i <= pos

          pos = j["continu"].to_i
        end
        list
      end

      def tag(device)
        mac = mac(device)
        j = LanHttp.get("#{base(device.address)}/get_db?mac=#{mac}")
        raise Integrations::Error, "#{device.address['host']} não respondeu como um access point OpenEPaperLink." unless j.is_a?(Hash) && j["tags"].is_a?(Array)

        same = ->(t) { t.is_a?(Hash) && t["mac"].to_s.casecmp?(mac.to_s) }
        # Firmware sem o filtro por MAC devolve a primeira página: procura nas outras.
        j["tags"].find(&same) || tags(device.address).find(&same)
      end

      # Etiqueta que o AP precisa listar (comando e leitura).
      def tag!(device) = tag(device) || raise(Integrations::Error, "O access point não lista mais a etiqueta #{device.external_id}.")

      # Inventário da integração: uma entrada por etiqueta (id = MAC).
      def entries(integration)
        address = { "host" => integration.settings["host"], "port" => (integration.settings["port"].presence || 80).to_i }
        types = {}
        tags(address).map do |t|
          hw = t["hwType"].to_i
          name, width, height, accent = types[hw] ||= hw_type(address, hw)
          entry(t, address.merge("mac" => t["mac"], "hw_type" => hw, "width" => width, "height" => height, "accent" => accent,
                                 "offline_after_s" => OFFLINE_AFTER), name)
        end
      end

      def entry(tag, address, size_name)
        { "id" => tag["mac"], "kind" => "open_epaper_link", "name" => tag["alias"].presence || tag["mac"], "manufacturer" => "OpenEPaperLink",
          "model" => [ size_name, "hwType #{format('%02X', address['hw_type'])}" ].compact.join(" · "),
          "category" => "Etiqueta e-ink #{address['width']}×#{address['height']}", "online" => true, "poll_s" => 60, "address" => address,
          "points" => [ { "name" => "Nome", "capability" => "text", "icon" => "document-text", "address" => { "field" => "name" } },
                        { "name" => "Preço", "capability" => "text", "icon" => "cash", "address" => { "field" => "price" } },
                        { "name" => "Preço antigo", "capability" => "text", "icon" => "cash", "address" => { "field" => "old_price" } },
                        { "name" => "Promoção", "capability" => "onoff", "icon" => "tag", "address" => { "field" => "promo" } },
                        { "name" => "Reenviar", "capability" => "command", "icon" => "arrow-path", "address" => { "field" => "refresh" } },
                        { "name" => "Aplicada", "capability" => "onoff", "writable" => false, "icon" => "check-circle", "options" => [ "Aplicada", "Aguardando a etiqueta" ],
                          "address" => { "field" => "applied", "supports" => [], "show_changed_at" => true } },
                        (battery_point if battery(tag)) ].compact }
      end

      def battery_point = { "name" => "Bateria", "capability" => "measure", "unit" => "V", "state_class" => "measurement", "icon" => "battery", "address" => { "field" => "battery" } }

      # [nome, largura, altura, destaque] do tipo de etiqueta: o AP diz; sem resposta, a tabela; sem ela, 2,9" só preto e branco.
      def hw_type(address, hw)
        j = LanHttp.get("#{base(address)}/tagtypes/#{format('%02X', hw)}.json")
        w, h = j["width"].to_i, j["height"].to_i
        raise Integrations::Error, "tamanho" unless w.positive? && h.positive?

        [ j["name"].presence, w, h, accent(j["colortable"]) ]
      rescue Integrations::Error
        HW_TYPES.fetch(hw) { [ nil, *DEFAULT_SIZE, nil ] }
      end

      # Cor de destaque da `colortable` do tipo ({"white": [r,g,b], "black": …, "red": …} ou lista de [r,g,b]):
      # vermelho ou amarelo; só preto e branco = nil.
      def accent(table)
        rgbs = table.is_a?(Hash) ? table.values : Array(table)
        rgbs = rgbs.select { |c| c.is_a?(Array) && c.size == 3 }.map { |c| c.map(&:to_i) }
        rgbs.find { |r, g, b| r > 200 && g < 100 && b < 100 } || rgbs.find { |r, g, b| r > 200 && g > 200 && b < 100 }
      end

      def battery(tag)
        mv = tag["batteryMv"].to_i
        (mv / 1000.0).round(2) if mv.positive?
      end

      def values(device, overrides = {})
        device.points.to_h { |p| [ p.address["field"], p.value ] }.slice(*FIELDS).merge(overrides).tap do |v|
          v["name"] = device.name if v["name"].blank?
        end
      end

      def picture(device, values = values(device))
        a = device.address
        Picture.new(a["width"], a["height"], values, accent: a["accent"])
      end

      # Agenda o redesenho (um por etiqueta na fila). Com um já agendado, o que está na fila desenha os valores novos.
      def schedule_redraw(device)
        device.with_lock do
          at = device.address["redraw_at"].presence && Time.zone.parse(device.address["redraw_at"])
          next if at && at > STALE_REDRAW.ago

          device.update_columns(address: device.address.merge("redraw_at" => Time.current.iso8601(3)))
          OpenEpaperLinkRedrawJob.set(wait: DEBOUNCE).perform_later(device.id)
        end
      end

      # Desenha com os valores atuais e envia. Guarda a hora e o `updatecount` do envio para a leitura de Aplicada.
      def redraw!(device)
        device.update_columns(address: device.address.except("redraw_at"))
        count = tag!(device)["updatecount"].to_i
        upload(device, picture(device).jpeg)
        # Relê o address sob trava: um `redraw_at` agendado durante o upload fica (o job dele desenha de novo).
        device.with_lock do
          device.update_columns(status: "online", address: device.address.merge("sent_at" => Time.current.to_i, "sent_count" => count))
        end
        applied_point(device)&.report!(false)
      rescue Integrations::Error
        Drivers.offline!(device)
        raise
      end

      def upload(device, jpeg)
        boundary = "----minhaautomacao#{SecureRandom.hex(8)}"
        parts = { "mac" => mac(device), "dither" => "0" }.map do |k, v|
          "--#{boundary}\r\nContent-Disposition: form-data; name=\"#{k}\"\r\n\r\n#{v}\r\n"
        end
        body = (parts.join + "--#{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"etiqueta.jpg\"\r\n" \
                             "Content-Type: image/jpeg\r\n\r\n").b + jpeg.b + "\r\n--#{boundary}--\r\n".b
        LanHttp.post("#{base(device.address)}/imgupload", body, headers: { "Content-Type" => "multipart/form-data; boundary=#{boundary}" }, raw: true, timeout: 20)
      end

      def refresh!(device)
        LanHttp.post("#{base(device.address)}/tag_cmd", URI.encode_www_form(mac: mac(device), cmd: "refresh"),
                     headers: { "Content-Type" => "application/x-www-form-urlencoded" }, raw: true)
        device.update_columns(address: device.address.merge("sent_at" => Time.current.to_i, "sent_count" => nil))
        applied_point(device)&.report!(false)
      end

      def applied_point(device) = device.points.find { |p| p.address["field"] == "applied" }

      # Aplicada: nada pendente e recebida depois do último envio (sem envio registrado, só o pendente).
      def applied?(device, tag)
        return false if ActiveModel::Type::Boolean.new.cast(tag["pending"]) || device.address["redraw_at"].present?

        sent = device.address["sent_at"].to_i
        return true unless sent.positive?

        count = device.address["sent_count"]
        tag["updatelast"].to_i >= sent || (!count.nil? && tag["updatecount"].to_i > count.to_i)
      end

      # Leitura (a cada 60 s): Aplicada, bateria e visto por último. Sem ser vista há mais de `offline_after_s` =
      # fora; AP sem resposta = exceção (o Polling marca fora). Redesenho agendado que se perdeu vai de novo.
      def poll(device)
        t = tag!(device)
        seen = Time.zone.at(t["lastseen"].to_i) if t["lastseen"].to_i.positive?
        device.update_columns(last_seen_at: seen) if seen
        limit = (device.address["offline_after_s"].presence || OFFLINE_AFTER).to_i
        return Drivers.offline!(device) if seen.nil? || seen < limit.seconds.ago

        device.update_columns(status: "online")
        schedule_redraw(device) if (r = device.address["redraw_at"].presence) && Time.zone.parse(r) <= STALE_REDRAW.ago
        points = device.points.reject(&:disabled).index_by { |p| p.address["field"] }
        points["applied"]&.report!(applied?(device, t))
        (b = battery(t)) && points["battery"]&.report!(b)
        # Ponto de comando que estava "sem sinal" volta com o mesmo valor.
        points.slice(*FIELDS, "refresh").each_value { |p| p.report!(p.value) if p.quality == "unavailable" }
      end

      def unavailable!(device) = Drivers.offline!(device)
    end

    # Grava o valor e agenda o redesenho. O AP precisa responder (e listar a etiqueta) para o comando confirmar.
    def execute(point, command, value)
      field = point.address["field"]
      device = point.device
      unless FIELDS.include?(field) || field == "refresh"
        raise Points::Command::Error.new(:not_writable, "Este ponto da etiqueta não recebe comando.")
      end

      v = Points::Command.new(point, command, value).new_value
      begin
        self.class.tag!(device)
        self.class.refresh!(device) if field == "refresh"
      rescue Integrations::Error
        Drivers.offline!(device)
        raise
      end
      device.update_columns(status: "online")
      point.report!(field == "refresh" ? Time.current.iso8601 : v)
      return if field == "refresh"

      self.class.applied_point(device)&.report!(false)
      self.class.schedule_redraw(device)
    end
  end
end
