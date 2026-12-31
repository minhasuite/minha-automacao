module Integrations
  # Smart Life / Tuya Smart por QR code (como a integração `tuya` do HA):
  # aparelhos da conta, inclusive os Zigbee atrás do hub, com estado, comando
  # pela nuvem e tempo real pelo MQTT (Tuya::CloudListener). O que já está no
  # local pelo LocalTuya é o mesmo aparelho e continua com comando local.
  class TuyaPlugin < Plugin
    describe key: "tuya", title: "Tuya / Smart Life", icon: "light-bulb",
             description: "Aparelhos do app Smart Life, inclusive os Zigbee do hub. Entra pelo QR code, como no Home Assistant; o que também está na rede local continua local."
    texts "pt-BR" => { need_code: "Informe o código de usuário do app.", project_saved: "Projeto Tuya IoT salvo. Sincronizando para ler o ar-condicionado." },
          en: { title: "Tuya / Smart Life", description: "Devices from the Smart Life app, including Zigbee ones on the hub. Signs in with a QR code, just like Home Assistant; anything also on the local network stays local.", need_code: "Enter the app's user code.",
                project_saved: "Tuya IoT project saved. Syncing to read the air conditioner." },
          es: { title: "Tuya / Smart Life", description: "Aparatos de la app Smart Life, incluso los Zigbee del hub. Entra con código QR, como en Home Assistant; lo que también está en la red local sigue siendo local.", need_code: "Ingresa el código de usuario de la app.",
                project_saved: "Proyecto Tuya IoT guardado. Sincronizando para leer el aire acondicionado." }

    def self.setup(site, form)
      code = form[:user_code].to_s.strip
      return outcome(:form, alert: text(:need_code)) if code.blank?

      i = new_integration(site, name: "Smart Life", status: "pending", credentials: { "user_code" => code }.merge(project_secrets(form, {})).to_json)
      i.save!
      outcome(:connect, integration: i)
    end

    # Reconfigurar. Só o projeto Tuya IoT (ar IR, issues#402) mudou e o login
    # por QR continua valendo: grava e volta, sem QR de novo.
    def self.login(integration, form)
      project = project_secrets(form, integration.secrets)
      code = form[:user_code].to_s.strip
      same_login = code.blank? || code == integration.secrets["user_code"]
      if project.any?
        integration.merge_secrets!(project.merge("openapi_token" => nil))
        integration.merge_settings!("openapi_denied" => false)
        if same_login && integration.secrets.dig("token", "refresh_token").present?
          Integrations.start_sync!(integration)
          return outcome(:found, integration: integration, notice: text(:project_saved))
        end
      end
      integration.merge_secrets!("user_code" => code) if code.present?
      outcome(:connect, integration: integration)
    end

    # Access ID, Access Secret e região do projeto Tuya IoT que mudaram (Secret em branco = mantém o guardado).
    def self.project_secrets(form, current)
      given = { "access_id" => form[:access_id].to_s.strip, "access_secret" => form[:access_secret].to_s.strip, "region" => form[:region].to_s.strip }
      given["region"] = nil unless Tuya::OpenApi::REGIONS.key?(given["region"])
      given.compact_blank.reject { |k, v| current[k] == v }
    end

    def self.connect_locals(integration, _params)
      # QR = texto da Tuya; o SVG sai do rqrcode, sem texto de fora.
      token = Tuya::Cloud.qr_code(integration.secrets["user_code"])
      integration.merge_secrets!("qr" => token)
      { qr_svg: RQRCode::QRCode.new(Tuya::Cloud.qr_text(token)).as_svg(module_size: 5, standalone: true, use_path: true, viewbox: true).html_safe } # rubocop:disable Rails/OutputSafety -- SVG do rqrcode, sem texto de fora
    end

    def self.logged_in?(integration)
      s = integration.secrets
      info = s["qr"].presence && Tuya::Cloud.login_result(s["qr"], s["user_code"])
      return false unless info

      integration.merge_secrets!(info.except("username").merge("qr" => nil))
      integration.update!(settings: integration.settings.merge("account" => info["username"].presence || "Smart Life"))
      Integrations.start_sync!(integration)
    end

    def self.inventory(integration) = Tuya::Cloud.new(integration).inventory

    # Lote 9: vídeo da câmera pela nuvem, pedido na hora (ponto `stream` sob demanda).
    def self.stream_url(point) = Tuya::Cloud.new(point.device.integration).stream_url(point.device.external_id)

    # Aparelhos da conta já no local (nuvem ou LocalTuya ligado a ela).
    def self.devices(integration) = integration.devices.where(driver: Tuya::Cloud::DRIVERS, removed_at: nil, disabled: false)

    # Estado da última varredura nos aparelhos; o LocalTuya ligado ganha o
    # código de cada dp (comando sem IP e tempo real pela nuvem).
    def self.refresh(integration)
      by_id = integration.found.index_by { |e| e["id"] }
      devices(integration).includes(:points).find_each do |device|
        e = by_id[device.external_id] or next
        fill_codes(device, e)
        apply(device, e)
      rescue StandardError => ex
        Rails.logger.warn("[tuya] estado de #{device.name}: #{ex.message}")
      end
      refresh_ir(integration)
      go_local(integration)
    end

    # issues#416: depois da varredura e da adoção, os da nuvem com local_key vão para a fila da rede local.
    def self.go_local(integration)
      Tuya::GoLocal.queue_auto(devices(integration).where(driver: "tuya_cloud").to_a)
    rescue StandardError => e
      Rails.logger.warn("[tuya] rede local: #{e.class}: #{e.message}")
    end

    # Ar IR (issues#402): só leitura pela OpenAPI; falha aqui não derruba o resto.
    def self.refresh_ir(integration)
      Tuya::IrAc.refresh(integration, devices(integration).includes(:points).to_a)
    rescue StandardError => e
      Rails.logger.warn("[tuya-ir] leitura: #{e.class}: #{e.message}")
    end

    # {online, state} da nuvem → aparelho (fora do ar = pontos indisponíveis).
    def self.apply(device, info)
      return Drivers::TuyaLocal.unavailable!(device) if info["online"] == false

      Drivers::TuyaCloud.report(device, info["state"].to_h)
    end

    def self.fill_codes(device, e)
      codes = Array(e["points"]).to_h { |p| [ p.dig("address", "dps").to_s, p.dig("address", "code") || p.dig("address", "ir_hub") ] }
      device.points.each do |p|
        key = Tuya::IrAc.ir?(p) ? "ir_hub" : "code" # ar IR: o hub da varredura (trocou de hub ou não tinha)
        code = codes[p.address["dps"].to_s]
        p.update_columns(address: p.address.merge(key => code)) if code && p.address[key] != code
      end
    end
  end
end
