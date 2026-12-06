module Points
  # Nome dos canais de interruptor multicanal ("Interruptor 1..4" de fábrica):
  # a sugestão (Saúde dos aparelhos e adoção usam a mesma), a validação, a
  # gravação no ponto e o nome técnico que fica como detalhe depois de renomear.
  # Ver docs/saude-aparelhos.md ("Canal sem nome") e docs/integracoes.md.
  #
  # Nada aqui comanda aparelho: só lê o cadastro, o de-para (`ExternalRef`) e o
  # inventário da integração.
  module ChannelName
    MAX = 60

    # Erro de um nome digitado (vazio, comprido ou de fábrica), com o texto da tela.
    class Invalid < StandardError; end

    module_function

    # Canais de um aparelho (pontos ou entradas do inventário): pontos de comando, sem helper,
    # cuja capacidade aparece 2+ vezes no aparelho (um "Liga/desliga" e um "Intensidade" da
    # mesma lâmpada não são dois canais).
    def channels(list)
      cmd = list.select { |p| Point::CHANNEL_CAPABILITIES.include?(attr(p, :capability).to_s) && attr(p, :helper).blank? }
      many = cmd.group_by { |p| attr(p, :capability).to_s }.select { |_, v| v.size >= 2 }.keys
      cmd.select { |p| many.include?(attr(p, :capability).to_s) }
    end

    # Canais ainda com o nome de fábrica.
    def unnamed(list) = channels(list).select { |p| Point.default_channel_name?(attr(p, :name), attr(p, :capability)) }

    # Sugestão para um ponto já cadastrado: 1) o nome do de-para do HA (ExternalRef com o ponto
    # de alvo e nome que não seja de fábrica); 2) área do ponto ou do aparelho + nº do canal; 3) "".
    def suggest(point)
      ref = ExternalRef.where(site_id: point.site_id, target_type: "Point", target_id: point.id).where.not(name: [ nil, "" ])
                       .order(:created_at).pluck(:name).map(&:squish).find { |n| n.length <= MAX && !Point.default_channel_name?(n, point.capability) }
      return ref if ref

      area = point.area || point.device&.area
      return "" if area.blank?

      n = number(point.name, point.address, nil) ||
          number(nil, nil, (point.device ? channels(point.device.points.where(disabled: false).order(:name).to_a) : [ point ]).index(point))
      by_area(area.name, n)
    end

    # Sugestão na adoção (ainda sem ponto): o cômodo da conta (`Integrations.suggest_area`) + nº.
    def suggest_for_entry(site, entry, point, areas = site.areas.to_a)
      ref = ::Integrations.suggest_area(site, entry["room"], areas).to_s
      area = ref.start_with?("new:") ? ref.delete_prefix("new:") : areas.find { |a| a.id == ref }&.name
      list = channels(Array(entry["points"]))
      by_area(area, number(point["name"], point["address"], list.index(point)))
    end

    def by_area(area, n)
      return "" if area.blank?

      [ area, n ].compact.join(" ").then { |s| s.length <= MAX ? s : "" }
    end

    # Número do canal: o do nome de fábrica ("Interruptor 3"), senão o dp/código, senão a posição.
    def number(name, address, index)
      name.to_s[/(\d{1,2})(\s*\(.*\))?\z/, 1] || address.to_h["dps"].to_s[/\A\d{1,3}\z/] ||
        address.to_h["code"].to_s[/(\d{1,2})\z/, 1] || (index && (index + 1).to_s)
    end

    # nil = vale; senão o texto do erro.
    def error_for(name, capability = nil)
      n = name.to_s.squish
      return text(:blank) if n.empty?
      return text(:too_long, max: MAX) if n.length > MAX

      text(:factory) if Point.default_channel_name?(n, capability)
    end

    def valid?(name, capability = nil) = error_for(name, capability).nil?

    # Grava o nome pelo cadastro (AuditEvent `update` com a pessoa). A `key` não muda.
    # Nome falado da Alexa e da ponte iguais ao nome antigo passam a seguir o nome novo;
    # o que a pessoa escreveu diferente fica.
    def rename!(point, name, user: nil)
      err = error_for(name, point.capability) and raise Invalid, err
      old = point.name
      Current.set(user: user || Current.user) do
        Point.transaction do
          point.alexa_name = nil if point.alexa_name.present? && point.alexa_name.casecmp?(old)
          point.update!(name: name.to_s.squish)
          BridgeExposure.where(point_id: point.id).find_each { |b| b.update!(name: nil) if b.name.present? && b.name.casecmp?(old) }
        end
      end
      point
    end

    # Nome técnico de um canal já nomeado ("Interruptor 3 · dp 3"): o nome do ponto de mesma
    # identidade (dps/code…) no inventário da integração, senão o dp/código do endereço.
    # nil quando não é canal, ainda tem o nome de fábrica ou não há o que mostrar.
    # `inventory` = cache {device_id => entrada} para listas (página do aparelho).
    def technical(point, inventory: {})
      return nil unless Point::CHANNEL_CAPABILITIES.include?(point.capability) && point.helper.blank?
      return nil if point.default_channel_name?

      addr = point.address.to_h
      raw = addr["dps"].presence ? "dp #{addr['dps']}" : addr["code"].presence
      inv = inventory_name(point, inventory)
      inv = nil if inv&.casecmp?(point.name)
      parts = [ inv, raw ].compact
      parts.empty? ? nil : parts.join(" · ")
    end

    def inventory_name(point, cache)
      device = point.device or return nil
      return nil unless device.integration_id && device.external_id.present?

      entry = cache.fetch(device.id) { cache[device.id] = device.integration&.found&.find { |e| e["id"].to_s == device.external_id.to_s } }
      return nil unless entry

      id = identity(point.address)
      return nil if id.empty?

      Array(entry["points"]).find { |p| identity(p["address"]) == id }&.dig("name").presence
    end

    # Identidade do ponto no aparelho (Integrations::IDENTITY + o código do dp da nuvem).
    def identity(address)
      a = address.to_h.stringify_keys
      a.slice(*::Integrations::IDENTITY).transform_values(&:to_s).presence || a.slice("code").transform_values(&:to_s)
    end

    # Nome do campo da adoção para o ponto da entrada: "dps-1", "siid-2_piid-1", "code-switch_1", senão "i<posição>".
    def field_key(point, index)
      id = identity(point["address"])
      id.empty? ? "i#{index}" : id.map { |k, v| "#{k}-#{v.parameterize(separator: '_')}" }.join("_")
    end

    def attr(p, k) = p.is_a?(Hash) ? (p[k.to_s] || p[k.to_sym]) : p.public_send(k)

    def text(key, **) = I18n.t("channel_name.#{key}", **)
  end
end
