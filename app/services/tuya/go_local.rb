module Tuya
  # Leva para a rede local o aparelho Tuya adotado pela nuvem (issues#416). O
  # `tuya_cloud` com local_key (e sem `address.via`: o sub-dispositivo do hub fica
  # na nuvem) que respondeu a uma leitura de estado com a chave vira `tuya_local`
  # com host e versão, mantendo id, integração, external_id, chave, os pontos e o
  # `address.code` de cada ponto (a nuvem fica de reserva no Drivers::TuyaLocal).
  # A varredura seguinte não desfaz: `match_drivers` casa os dois drivers.
  #
  # Onde achar o IP, nesta ordem: o anúncio UDP fresco (POST /tuya/announces) e,
  # sem ele, a sonda da sub-rede (`Tuya::Probe`). Quem pede: a adoção e a
  # varredura da conta (TuyaPlugin.refresh), o anúncio, o reparo das 07:30
  # (SignalReport) e o botão "Usar a rede local" (técnico+). Tudo pelo
  # `GoLocalJob` (fila slow), uma busca por instalação por vez; a sonda
  # automática no máximo uma vez por dia por instalação (a do reparo é à parte).
  #
  # Ajustes em `tenants.settings["tuya"]` (ausente = ligado): `auto_local` (levar
  # sozinho; o botão funciona sempre) e `listen_on_local` (ligar o ouvinte ao levar).
  module GoLocal
    ACTION = "device.go_local".freeze
    SETTINGS_KEY = "tuya".freeze
    SETTINGS = %w[auto_local listen_on_local].freeze
    DRIVERS = Tuya::Cloud::DRIVERS
    SEARCH_TTL = 10.minutes
    LOCK_TTL = 10.minutes
    ANNOUNCE_EVERY = 1.hour
    STATUSES = %w[searching ok not_found].freeze

    module_function

    # --- quem pode ---

    def tuya?(device) = DRIVERS.include?(device&.driver)

    def eligible?(device)
      device.driver == "tuya_cloud" && device.removed_at.nil? && device.credential.present? && device.external_id.present? &&
        device.address.to_h["via"].blank?
    end

    # Selo da página do aparelho: "local" (comando pela rede) ou "cloud"; nil se não é Tuya.
    def connection_mode(device)
      return nil unless tuya?(device)

      device.tuya_local? && device.local_address? ? "local" : "cloud"
    end

    # --- ajustes da instalação ---

    def settings(tenant) = SETTINGS.index_with { |k| tenant.settings.to_h.dig(SETTINGS_KEY, k) != false }
    def auto?(tenant) = settings(tenant)["auto_local"]
    def listen?(tenant) = settings(tenant)["listen_on_local"]

    def configure!(tenant, values)
      cast = ActiveModel::Type::Boolean.new
      given = SETTINGS.to_h { |k| [ k, cast.cast(values[k] || values[k.to_sym]) == true ] }
      tenant.update!(settings: tenant.settings.to_h.merge(SETTINGS_KEY => tenant.settings.to_h[SETTINGS_KEY].to_h.merge(given)))
    end

    # --- promoção ---

    def fresh_host(device)
      device.announced_host.presence if device.announced_at && device.announced_at > Diagnostics::Fixes::ApplyIp::ANNOUNCE_FRESH.ago
    end

    # Tenta pelo anúncio fresco (a versão anunciada primeiro). → true se promoveu.
    def try_announce(device, version: nil, user: nil, manual: false)
      host = fresh_host(device) or return false
      hit = Probe.match(device, host, [ version.presence, *Probe::VERSIONS ].compact) or return false
      promote!(device, host: host, version: hit[0], source: "udp", dps: hit[1], user: user, manual: manual)
    end

    # Grava a promoção (só depois de uma leitura de estado bem-sucedida com a chave).
    # `source` no AuditEvent: udp|probe, ou manual pelo botão (aí `found_by` diz onde achou).
    def promote!(device, host:, version:, source:, dps: nil, user: nil, manual: false)
      device.reload
      return false unless eligible?(device)

      address = device.address.to_h.merge("host" => host, "version" => version.to_s).except("port")
      attrs = { driver: "tuya_local", address: address }
      attrs[:listen] = true if listen?(device.tenant)
      from = device.driver
      details = { "from_driver" => from, "to_driver" => "tuya_local", "host" => host, "version" => version.to_s, "source" => manual ? "manual" : source }
      details["found_by"] = source if manual
      Device.transaction do
        device.update!(attrs)
        AuditEvent.create!(tenant_id: device.tenant_id, user_id: user&.id, action: ACTION, auditable_type: "Device", auditable_id: device.id,
                           details: details)
      end
      Drivers::TuyaLocal.report(device, dps) if dps.present?
      true
    end

    # --- fila ---

    # Adoção e varredura: os tuya_cloud com chave entram na fila (com o ajuste ligado).
    def queue_auto(devices)
      list = Array(devices).select { |d| eligible?(d) }
      return if list.empty? || !auto?(list.first.tenant)

      GoLocalJob.perform_later(list.map(&:id), "auto")
    end

    # Anúncio UDP: no máximo uma tentativa por aparelho por hora.
    def queue_announce(device, version: nil)
      return false unless eligible?(device) && auto?(device.tenant)
      return false unless Rails.cache.write("tuya:go_local:announce:#{device.id}", true, unless_exist: true, expires_in: ANNOUNCE_EVERY)

      GoLocalJob.perform_later([ device.id ], "auto", { device.id => version.to_s }.compact_blank)
      true
    end

    # Botão "Usar a rede local": false se já há uma busca nesta instalação (409).
    def start_search!(device, user: nil)
      return false unless claim(device.tenant_id)

      store_search(device, "searching")
      GoLocalJob.perform_later([ device.id ], "manual", {}, device.tenant_id, user&.id) # `claimed` leva o tenant para soltar a trava
      true
    end

    # --- uma busca por instalação por vez ---

    def lock_key(tenant_id) = "tuya:go_local:lock:#{tenant_id}"
    def claim(tenant_id) = Rails.cache.write(lock_key(tenant_id), true, unless_exist: true, expires_in: LOCK_TTL)
    def release(tenant_id) = Rails.cache.delete(lock_key(tenant_id))
    def busy?(tenant_id) = Rails.cache.exist?(lock_key(tenant_id))

    # --- estado do botão (por aparelho, SEARCH_TTL) ---

    def search_key(device) = "tuya:go_local:search:#{device.id}"
    def search(device) = Rails.cache.read(search_key(device))

    def store_search(device, status, host: nil)
      Rails.cache.write(search_key(device), { "status" => status, "at" => Time.current.iso8601, "host" => host }.compact, expires_in: SEARCH_TTL)
    end

    # --- a busca (GoLocalJob) ---

    # `mode`: "auto" (sonda no máximo uma vez por dia) ou "manual" (sonda sempre).
    # `versions`: {id → versão anunciada}. `claimed`: a trava já foi pega (o id da instalação). → ids promovidos.
    def run(device_ids, mode: "auto", versions: {}, claimed: false, user: nil)
      all = Device.where(id: device_ids).to_a
      devices = all.select { |d| eligible?(d) }
      tenant = all.first&.tenant or return []
      return [] if mode != "manual" && !auto?(tenant)
      return [] unless claimed || claim(tenant.id)

      begin
        manual = mode == "manual"
        promoted = devices.select { |d| try_announce(d, version: versions.to_h[d.id], user: user, manual: manual) }
        rest = (devices - promoted).reject { |d| fresh_host(d) } # anúncio fresco que não respondeu: chave errada, a sonda não ajuda
        promoted += probe(tenant, rest, user: user, manual: manual) if rest.any? && probe_allowed?(tenant, mode)
        finish_manual(device_ids, mode, promoted)
        promoted.map(&:id)
      ensure
        release(tenant.id)
      end
    end

    def finish_manual(device_ids, mode, promoted)
      return nil unless mode == "manual"

      Device.where(id: device_ids).find_each do |d|
        ok = promoted.any? { |p| p.id == d.id } || (d.tuya_local? && d.local_address?)
        store_search(d, ok ? "ok" : "not_found", host: (d.reload.host if ok))
      end
      nil
    end

    def probe_allowed?(tenant, mode)
      return false if Probe.subnet.blank?
      return true if mode == "manual"

      today = Time.current.in_time_zone(Notifications.zone(tenant)).to_date.iso8601
      tenant.reload
      return false if tenant.settings.to_h.dig(SETTINGS_KEY, "probed_on") == today

      tenant.update!(settings: tenant.settings.to_h.merge(SETTINGS_KEY => tenant.settings.to_h[SETTINGS_KEY].to_h.merge("probed_on" => today)))
      true
    end

    def probe(_tenant, devices, user: nil, manual: false)
      Probe.scan(devices).filter_map do |device, hit|
        device if promote!(device, host: hit[:host], version: hit[:version], source: "probe", dps: hit[:dps], user: user, manual: manual)
      end
    end
  end
end
