module Drivers
  # Etiqueta eletrônica de gôndola (e-ink) pelo access point OpenEPaperLink (issues#317). Um AP (integração) tem
  # várias etiquetas; cada etiqueta é um aparelho com Nome, Preço, Preço antigo e Promoção (comandáveis), Aplicada
  # e Bateria (só leitura). API HTTP do firmware do AP (github.com/OpenEPaperLink/OpenEPaperLink, ESP32_AP-Flasher,
  # `src/web.cpp` e `src/tag_db.cpp`; wiki "Json template"):
  #   GET  /get_db[?pos=N|?mac=MAC] → {"tags": [{mac, alias, hwType, pending, lastseen (epoch s), batteryMv…}], "continu": N}
  #   GET  /tagtypes/<hwType em hex, 2 dígitos>.json → {name, width, height}
  #   POST /jsonupload (formulário: mac, json) → a etiqueta recebe o desenho na próxima vez que acordar.
  # O desenho é o JSON do próprio AP (texto, caixa, linha), sem gerar imagem no servidor. Mudar Nome, Preço, Preço
  # antigo ou Promoção redesenha com o valor novo e o atual dos outros; Aplicada fica falsa até o AP não ter mais
  # nada pendente para a etiqueta (a etiqueta acorda em intervalos: pode levar minutos).
  # Endereço do aparelho {host, port, mac, hw_type, width, height, offline_after_s}; ponto {field}.
  class OpenEpaperLink
    FIELDS = %w[name price old_price promo].freeze
    OFFLINE_AFTER = 3600
    MAX_PAGES = 50
    # Tipos mais comuns quando o AP não informa o tamanho (hwType → [nome, largura, altura]).
    HW_TYPES = { 0x00 => [ "1,54\"", 152, 152 ], 0x01 => [ "2,9\"", 296, 128 ], 0x02 => [ "4,2\"", 400, 300 ],
                 0x11 => [ "2,9\"", 296, 128 ], 0x12 => [ "4,2\"", 400, 300 ] }.freeze
    DEFAULT_SIZE = [ 296, 128 ].freeze
    # Cores do desenho do AP.
    WHITE = 0
    BLACK = 1
    RED = 2

    class << self
      def base(address) = "http://#{address['host']}:#{address['port'].presence || 80}"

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
        mac = device.address["mac"].presence || device.external_id
        j = LanHttp.get("#{base(device.address)}/get_db?mac=#{mac}")
        raise Integrations::Error, "#{device.address['host']} não respondeu como um access point OpenEPaperLink." unless j.is_a?(Hash) && j["tags"].is_a?(Array)

        same = ->(t) { t.is_a?(Hash) && t["mac"].to_s.casecmp?(mac.to_s) }
        # Firmware sem o filtro por MAC devolve a primeira página: procura nas outras.
        j["tags"].find(&same) || tags(device.address).find(&same)
      end

      # Inventário da integração: uma entrada por etiqueta (id = MAC).
      def entries(integration)
        address = { "host" => integration.settings["host"], "port" => (integration.settings["port"].presence || 80).to_i }
        sizes = {}
        tags(address).map do |t|
          hw = t["hwType"].to_i
          name, width, height = sizes[hw] ||= hw_type(address, hw)
          entry(t, address.merge("mac" => t["mac"], "hw_type" => hw, "width" => width, "height" => height, "offline_after_s" => OFFLINE_AFTER), name)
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
                        { "name" => "Aplicada", "capability" => "onoff", "writable" => false, "icon" => "check-circle", "options" => [ "Aplicada", "Aguardando a etiqueta" ],
                          "address" => { "field" => "applied", "supports" => [], "show_changed_at" => true } },
                        (battery_point if battery(tag)) ].compact }
      end

      def battery_point = { "name" => "Bateria", "capability" => "measure", "unit" => "V", "state_class" => "measurement", "icon" => "battery", "address" => { "field" => "battery" } }

      # [nome, largura, altura] do tipo de etiqueta: o AP diz; sem resposta, a tabela; sem ela, 2,9".
      def hw_type(address, hw)
        j = LanHttp.get("#{base(address)}/tagtypes/#{format('%02X', hw)}.json")
        w, h = j["width"].to_i, j["height"].to_i
        raise Integrations::Error, "tamanho" unless w.positive? && h.positive?

        [ j["name"].presence, w, h ]
      rescue Integrations::Error
        HW_TYPES.fetch(hw) { [ nil, *DEFAULT_SIZE ] }
      end

      def battery(tag)
        mv = tag["batteryMv"].to_i
        (mv / 1000.0).round(2) if mv.positive?
      end

      # Desenho no JSON do AP. `values` = {field → valor}. Duas larguras: pequena (até 2,9") e maior.
      def draw(width, height, values)
        w, h = width.to_i.positive? ? width.to_i : DEFAULT_SIZE[0], height.to_i.positive? ? height.to_i : DEFAULT_SIZE[1]
        big = w >= 360 && h >= 200
        small_font, name_font = big ? %w[fonts/bahnschrift30 fonts/bahnschrift30] : %w[fonts/bahnschrift20 fonts/bahnschrift20]
        char = big ? 16 : 11 # largura média de um caractere da fonte do nome (para riscar o preço antigo)
        pad = big ? 10 : 4
        name = values["name"].to_s.squish.truncate(((w - 2 * pad) / char).clamp(8, 60))
        price = money(values["price"])
        promo = values["promo"] == true
        old = money(values["old_price"]) if promo
        list = [ { "box" => [ 0, 0, w, h, WHITE ] } ]
        list << { "text" => [ pad, pad, name, name_font, BLACK, 0 ] } if name.present?
        list << { "text" => [ w - pad, big ? (h / 2) - 45 : 34, price, "fonts/bahnschrift70", promo ? RED : BLACK, 2 ] } if price.present?
        if promo
          seal_h = big ? 44 : 26
          seal_w = big ? 190 : 110
          list << { "box" => [ 0, h - seal_h, seal_w, seal_h, RED ] }
          list << { "text" => [ pad, h - seal_h + (big ? 6 : 3), "Promoção", small_font, WHITE, 0 ] }
          if old.present?
            x = seal_w + pad * 2
            y = h - seal_h + (big ? 6 : 3)
            list << { "text" => [ x, y, old, small_font, BLACK, 0 ] }
            list << { "line" => [ x, y + (seal_h / 2) - 2, x + (old.length * char), y + (seal_h / 2) - 2, BLACK ] }
          end
        end
        list
      end

      # "12,90" → "R$ 12,90"; texto com símbolo ou letras fica como veio.
      def money(value)
        s = value.to_s.squish
        s.match?(/\A\d[\d.,]*\z/) ? "R$ #{s}" : s
      end

      def values(device, overrides = {})
        device.points.to_h { |p| [ p.address["field"], p.value ] }.slice(*FIELDS).merge(overrides).tap do |v|
          v["name"] = device.name if v["name"].blank?
        end
      end

      def upload(device, values)
        a = device.address
        json = draw(a["width"], a["height"], values).to_json
        LanHttp.post("#{base(a)}/jsonupload", URI.encode_www_form(mac: a["mac"].presence || device.external_id, json: json),
                     headers: { "Content-Type" => "application/x-www-form-urlencoded" }, raw: true)
      end

      # Leitura (a cada 60 s): pendente no AP → Aplicada falsa; sem pendência → verdadeira (a hora fica no ponto).
      # Sem ser vista há mais de `offline_after_s` = fora; AP sem resposta = exceção (o Polling marca fora).
      def poll(device)
        t = tag(device) or raise Integrations::Error, "O access point não lista mais a etiqueta #{device.external_id}."
        seen = Time.zone.at(t["lastseen"].to_i) if t["lastseen"].to_i.positive?
        device.update_columns(last_seen_at: seen) if seen
        limit = (device.address["offline_after_s"].presence || OFFLINE_AFTER).to_i
        return Drivers.offline!(device) if seen.nil? || seen < limit.seconds.ago

        device.update_columns(status: "online")
        points = device.points.reject(&:disabled).index_by { |p| p.address["field"] }
        points["applied"]&.report!(!ActiveModel::Type::Boolean.new.cast(t["pending"]))
        (b = battery(t)) && points["battery"]&.report!(b)
        # Ponto de comando que estava "sem sinal" volta com o mesmo valor.
        points.slice(*FIELDS).each_value { |p| p.report!(p.value) if p.quality == "unavailable" }
      end

      def unavailable!(device) = Drivers.offline!(device)
    end

    def execute(point, command, value)
      field = point.address["field"]
      raise Points::Command::Error.new(:not_writable, "Este ponto da etiqueta não recebe comando.") unless FIELDS.include?(field)

      device = point.device
      v = Points::Command.new(point, command, value).new_value
      begin
        self.class.upload(device, self.class.values(device, field => v))
      rescue Integrations::Error
        Drivers.offline!(device)
        raise
      end
      point.report!(v)
      device.points.find { |p| p.address["field"] == "applied" }&.report!(false)
      device.update_columns(status: "online")
    end
  end
end
