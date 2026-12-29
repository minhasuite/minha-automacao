module Diagnostics
  # Regras do diagnóstico (registro em `Diagnostics::RULES`). Cada uma diz se
  # vale para o sujeito, o motivo provável, a severidade e os reparos.
  module Rules
    # Conta/coordenador/servidor da integração com erro e vários aparelhos dela
    # sem sinal juntos: um achado na integração, no lugar de um por aparelho.
    class IntegrationDown < Rule
      describe key: "integration_down", label: "Integração fora", subject: :integration, severity: "error", icon: "link",
               description: "A conta, o coordenador ou o servidor da integração está com erro e os aparelhos dela caíram juntos."
      texts "pt-BR" => { reason: "Os aparelhos caíram juntos: o problema é a integração (login vencido, coordenador ou servidor fora), não cada aparelho.",
                         detail: "%{n} aparelho(s) sem sinal · %{error}" },
            en: { label: "Integration down", description: "The integration's account, coordinator or server is failing and its devices dropped together.",
                  reason: "The devices dropped together: the problem is the integration (expired login, coordinator or server down), not each device.",
                  detail: "%{n} device(s) offline · %{error}" },
            es: { label: "Integración caída", description: "La cuenta, el coordinador o el servidor de la integración tiene error y sus dispositivos cayeron juntos.",
                  reason: "Los dispositivos cayeron juntos: el problema es la integración (sesión vencida, coordinador o servidor caído), no cada dispositivo.",
                  detail: "%{n} dispositivo(s) sin señal · %{error}" }

      def self.applies?(integration, ctx) = ctx.integration_down?(integration)
      def self.fixes(_integration, _ctx) = %w[reconfigure scan]

      def self.finding(integration, ctx)
        n = ctx.active_devices.count { |d| d.integration_id == integration.id && ctx.offline?(d) }
        super(integration, ctx, detail: text(:detail, n: n, error: integration.last_error.to_s.truncate(120)).delete_suffix(" · "), since: integration.last_ok_at)
      end
    end

    # Hub (Tuya, Zigbee atrás de gateway) fora: os filhos caem juntos.
    class HubDown < Rule
      describe key: "hub_down", label: "Hub fora", severity: "error", icon: "status-offline",
               description: "O hub/gateway está sem sinal e os aparelhos ligados a ele caíram junto."
      texts "pt-BR" => { reason: "O hub está sem sinal: os aparelhos atrás dele caem junto. Confira energia e rede do hub antes de mexer nos outros.",
                         detail: "%{n} aparelho(s) dependem dele: %{names}" },
            en: { label: "Hub down", description: "The hub/gateway is offline and the devices behind it dropped too.",
                  reason: "The hub is offline: the devices behind it drop too. Check the hub's power and network before touching the others.",
                  detail: "%{n} device(s) depend on it: %{names}" },
            es: { label: "Hub caído", description: "El hub/gateway está sin señal y los dispositivos detrás de él cayeron también.",
                  reason: "El hub está sin señal: los dispositivos detrás de él caen también. Revisa energía y red del hub antes de tocar los demás.",
                  detail: "%{n} dispositivo(s) dependen de él: %{names}" }

      def self.applies?(device, ctx)
        ctx.offline?(device) && ctx.children(device).count { |c| ctx.offline?(c) } >= ctx.config.fetch("hub_min_children")
      end

      def self.fixes(_device, _ctx) = %w[reconnect scan replace]

      def self.finding(device, ctx)
        kids = ctx.children(device)
        super(device, ctx, detail: text(:detail, n: kids.size, names: kids.first(5).map(&:name).join(", ")), since: ctx.offline_since(device))
      end
    end

    # Sem sinal (aparelho queimado, sem energia, fora do Wi-Fi ou IP trocado).
    class Offline < Rule
      describe key: "offline", label: "Sem sinal", icon: "status-offline",
               description: "O aparelho não responde há mais tempo que o limite do local."
      texts "pt-BR" => { reason: "Sem energia, fora do Wi-Fi ou queimado.",
                         reason_cloud: "A nuvem ainda vê o aparelho, mas a rede local não: o IP mudou ou ele saiu do Wi-Fi da casa.", detail_local: "Último contato local %{ago}", cloud: "pela nuvem %{ago}",
                         reason_lan: "Sem energia, fora da rede ou o IP mudou (DHCP): reconecte ou varra a conta para achar o IP novo.",
                         reason_long: "Sem sinal há dias: provavelmente queimado ou desligado de vez. Troque e use \"Substituir aparelho\".",
                         detail: "Último contato %{ago}", never: "Nunca respondeu" },
            en: { label: "Offline", description: "The device hasn't answered for longer than the site's limit.",
                  reason: "No power, off the Wi-Fi or burned out.",
                  reason_cloud: "The cloud still sees the device, but the local network doesn't: its IP changed or it left the home Wi-Fi.", detail_local: "Last local contact %{ago}", cloud: "via the cloud %{ago}",
                  reason_lan: "No power, off the network or its IP changed (DHCP): reconnect or scan the account to find the new IP.",
                  reason_long: "Offline for days: probably burned out or unplugged for good. Swap it and use \"Replace device\".",
                  detail: "Last contact %{ago}", never: "Never answered" },
            es: { label: "Sin señal", description: "El dispositivo no responde hace más que el límite del sitio.",
                  reason: "Sin energía, fuera del Wi-Fi o quemado.",
                  reason_cloud: "La nube todavía ve el dispositivo, pero la red local no: cambió la IP o salió del Wi-Fi de la casa.", detail_local: "Último contacto local %{ago}", cloud: "por la nube %{ago}",
                  reason_lan: "Sin energía, fuera de la red o cambió la IP (DHCP): reconecta o escanea la cuenta para hallar la IP nueva.",
                  reason_long: "Sin señal hace días: probablemente quemado o desenchufado. Cámbialo y usa \"Reemplazar dispositivo\".",
                  detail: "Último contacto %{ago}", never: "Nunca respondió" }

      def self.applies?(device, ctx)
        ctx.offline?(device) && !ctx.covered?(device) && !HubDown.applies?(device, ctx) &&
          ctx.offline_since(device) <= ctx.now - ctx.settings["offline_hours"].to_i.hours
      end

      def self.fixes(_device, _ctx) = %w[apply_ip reconnect scan pair edit replace delete_device]

      def self.finding(device, ctx)
        since = ctx.offline_since(device)
        long = since <= ctx.now - ctx.settings["offline_error_days"].to_i.days
        # A nuvem ainda vê = está ligado: vence o "provavelmente queimado"; a gravidade segue o contato local.
        reason = if ctx.cloud_sees?(device) then text(:reason_cloud)
        elsif long then text(:reason_long)
        elsif device.local_address? then text(:reason_lan)
        else text(:reason)
        end
        cloud = text(:cloud, ago: ago(device.cloud_seen_at, ctx.now)) if device.local_address? && device.cloud_seen_at
        local = if device.last_seen_at then text(cloud ? :detail_local : :detail, ago: ago(since, ctx.now))
        else text(:never)
        end
        detail = [ local, cloud, device.last_error.presence&.truncate(120) ].compact.join(" · ")
        super(device, ctx, severity: long ? "error" : "warn", reason: reason, detail: detail, since: since)
      end
    end

    # A conta conhece outro IP para o aparelho local (o roteador trocou por DHCP).
    class IpChanged < Rule
      describe key: "ip_changed", label: "IP mudou", icon: "refresh",
               description: "A varredura da conta mostra um IP diferente do cadastrado."
      texts "pt-BR" => { reason: "O roteador deu outro IP ao aparelho (DHCP). Use o IP novo; para não voltar a acontecer, reserve o IP no roteador.",
                         detail: "Cadastrado %{old} · na conta %{new}", detail_udp: "Cadastrado %{old} · anunciado na rede %{new}" },
            en: { label: "IP changed", description: "The account scan shows an IP different from the registered one.",
                  reason: "The router gave the device another IP (DHCP). Use the new IP; to keep it from happening again, reserve the IP on the router.",
                  detail: "Registered %{old} · in the account %{new}", detail_udp: "Registered %{old} · announced on the network %{new}" },
            es: { label: "La IP cambió", description: "El escaneo de la cuenta muestra una IP distinta de la registrada.",
                  reason: "El router dio otra IP al dispositivo (DHCP). Usa la IP nueva; para que no vuelva a pasar, reserva la IP en el router.",
                  detail: "Registrada %{old} · en la cuenta %{new}", detail_udp: "Registrada %{old} · anunciada en la red %{new}" }

      def self.applies?(device, _ctx) = device.removed_at.nil? && Fixes::ApplyIp.new_host(device).present?
      def self.fixes(_device, _ctx) = %w[apply_ip reconnect scan]

      def self.finding(device, ctx)
        host, source = Fixes::ApplyIp.candidate(device)
        super(device, ctx, detail: text(source == "udp" ? :detail_udp : :detail, old: device.address.to_h["host"], new: host))
      end
    end

    class RemovedFromAccount < Rule
      describe key: "removed", label: "Removido da conta", icon: "trash",
               description: "O aparelho sumiu da conta da nuvem, mas o cadastro continua aqui."
      texts "pt-BR" => { reason: "Saiu da conta da nuvem (removido no app do fabricante ou trocado). Se foi trocado, passe os pontos com \"Substituir aparelho\"; se não existe mais, apague o cadastro.",
                         detail: "Removido %{ago}" },
            en: { label: "Removed from the account", description: "The device left the cloud account, but its record is still here.",
                  reason: "It left the cloud account (removed in the maker's app or swapped). If it was swapped, move the points with \"Replace device\"; if it's gone, delete the record.",
                  detail: "Removed %{ago}" },
            es: { label: "Quitado de la cuenta", description: "El dispositivo salió de la cuenta en la nube, pero el registro sigue aquí.",
                  reason: "Salió de la cuenta en la nube (quitado en la app del fabricante o cambiado). Si se cambió, pasa los puntos con \"Reemplazar dispositivo\"; si ya no existe, borra el registro.",
                  detail: "Quitado %{ago}" }

      def self.applies?(device, _ctx) = device.removed_at.present?
      def self.fixes(_device, _ctx) = %w[replace scan delete_device]
      def self.finding(device, ctx) = super(device, ctx, detail: text(:detail, ago: ago(device.removed_at, ctx.now)), since: device.removed_at)
    end

    class NoPoints < Rule
      describe key: "no_points", label: "Sem pontos", icon: "chip",
               description: "Aparelho cadastrado sem nenhum ponto: não aparece em painel nem automação."
      texts "pt-BR" => { reason: "O cadastro ficou sem pontos (adoção incompleta, mapa de dados que não conhece o modelo ou cadastro à mão). Varra a conta de novo ou apague o cadastro." },
            en: { label: "No points", description: "Device registered without any point: it shows up in no dashboard or automation.",
                  reason: "The record has no points (incomplete adoption, a data map that doesn't know the model, or a manual record). Scan the account again or delete the record." },
            es: { label: "Sin puntos", description: "Dispositivo registrado sin ningún punto: no aparece en paneles ni automatizaciones.",
                  reason: "El registro quedó sin puntos (adopción incompleta, mapa de datos que no conoce el modelo o registro manual). Escanea la cuenta de nuevo o borra el registro." }

      def self.applies?(device, ctx)
        device.removed_at.nil? && ctx.points_of(device).empty? && device.created_at <= ctx.now - ctx.config.fetch("no_points_grace_hours").hours
      end

      def self.fixes(_device, _ctx) = %w[scan edit delete_device]
    end

    # Ar-condicionado IR da Tuya (issues#402) sem o projeto Tuya IoT, ou com o
    # projeto recusado pela Tuya: o ar não comanda nem lê. O reparo só leva à
    # integração (o formulário do Access ID/Secret); nada é comandado.
    class IrAcCredential < Rule
      describe key: "ir_ac_credential", label: "Ar IR sem projeto Tuya IoT", icon: "key",
               description: "O ar-condicionado infravermelho da Tuya precisa do projeto Tuya IoT (Access ID e Secret) na integração."
      texts "pt-BR" => { reason: "Para comandar e ler este ar, crie um projeto no Tuya IoT Platform (iot.tuya.com), ligue a ele a conta Smart Life e preencha o Access ID e o Access Secret na integração Tuya.",
                         reason_denied: "A Tuya recusou o projeto Tuya IoT da integração. Confira o Access ID, o Access Secret, a região e se a conta Smart Life está ligada ao projeto." },
            en: { label: "IR air conditioner without a Tuya IoT project", description: "Tuya's infrared air conditioner needs the Tuya IoT project (Access ID and Secret) on the integration.",
                  reason: "To control and read this air conditioner, create a project on the Tuya IoT Platform (iot.tuya.com), link the Smart Life account to it and fill in the Access ID and Access Secret on the Tuya integration.",
                  reason_denied: "Tuya refused the integration's Tuya IoT project. Check the Access ID, the Access Secret, the region and whether the Smart Life account is linked to the project." },
            es: { label: "Aire IR sin proyecto Tuya IoT", description: "El aire acondicionado infrarrojo de Tuya necesita el proyecto Tuya IoT (Access ID y Secret) en la integración.",
                  reason: "Para controlar y leer este aire, crea un proyecto en Tuya IoT Platform (iot.tuya.com), vincula la cuenta Smart Life y completa el Access ID y el Access Secret en la integración Tuya.",
                  reason_denied: "Tuya rechazó el proyecto Tuya IoT de la integración. Revisa el Access ID, el Access Secret, la región y si la cuenta Smart Life está vinculada al proyecto." }

      def self.applies?(device, ctx)
        device.removed_at.nil? && !IrClimate.local?(device) && ctx.points_of(device).any? { |p| Tuya::IrAc.ir?(p) } &&
          (!Tuya::OpenApi.configured?(device.integration) || Tuya::OpenApi.denied?(device.integration))
      end

      def self.fixes(_device, _ctx) = %w[reconfigure]

      def self.finding(device, ctx)
        Tuya::OpenApi.configured?(device.integration) ? super(device, ctx, reason: text(:reason_denied)) : super
      end
    end

    # Dois cadastros do mesmo aparelho (mesmo external_id ou mesmo endereço).
    # O achado fica no mais novo: em geral é ele que sobra.
    class Duplicate < Rule
      describe key: "duplicate", label: "Duplicado", icon: "duplicate",
               description: "Dois cadastros apontam para o mesmo aparelho (mesmo identificador ou mesmo endereço)."
      texts "pt-BR" => { reason: "Dois cadastros do mesmo aparelho brigam pela conexão e confundem painel e automação. Passe os pontos para o que fica (\"Substituir aparelho\") ou apague o que sobra.",
                         detail: "Igual a: %{names}" },
            en: { label: "Duplicate", description: "Two records point to the same device (same identifier or same address).",
                  reason: "Two records of the same device fight over the connection and confuse dashboards and automations. Move the points to the one that stays (\"Replace device\") or delete the extra one.",
                  detail: "Same as: %{names}" },
            es: { label: "Duplicado", description: "Dos registros apuntan al mismo dispositivo (mismo identificador o misma dirección).",
                  reason: "Dos registros del mismo dispositivo pelean por la conexión y confunden paneles y automatizaciones. Pasa los puntos al que queda (\"Reemplazar dispositivo\") o borra el sobrante.",
                  detail: "Igual a: %{names}" }

      def self.applies?(device, ctx)
        others = ctx.duplicates_of(device)
        others.any? && others.all? { |o| ([ o.created_at, o.id ] <=> [ device.created_at, device.id ]).negative? }
      end

      def self.fixes(_device, _ctx) = %w[replace delete_device]
      def self.finding(device, ctx) = super(device, ctx, detail: text(:detail, names: ctx.duplicates_of(device).map(&:name).join(", ")))
    end

    # Câmera (driver go2rtc) sem fonte de vídeo: falta IP, caminho RTSP ou a senha.
    class CameraNoStream < Rule
      describe key: "camera_no_stream", label: "Câmera sem vídeo", icon: "video-camera",
               description: "Câmera sem endereço RTSP/ONVIF utilizável: o vídeo não sobe."
      texts "pt-BR" => { reason: "Falta o IP, o caminho RTSP ou a senha da câmera: o go2rtc não tem de onde puxar o vídeo. Confira o cadastro ou reconfigure a câmera (RTSP ou ONVIF).",
                         detail: "%{n} canal(is) sem fonte" },
            en: { label: "Camera without video", description: "Camera with no usable RTSP/ONVIF address: the video doesn't come up.",
                  reason: "The camera's IP, RTSP path or password is missing: go2rtc has nowhere to pull the video from. Check the record or reconfigure the camera (RTSP or ONVIF).",
                  detail: "%{n} channel(s) without a source" },
            es: { label: "Cámara sin video", description: "Cámara sin dirección RTSP/ONVIF utilizable: el video no sube.",
                  reason: "Falta la IP, la ruta RTSP o la contraseña de la cámara: go2rtc no tiene de dónde tomar el video. Revisa el registro o reconfigura la cámara (RTSP u ONVIF).",
                  detail: "%{n} canal(es) sin fuente" }

      def self.streams(device, ctx) = ctx.points_of(device).select { |p| p.capability == "stream" && !p.address.to_h["on_demand"] }

      def self.missing(device, ctx) = streams(device, ctx).select { |p| Drivers::Go2rtc.source(p).nil? }

      def self.applies?(device, ctx)
        device.removed_at.nil? && device.driver == "go2rtc" && (streams(device, ctx).empty? || missing(device, ctx).any?)
      end

      def self.fixes(_device, _ctx) = %w[edit reconfigure replace]
      def self.finding(device, ctx) = super(device, ctx, detail: text(:detail, n: [ missing(device, ctx).size, 1 ].max))
    end

    class NoArea < Rule
      describe key: "no_area", label: "Sem área", severity: "info", icon: "home",
               description: "Aparelho sem área: fica de fora das visões por cômodo e da voz por cômodo."
      texts "pt-BR" => { reason: "Sem área, o aparelho não aparece nas visões por cômodo nem responde a \"apague a luz da sala\"." },
            en: { label: "No area", description: "Device without an area: left out of the per-room views and per-room voice.",
                  reason: "Without an area, the device doesn't show in the per-room views nor answer \"turn off the living room light\"." },
            es: { label: "Sin área", description: "Dispositivo sin área: queda fuera de las vistas por ambiente y de la voz por ambiente.",
                  reason: "Sin área, el dispositivo no aparece en las vistas por ambiente ni responde a \"apaga la luz de la sala\"." }

      # Aparelho de serviço ou de conta (o plugin da integração diz `roomless?`: clima, agenda,
      # servidor, speedtest, celular, Echo pela conta) não tem cômodo de propósito.
      def self.applies?(device, ctx)
        device.removed_at.nil? && device.area_id.nil? && !device.integration&.plugin&.roomless? &&
          ctx.points_of(device).any? && ctx.points_of(device).none?(&:area_id)
      end

      def self.fixes(_device, _ctx) = %w[set_area]
    end

    # Canal de interruptor multicanal com o nome de fábrica ("Interruptor 3"): o painel, a voz, a
    # Alexa e a ponte Matter recebem esse nome. Nome de fábrica = `Point.default_channel_name?`
    # (não o `generic_name?`, que pega "Sala 3", o próprio nome sugerido).
    class ChannelNoName < Rule
      describe key: "channel_no_name", label: "Canal sem nome", subject: :point, severity: "info", icon: "pencil",
               description: "Canal de interruptor com o nome de fábrica: o painel, a voz e a Alexa não sabem o que ele acende."
      texts "pt-BR" => { reason: "Com o nome de fábrica, a Alexa e a voz não sabem o que este botão acende. Dê um nome, como \"Lustre da sala\".",
                         detail: "Canal %{n} de %{device}" },
            en: { label: "Unnamed channel", description: "Switch channel with its factory name: the dashboard, voice and Alexa don't know what it turns on.",
                  reason: "With the factory name, Alexa and voice don't know what this button turns on. Give it a name, like \"Living room chandelier\".",
                  detail: "Channel %{n} of %{device}" },
            es: { label: "Canal sin nombre", description: "Canal de interruptor con el nombre de fábrica: el panel, la voz y Alexa no saben qué enciende.",
                  reason: "Con el nombre de fábrica, Alexa y la voz no saben qué enciende este botón. Ponle un nombre, como \"Lámpara de la sala\".",
                  detail: "Canal %{n} de %{device}" }

      def self.applies?(point, ctx)
        point.default_channel_name? && Points::ChannelName.channels(ctx.points_of(point.device)).include?(point)
      end

      def self.fixes(_point, _ctx) = %w[name_point]

      def self.finding(point, ctx)
        list = Points::ChannelName.channels(ctx.points_of(point.device))
        n = Points::ChannelName.number(point.name, point.address, list.index(point))
        super(point, ctx, detail: text(:detail, n: n, device: point.device.name))
      end
    end

    # Bateria baixa: ponto de bateria (device_class battery ou o `battery_point_id`).
    class BatteryLow < Rule
      describe key: "battery_low", label: "Bateria baixa", subject: :point, icon: "battery", notify: true,
               description: "A bateria do sensor está abaixo do limite do local."
      texts "pt-BR" => { reason: "Troque a bateria logo: com pouca carga o sensor começa a falhar e some de vez.", detail: "Bateria em %{v}% (limite %{min}%)" },
            en: { label: "Low battery", description: "The sensor's battery is below the site's limit.",
                  reason: "Replace the battery soon: low on charge, the sensor starts failing and then drops for good.", detail: "Battery at %{v}% (limit %{min}%)" },
            es: { label: "Batería baja", description: "La batería del sensor está debajo del límite del sitio.",
                  reason: "Cambia la batería pronto: con poca carga el sensor empieza a fallar y luego se cae del todo.", detail: "Batería en %{v}% (límite %{min}%)" }

      def self.battery?(point) = point.device_class == "battery" || point.device&.battery_point_id == point.id
      def self.level(point) = point.value.is_a?(Numeric) ? point.value.to_f : Float(point.value.to_s, exception: false)

      def self.applies?(point, ctx)
        battery?(point) && point.quality != "unavailable" && (v = level(point)) && v <= ctx.settings["battery_low_pct"].to_f
      end

      def self.finding(point, ctx)
        v = level(point)
        super(point, ctx, severity: v <= ctx.settings["battery_critical_pct"].to_f ? "error" : "warn",
                          detail: text(:detail, v: num(v), min: ctx.settings["battery_low_pct"]), since: point.changed_at)
      end
    end

    # Medida em 0 há horas (umidade do solo 0% = sensor fora da terra).
    class ZeroReading < Rule
      describe key: "zero_reading", label: "Leitura zerada", subject: :point, icon: "beaker",
               description: "A medida está em zero há horas, o que não é plausível para a classe do sensor."
      texts "pt-BR" => { reason: "Zero há horas não é plausível: sensor desconectado, fora do lugar ou com defeito.",
                         "reason.moisture" => "Umidade do solo em 0% há horas: o sensor provavelmente está fora da terra ou desconectado.",
                         "reason.humidity" => "Umidade em 0% há horas: o sensor está com defeito ou desconectado.",
                         detail: "Em %{v}%{unit} %{ago}" },
            en: { label: "Zeroed reading", description: "The measurement has been at zero for hours, which isn't plausible for the sensor's class.",
                  reason: "Zero for hours isn't plausible: sensor disconnected, out of place or faulty.",
                  "reason.moisture" => "Soil moisture at 0% for hours: the sensor is probably out of the soil or disconnected.",
                  "reason.humidity" => "Humidity at 0% for hours: the sensor is faulty or disconnected.",
                  detail: "At %{v}%{unit} since %{ago}" },
            es: { label: "Lectura en cero", description: "La medida está en cero hace horas, lo que no es plausible para la clase del sensor.",
                  reason: "Cero por horas no es plausible: sensor desconectado, fuera de lugar o con falla.",
                  "reason.moisture" => "Humedad del suelo en 0% hace horas: el sensor probablemente está fuera de la tierra o desconectado.",
                  "reason.humidity" => "Humedad en 0% hace horas: el sensor tiene falla o está desconectado.",
                  detail: "En %{v}%{unit} %{ago}" }

      def self.applies?(point, ctx)
        hours = ctx.sensor(point)["zero_hours"] or return false
        point.capability == "measure" && point.quality == "good" && point.value.is_a?(Numeric) && point.value.to_f <= 0 &&
          point.changed_at.present? && point.changed_at <= ctx.now - hours.to_f.hours
      end

      def self.fixes(_point, _ctx) = %w[reconnect]

      def self.finding(point, ctx)
        super(point, ctx, reason: text("reason.#{point.device_class}", default: text(:reason)), since: point.changed_at,
                          detail: text(:detail, v: num(point.value), unit: point.unit.to_s, ago: ago(point.changed_at, ctx.now)))
      end
    end

    # Valor parado há muito com o aparelho respondendo (sensor travado).
    class ValueStuck < Rule
      describe key: "value_stuck", label: "Valor parado", subject: :point, icon: "clock",
               description: "A medida não muda há muito tempo, mesmo com o aparelho respondendo."
      texts "pt-BR" => { reason: "O aparelho responde, mas o valor não muda: sensor travado, fora do lugar ou com o firmware preso. Reconectar força uma leitura.",
                         detail: "%{v}%{unit} sem mudar %{ago}" },
            en: { label: "Stuck value", description: "The measurement hasn't changed in a long time, even with the device answering.",
                  reason: "The device answers, but the value doesn't change: sensor stuck, out of place or with frozen firmware. Reconnecting forces a reading.",
                  detail: "%{v}%{unit} unchanged since %{ago}" },
            es: { label: "Valor detenido", description: "La medida no cambia hace mucho, aunque el dispositivo responde.",
                  reason: "El dispositivo responde, pero el valor no cambia: sensor trabado, fuera de lugar o con el firmware colgado. Reconectar fuerza una lectura.",
                  detail: "%{v}%{unit} sin cambiar %{ago}" }

      def self.applies?(point, ctx)
        hours = ctx.sensor(point)["stuck_hours"] or return false
        return false unless point.capability == "measure" && point.quality == "good" && point.changed_at && point.device.status == "online"
        return false if ZeroReading.applies?(point, ctx) # zerado tem motivo próprio

        point.changed_at <= ctx.now - hours.to_f.hours
      end

      def self.fixes(_point, _ctx) = %w[reconnect]

      def self.finding(point, ctx)
        super(point, ctx, since: point.changed_at, detail: text(:detail, v: point.value.is_a?(Numeric) ? num(point.value) : point.value.to_s,
                                                                        unit: point.unit.to_s, ago: ago(point.changed_at, ctx.now)))
      end
    end

    # Pulo absurdo entre duas leituras seguidas (interferência, sensor solto, bateria fraca).
    class ValueJump < Rule
      describe key: "value_jump", label: "Pulo absurdo", subject: :point, icon: "trending-up",
               description: "Duas leituras seguidas com diferença maior que o plausível para a classe do sensor."
      texts "pt-BR" => { reason: "Mudança grande demais em pouco tempo: mau contato, sensor solto, bateria fraca ou interferência. Automação que usa este valor pode disparar à toa.",
                         detail: "De %{from} para %{to}%{unit} em %{min} min" },
            en: { label: "Absurd jump", description: "Two consecutive readings with a gap bigger than plausible for the sensor's class.",
                  reason: "Too big a change in too little time: bad contact, loose sensor, weak battery or interference. Automations using this value may fire for nothing.",
                  detail: "From %{from} to %{to}%{unit} in %{min} min" },
            es: { label: "Salto absurdo", description: "Dos lecturas seguidas con una diferencia mayor que la plausible para la clase del sensor.",
                  reason: "Cambio demasiado grande en poco tiempo: mal contacto, sensor suelto, batería débil o interferencia. Las automatizaciones que usan este valor pueden dispararse sin motivo.",
                  detail: "De %{from} a %{to}%{unit} en %{min} min" }

      def self.applies?(point, ctx) = ctx.jumps.key?(point.id)
      def self.fixes(_point, _ctx) = %w[reconnect]

      def self.finding(point, ctx)
        j = ctx.jumps.fetch(point.id)
        super(point, ctx, since: j[:at], detail: text(:detail, from: num(j[:from]), to: num(j[:to]), unit: point.unit.to_s, min: j[:minutes]))
      end
    end

    # Aparelho que reiniciou sozinho várias vezes na janela: o tempo ligado voltou a zero
    # (Diagnostics::Drops.reboots). Vem antes de "Cai e volta": o reinício explica a queda.
    class Rebooted < Rule
      describe key: "rebooted", label: "Reiniciou", icon: "refresh", notify: true, notify_setting: "unstable_notify",
               description: "O tempo ligado do aparelho voltou a zero várias vezes na janela do local."
      texts "pt-BR" => { reason: "Reiniciou sozinho várias vezes: watchdog (travou e se reiniciou), superaquecimento ou falta de energia. Confira a ventilação, a fonte e o nobreak.",
                         detail: "Reiniciou %{n} vezes %{window} · última %{ago}", window: "em %{d} dias", window_one: "em 1 dia",
                         log_note: "último reinício no log do DVR: %{reason} em %{at}", log_last: "última: %{reason} às %{time}",
                         log_reason: "Reiniciou %{n} vezes %{window}: %{causes}.", log_reason_one: "Reiniciou 1 vez %{window}: %{causes}.",
                         cause_count: "%{n} por %{cause}", ups_tip: "Um nobreak mantém o aparelho ligado quando a energia cai.",
                         log_detail: "no log: %{list}", detail_last: "Última %{ago}", log_entry: "%{at} %{cause}", log_entry_text: "%{at} %{cause} (%{text})",
                         causes: { power: "falta de energia", firmware: "atualização", manual: "reinício manual", watchdog: "travamento (watchdog)",
                                   crash: "falha do sistema", unclean: "desligamento sem aviso", unknown: "motivo desconhecido" } },
            en: { label: "Rebooted", description: "The device's uptime went back to zero several times within the site's window.",
                  reason: "It restarted on its own several times: watchdog (it froze and rebooted), overheating or power loss. Check the ventilation, the power supply and the UPS.",
                  detail: "Rebooted %{n} times %{window} · last %{ago}", window: "in %{d} days", window_one: "in 1 day",
                  log_note: "last restart in the DVR log: %{reason} on %{at}", log_last: "last: %{reason} at %{time}",
                  log_reason: "Rebooted %{n} times %{window}: %{causes}.", log_reason_one: "Rebooted once %{window}: %{causes}.",
                  cause_count: "%{n} due to %{cause}", ups_tip: "A UPS keeps the device on when the power goes out.",
                  log_detail: "in the log: %{list}", detail_last: "Last %{ago}", log_entry: "%{at} %{cause}", log_entry_text: "%{at} %{cause} (%{text})",
                  causes: { power: "power loss", firmware: "update", manual: "manual restart", watchdog: "freeze (watchdog)",
                            crash: "system failure", unclean: "shutdown without warning", unknown: "unknown reason" } },
            es: { label: "Se reinició", description: "El tiempo encendido del dispositivo volvió a cero varias veces en la ventana del sitio.",
                  reason: "Se reinició solo varias veces: watchdog (se colgó y se reinició), sobrecalentamiento o falta de energía. Revisa la ventilación, la fuente y el UPS.",
                  detail: "Se reinició %{n} veces %{window} · última %{ago}", window: "en %{d} días", window_one: "en 1 día",
                  log_note: "último reinicio en el log del DVR: %{reason} el %{at}", log_last: "última: %{reason} a las %{time}",
                  log_reason: "Se reinició %{n} veces %{window}: %{causes}.", log_reason_one: "Se reinició 1 vez %{window}: %{causes}.",
                  cause_count: "%{n} por %{cause}", ups_tip: "Un UPS mantiene el dispositivo encendido cuando se corta la energía.",
                  log_detail: "en el log: %{list}", detail_last: "Última %{ago}", log_entry: "%{at} %{cause}", log_entry_text: "%{at} %{cause} (%{text})",
                  causes: { power: "falta de energía", firmware: "actualización", manual: "reinicio manual", watchdog: "bloqueo (watchdog)",
                            crash: "falla del sistema", unclean: "apagado sin aviso", unknown: "motivo desconocido" } }

      def self.times(device, ctx) = ctx.reboots[device.id].to_a

      # Fora: removido, sem sinal agora (fica com "Sem sinal") e coberto por hub ou integração fora.
      def self.eligible?(device, ctx) = device.removed_at.nil? && !ctx.offline?(device) && !ctx.covered?(device)

      def self.limit(ctx) = [ ctx.settings["unstable_drops"].to_i, 1 ].max

      def self.applies?(device, ctx) = eligible?(device, ctx) && times(device, ctx).size >= limit(ctx)
      def self.fixes(_device, _ctx) = %w[reconnect edit]

      def self.finding(device, ctx)
        list = times(device, ctx)
        days = ctx.settings["unstable_days"].to_i
        window = days == 1 ? text(:window_one) : text(:window, d: days)
        entries = log_entries(device, ctx)
        # Com o log, a contagem já está no motivo: o detalhe fica com a última e as entradas.
        base = entries.any? ? text(:detail_last, ago: ago(list.last, ctx.now)) : text(:detail, n: list.size, window: window, ago: ago(list.last, ctx.now))
        detail = [ base, entries_detail(entries, ctx), log_note(device) ].compact.join(" · ")
        reason = entries.any? ? log_reason(list.size, window, entries) : text(:reason)
        super(device, ctx, severity: list.size >= limit(ctx) * 2 ? "error" : "warn", since: list.first, detail: detail, reason: reason)
      end

      # issues#149: reinícios do log do fabricante na janela (Plugin.reboot_log pelo cache, Diagnostics::Context).
      # O log explica, não conta: a contagem segue a do tempo ligado (Drops).
      def self.log_entries(device, ctx) = ctx.reboot_log(device)

      LOG_DETAIL_MAX = 5

      # "Reiniciou 3 vezes em 7 dias: 2 por falta de energia, 1 por atualização." (+ nobreak se foi energia).
      def self.log_reason(n, window, entries)
        counts = entries.map { |e| e[:cause] }.tally.sort_by { |c, k| [ -k, Integrations::REBOOT_CAUSES.index(c).to_i ] }
        causes = counts.map { |c, k| text(:cause_count, n: k, cause: cause_label(c)) }.join(", ")
        out = n == 1 ? text(:log_reason_one, window: window, causes: causes) : text(:log_reason, n: n, window: window, causes: causes)
        counts.any? { |c, _| %w[power unclean].include?(c) } ? "#{out} #{text(:ups_tip)}" : out
      end

      def self.cause_label(cause) = text("causes.#{Integrations::REBOOT_CAUSES.include?(cause) ? cause : 'unknown'}")

      # "no log: 06/12 10:00 atualização; 05/12 03:12 motivo desconhecido (linha)": até 5, a mais nova primeiro.
      # O texto original pode ter IP e MAC: a tela, a API e o aviso passam tudo por Sensitive.scrub.
      def self.entries_detail(entries, ctx)
        return nil if entries.empty?

        list = entries.first(LOG_DETAIL_MAX).map do |e|
          at = I18n.l(e[:at].in_time_zone(ctx.zone), format: "%d/%m %H:%M")
          if e[:cause] == "unknown" && e[:text].present?
            text(:log_entry_text, at: at, cause: cause_label(e[:cause]), text: e[:text])
          else
            text(:log_entry, at: at, cause: cause_label(e[:cause]))
          end
        end
        text(:log_detail, list: list.join("; "))
      end

      # DVR com o log lido (DvrLogs, issues#148): o último motivo guardado, no achado da Saúde.
      def self.log_note(device)
        r = DvrLogs.supported?(device) && DvrLogs.last(device) or return nil
        text(:log_note, reason: DvrLogs.reason_label(r).downcase, at: I18n.l(r["at"], format: :short))
      end

      # Aviso (Diagnostics.notify!): no lugar do último guardado, o motivo da leitura feita agora, esperada por no
      # máximo DvrLogs::WAIT s; sem conta, com falha ou demora, o detalhe sai igual ao da Saúde sem o motivo.
      def self.notice_detail(finding, now)
        note = log_note(finding.device)
        base = note ? finding.detail.to_s.delete_suffix(" · #{note}") : finding.detail
        r = DvrLogs.await(finding.device, since: finding.since, now: now) or return base
        time = r["at"].to_date == now.in_time_zone(r["at"].time_zone).to_date ? I18n.l(r["at"], format: "%H:%M") : I18n.l(r["at"], format: "%d/%m %H:%M")
        [ base, text(:log_last, reason: DvrLogs.reason_label(r).downcase, time: time) ].compact.join(" · ")
      end
    end

    # Aparelho que caiu e voltou várias vezes na janela (Diagnostics::Drops.drops: sem as quedas curtas
    # e sem os minutos em que vários aparelhos caíram juntos).
    class Unstable < Rebooted
      describe key: "unstable", label: "Cai e volta", icon: "status-offline", notify: true, notify_setting: "unstable_notify",
               description: "O aparelho caiu e voltou várias vezes na janela do local."
      texts "pt-BR" => { reason: "Caiu e voltou várias vezes: energia instável, rede (Wi-Fi fraco, cabo, roteador) ou superaquecimento. Confira a tomada, o sinal e a ventilação.",
                         detail: "%{n} quedas %{window} · última %{ago}", window: "em %{d} dias", window_one: "em 1 dia" },
            en: { label: "Drops and comes back", description: "The device dropped and came back several times within the site's window.",
                  reason: "It dropped and came back several times: unstable power, network (weak Wi-Fi, cable, router) or overheating. Check the outlet, the signal and the ventilation.",
                  detail: "%{n} drops %{window} · last %{ago}", window: "in %{d} days", window_one: "in 1 day" },
            es: { label: "Se cae y vuelve", description: "El dispositivo se cayó y volvió varias veces en la ventana del sitio.",
                  reason: "Se cayó y volvió varias veces: energía inestable, red (Wi-Fi débil, cable, router) o sobrecalentamiento. Revisa el enchufe, la señal y la ventilación.",
                  detail: "%{n} caídas %{window} · última %{ago}", window: "en %{d} días", window_one: "en 1 día" }

      def self.times(device, ctx) = ctx.drops[device.id].to_a
      def self.log_entries(_device, _ctx) = []

      # Um achado por aparelho: quem reiniciou fica só com "Reiniciou".
      def self.applies?(device, ctx) = super && !Rebooted.applies?(device, ctx)
    end
  end
end
