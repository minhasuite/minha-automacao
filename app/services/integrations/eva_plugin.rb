module Integrations
  # Minha Eva (minhasuite/issues#322): a assistente da suíte como canal de aviso. A pessoa gera na Eva (Produtos
  # ligados) um código de 6 caracteres e cola aqui; o código é trocado uma vez por `POST /api/v1/instalacoes` (sem
  # autenticação) pela chave da instalação e pela conta da pessoa, que ficam cifradas nas `credentials` da
  # integração. O código não fica guardado. É um mensageiro (Notifier::Channels::Messenger): o canal
  # `messenger:<id>` aparece sozinho nos avisos e alertas.
  #
  # `send_message` só enfileira o EvaEventJob (ids da integração e do aviso, nunca título nem texto); o job monta o
  # evento (`event`) e chama `POST /api/v1/eventos` com a chave. O que vai: título (até 120), texto (até 500),
  # assunto estável (`kind` do aviso), urgência (alta para alerta e aviso crítico) e o link da tela só quando o
  # endereço público da instalação é `*.minhasuite.com` (túnel da central ou APP_HOST). Sem imagem nem botões.
  # Título e texto nunca vão para log nem para o meulog. Ligar e desligar: só dono ou administrador
  # (`manage_action :admin`). Remover a integração aqui não avisa a Eva. docs/push.md, "Minha Eva".
  #
  # Caixa da Eva (minhasuite/issues#328): alertas abertos e avisos com botões vão como itens pelo EvaInbox
  # (`POST /api/v1/caixa/itens`), com a resolução voltando da casa; ao ligar, o EvaInboxSyncJob manda os abertos.
  class EvaPlugin < Plugin
    DEFAULT_URL = "https://eva.minhasuite.com".freeze
    CODE = /\A[A-Z0-9]{6}\z/
    SUBJECT = /\A[a-z0-9_]+\z/
    PUBLIC_HOST = /\A(?:[a-z0-9-]+\.)+minhasuite\.com\z/
    LINK_MAX = 500 # validates :link, length: { maximum: 500 } do Evento na Eva
    TITLE_MAX = 120
    TEXT_MAX = 500

    # Eva fora (rede, 429, 5xx): o job tenta de novo com espera.
    class Unavailable < Integrations::Error; end

    describe key: "eva", title: "Minha Eva", icon: "sparkles",
             description: "Avisos e alertas da casa na Minha Eva, a assistente da MinhaSuite: chegam na aba Avisos do app dela. Ligue com o código gerado na Eva."
    texts "pt-BR" => { need_code: "Cole o código de 6 caracteres gerado na Minha Eva.", invalid_code: "Código inválido ou vencido. Gere outro na Minha Eva.",
                       unavailable: "Não deu para falar com a Minha Eva. Tente de novo.", ready: "Minha Eva ligada: escolha \"%{name}\" nos avisos e alertas.",
                       revoked: "A Minha Eva recusou a chave (vínculo desligado). Gere um código novo na Eva e use Reconfigurar.",
                       gave_up: "A Minha Eva não respondeu depois de várias tentativas.", refused: "A Minha Eva recusou o aviso (HTTP %{status})." },
          en: { title: "Minha Eva", description: "Home alerts in Minha Eva, the MinhaSuite assistant: they arrive in the Alerts tab of its app. Link it with the code generated in Eva.",
                need_code: "Paste the 6-character code generated in Minha Eva.", invalid_code: "Invalid or expired code. Generate another one in Minha Eva.",
                unavailable: "Couldn't reach Minha Eva. Try again.", ready: "Minha Eva linked: pick \"%{name}\" in your alerts.",
                revoked: "Minha Eva refused the key (link turned off). Generate a new code in Eva and use Reconfigure.",
                gave_up: "Minha Eva didn't answer after several attempts.", refused: "Minha Eva refused the alert (HTTP %{status})." },
          es: { title: "Minha Eva", description: "Avisos y alertas de la casa en Minha Eva, la asistente de MinhaSuite: llegan a la pestaña Avisos de su app. Conéctala con el código generado en Eva.",
                need_code: "Pega el código de 6 caracteres generado en Minha Eva.", invalid_code: "Código no válido o vencido. Genera otro en Minha Eva.",
                unavailable: "No se pudo hablar con Minha Eva. Inténtalo de nuevo.", ready: "Minha Eva conectada: elige \"%{name}\" en los avisos y alertas.",
                revoked: "Minha Eva rechazó la clave (vínculo desactivado). Genera un código nuevo en Eva y usa Reconfigurar.",
                gave_up: "Minha Eva no respondió después de varios intentos.", refused: "Minha Eva rechazó el aviso (HTTP %{status})." }

    class << self
      def base_url = (ENV["MINHA_EVA_URL"].presence || DEFAULT_URL).chomp("/")

      # Ligar e desligar a Eva é do dono ou do administrador (papel "owner" no local), não do técnico.
      def manage_action = :admin

      def roomless? = true
      def custom_sync? = true
      def messenger_capabilities = %i[text link]

      def setup(site, form)
        link!(new_integration(site, name: form[:name].to_s.squish.presence || title, poll_s: 0), form, :form)
      end

      # Reconfigurar = colar um código novo (liga de novo, na mesma ou em outra conta da Eva).
      def login(integration, form) = link!(integration, form, :connect)

      # Não há o que varrer: a situação vem do último envio (401/403 deixa em erro até um código novo).
      def sync!(integration)
        if integration.secrets["chave"].blank? then integration.error!(Integrations.auth(Integrations::Error.new(text(:need_code))))
        elsif integration.auth_error? then integration.update_columns(status: "error")
        else integration.ok!
        end
        { found: 0, fresh: 0, removed: 0, keys: 0 }
      end

      # Só enfileira: o conteúdo do aviso nunca vai nos argumentos do job.
      def send_message(integration, notification) = EvaEventJob.perform_later(integration.id, notification.id)

      # O POST /api/v1/eventos (chamado pelo EvaEventJob). Levanta Unavailable para tentar de novo.
      def deliver!(integration, notification)
        chave = integration.secrets["chave"].to_s
        return integration.error!(Integrations.auth(Integrations::Error.new(text(:revoked)))) if chave.blank?

        res = post("/api/v1/eventos", event(integration, notification), "X-Api-Key" => chave)
        case res.status
        when 200..299 then integration.ok! unless integration.status == "ok"
        when 401, 403 then integration.error!(Integrations.auth(Integrations::Error.new(text(:revoked))))
        when 429, 500..599 then raise Unavailable, "HTTP #{res.status}"
        else integration.error!(text(:refused, status: res.status))
        end
        res.status
      rescue SafeHttp::Error => e
        raise Unavailable, e.message.truncate(120)
      end

      # Corpo do evento (contrato da Eva): sem imagem nem botões.
      def event(integration, n)
        { chave: "ma:#{n.id}", assunto: subject(n), urgencia: urgency(n), titulo: n.title.to_s.squish.truncate(TITLE_MAX),
          texto: (n.body.presence || n.title).to_s.strip.truncate(TEXT_MAX), link: link(n, integration.tenant), conta: integration.secrets["conta"] }.compact
      end

      # Assunto estável: o tipo do aviso (alerta, aviso, automacao...), já no formato da Eva.
      def subject(n)
        s = n.kind.to_s.downcase.gsub(/[^a-z0-9_]+/, "_").gsub(/\A_+|_+\z/, "")
        s.match?(SUBJECT) ? s : "aviso"
      end

      # Alta: alerta (regra de alerta, kind "alerta") ou aviso crítico (data["priority"] = "critical").
      def urgency(n) = n.kind == "alerta" || n.data.to_h["alert_id"].present? || n.critical? ? "alta" : "normal"

      # Link absoluto https da tela, só sob *.minhasuite.com e até 500 caracteres (a Eva recusa outro link); fora disso, sem link.
      def link(n, tenant) = absolute_link(n.open_url, tenant)

      # Caminho da tela ("/alertas") ou URL → link https sob *.minhasuite.com, ou nil (itens da Caixa, EvaInbox).
      def absolute_link(url, tenant)
        return nil if url.blank?

        if url.start_with?("/")
          base = public_base(tenant) or return nil
          url = "#{base}#{url}"
        end
        uri = URI.parse(url)
        url if url.length <= LINK_MAX && uri.scheme == "https" && uri.userinfo.nil? && uri.host.to_s.downcase.match?(PUBLIC_HOST) && uri.port == 443
      rescue URI::InvalidURIError
        nil
      end

      # Endereço público da instalação sob minhasuite.com: APP_HOST ou o túnel (o da central, ma-<nome>.minhasuite.com).
      def public_base(tenant)
        host = ENV["APP_HOST"].to_s.strip.downcase.delete_prefix("https://").delete_suffix("/")
        return "https://#{host}" if host.match?(PUBLIC_HOST)

        remote = tenant ? RemoteAccess.settings(tenant) : {}
        url = remote["url"].to_s.strip.downcase.delete_suffix("/")
        url if remote["enabled"] == true && url.start_with?("https://") && url.delete_prefix("https://").match?(PUBLIC_HOST)
      end

      private

      def link!(integration, form, back)
        code = form[:codigo].to_s.upcase.gsub(/[\s-]/, "")
        return failed(integration, back, :need_code) unless code.match?(CODE)

        res = post("/api/v1/instalacoes", { codigo: code })
        return failed(integration, back, res.status.in?([ 400, 404, 410, 422 ]) ? :invalid_code : :unavailable) unless res.status == 201

        data = (JSON.parse(res.body)["data"] rescue nil) || {} # rubocop:disable Style/RescueModifier
        return failed(integration, back, :unavailable) if data["chave"].blank? || data["conta"].blank?

        integration.settings = integration.settings.merge("user_id" => Current.user&.id, "linked_at" => Time.current.iso8601).compact
        integration.credentials = integration.secrets.merge("chave" => data["chave"].to_s, "conta" => data["conta"].to_s).to_json
        integration.save!
        integration.ok!
        EvaInboxSyncJob.perform_later(integration.id) # os itens abertos vão para a Caixa da Eva (issues#328)
        outcome(:index, integration: integration, notice: text(:ready, name: "#{title}: #{integration.name}"))
      rescue SafeHttp::Error
        failed(integration, back, :unavailable)
      end

      def failed(integration, back, key)
        back == :form ? outcome(:form, alert: text(key)) : outcome(:connect, integration: integration, alert: text(key))
      end

      def post(path, body, headers = {})
        SafeHttp.request("POST", "#{base_url}#{path}", headers: { "Content-Type" => "application/json", "Accept" => "application/json" }.merge(headers),
                                                       body: body.to_json, timeout: 15)
      end
    end
  end
end
