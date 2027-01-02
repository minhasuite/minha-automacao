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
  #
  # Perguntas da Eva (minhasuite/issues#323): na troca do código a instalação manda também quem ela é (`instalacao`:
  # o id estável `Tenant#eva_instalacao_id`, que vira o `conta_id` do vínculo, e o nome) e, quando tem endereço público
  # sob *.minhasuite.com (o do acesso remoto ou o APP_HOST), esse endereço, uma ServiceApiKey só `read` nos locais que
  # quem ligou vê (nome "Minha Eva (perguntas)") e os locais. A Eva chama /api/v1/eva com ela (só leitura;
  # Api::V1::Eva). A chave fica cifrada nas `credentials` para o reenvio diário (`sync_instalacao!`, pelo
  # EvaInboxSyncJob: `PATCH /api/v1/instalacao`), que também levou os vínculos do #322 para o id da instalação. Chave
  # revogada pelo Dono em Configurações → Chaves não volta sozinha: o reenvio vai sem endereço e a Eva para de
  # perguntar. Remover a integração revoga a chave.
  #
  # Comandos pela Eva (minhasuite/issues#330): a mesma chave com `command` (`eva:comandos[ligar]`, `command_scope!`)
  # libera as ferramentas de escrita, que só criam o cartão (Eva::Comandos, EvaItem); a chave refeita mantém o escopo.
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

      # O que a instalação manda à Eva além do código (e no reenvio): quem ela é e, com endereço público e algum local
      # visível a quem ligou, o endereço, a chave de leitura e os locais. Sem endereço, só avisos (a Eva não pergunta).
      def installation(integration, user, fresh: false)
        tenant = integration.tenant || user&.tenant
        data = { instalacao: { id: tenant.eva_instalacao_id, nome: tenant.name.to_s.truncate(80) } }
        base = public_base(tenant)
        sites = user ? Site.visible_to(user).where(tenant_id: tenant.id).order(:name).to_a : []
        plain = base && sites.any? ? read_key!(integration, user, sites, fresh) : nil
        return data unless plain

        data.merge(endereco: base, chave: plain, locais: sites.map { |s| { id: s.id.to_s, nome: s.name.to_s } })
      end

      # Reenvio diário (EvaInboxSyncJob): `PATCH /api/v1/instalacao` com a chave da instalação. A Eva troca a conta do
      # vínculo pelo id da instalação (vínculos do #322) e grava endereço, chave e locais (ou apaga, se vierem sem).
      # Guarda a conta que voltar. Nunca derruba quem chamou.
      def sync_installation!(integration, user)
        chave = integration.secrets["chave"].to_s
        return if chave.blank? || integration.auth_error?

        res = SafeHttp.request("PATCH", "#{base_url}/api/v1/instalacao", body: installation(integration, user).to_json, timeout: 15,
                                                                         headers: { "Content-Type" => "application/json", "Accept" => "application/json", "X-Api-Key" => chave })
        return integration.error!(Integrations.auth(Integrations::Error.new(text(:revoked)))) if res.status.in?([ 401, 403 ])
        return unless res.status == 200

        conta = (JSON.parse(res.body).dig("data", "conta") rescue nil) # rubocop:disable Style/RescueModifier
        integration.update!(credentials: integration.secrets.merge("conta" => conta.to_s).to_json) if conta.present? && conta != integration.secrets["conta"]
      rescue SafeHttp::Error
        nil
      end

      # Liga (ou desliga) o escopo `command` na chave da Eva (minhasuite/issues#330): com ele, a Eva lista as ferramentas
      # de escrita e o cartão de comando passa a valer. Nasce desligado: `bin/rails "eva:comandos[ligar]"`. => a chave ou nil.
      def command_scope!(integration, on)
        id = integration.secrets["leitura_id"] or return
        key = ActsAsTenant.without_tenant { ServiceApiKey.active.find_by(id: id) } or return
        key.update!(scopes: on ? (key.scopes | %w[command]) : (key.scopes - %w[command]))
        key
      end

      # Revoga a chave de leitura da Eva (remover a integração, ligação recusada).
      def revoke_key(integration)
        id = integration.secrets["leitura_id"] or return
        ActsAsTenant.without_tenant { ServiceApiKey.active.find_by(id: id)&.revoke! }
      end

      private

      # A chave `read` guardada, se ainda vale para os mesmos locais; senão uma nova (revogando a anterior). Revogada
      # pelo Dono: nil (não emite outra sozinha; só ao ligar de novo, `fresh`).
      def read_key!(integration, user, sites, fresh)
        key = ActsAsTenant.without_tenant { ServiceApiKey.find_by(id: integration.secrets["leitura_id"]) } if integration.secrets["leitura_id"]
        return if key&.revoked_at && !fresh
        return integration.secrets["leitura"] if key && !key.revoked_at && !key.expired? && key.site_ids.sort == sites.map(&:id).sort && integration.secrets["leitura"].present?

        escopos = key && !key.revoked_at ? key.scopes : %w[read] # a chave nova mantém o `command` ligado (issues#330)
        key&.revoke! unless key&.revoked_at
        key, plain = ServiceApiKey.issue(user, name: "Minha Eva (perguntas)", scopes: escopos, site_ids: sites.map(&:id))
        integration.credentials = integration.secrets.merge("leitura" => plain, "leitura_id" => key.id).to_json
        integration.save! if integration.persisted?
        plain
      end

      def link!(integration, form, back)
        code = form[:codigo].to_s.upcase.gsub(/[\s-]/, "")
        return failed(integration, back, :need_code) unless code.match?(CODE)

        integration.settings = integration.settings.merge("user_id" => Current.user&.id).compact
        before = integration.secrets["leitura_id"]
        res = post("/api/v1/instalacoes", { codigo: code }.merge(installation(integration, Current.user, fresh: true)))
        unless res.status == 201
          revoke_key(integration) unless integration.secrets["leitura_id"] == before # só a chave nova desta tentativa
          return failed(integration, back, res.status.in?([ 400, 404, 410, 422 ]) ? :invalid_code : :unavailable)
        end

        data = (JSON.parse(res.body)["data"] rescue nil) || {} # rubocop:disable Style/RescueModifier
        if data["chave"].blank? || data["conta"].blank?
          revoke_key(integration) unless integration.secrets["leitura_id"] == before
          return failed(integration, back, :unavailable)
        end

        integration.settings = integration.settings.merge("linked_at" => Time.current.iso8601)
        integration.credentials = integration.secrets.merge("chave" => data["chave"].to_s, "conta" => data["conta"].to_s).to_json
        integration.save!
        integration.ok!
        EvaInboxSyncJob.perform_later(integration.id) # os itens abertos vão para a Caixa da Eva (issues#328)
        outcome(:index, integration: integration, notice: text(:ready, name: "#{title}: #{integration.name}"))
      rescue SafeHttp::Error
        revoke_key(integration) unless integration.secrets["leitura_id"] == before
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
