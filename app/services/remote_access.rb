# Acesso remoto gerenciado (produto, base): como a casa é vista de fora. Cada
# jeito é um provedor (`RemoteAccess::Provider`) registrado em `PROVIDERS`:
# hoje o túnel da Cloudflare com o token colado na tela; o relay próprio da
# MinhaSuite (um subdomínio por cliente) entra aqui depois, sem mudar a tela
# (desenho em docs/remote-access.md). Quem roda o túnel é o supervisor
# (`/system/remote`); o túnel manual do compose (perfil `tunnel`, .env) tem
# prioridade e aparece como "configurado no servidor".
#
# Estado em `tenants.settings["remote_access"]` = {provider, enabled, url,
# secret (cifrado com as chaves do Active Record Encryption)} e, da central do
# integrador, `central` = {state, error, at} (só a situação, para a tela).
#
# Ordem de prioridade (issues#143): túnel manual do compose > provedor
# "cloudflare" ligado pelo dono > provedor "central" (IntegratorTunnel), que a
# central entrega pelo resumo e a tela só mostra.
module RemoteAccess
  PROVIDERS = %w[CloudflareTunnel IntegratorTunnel].freeze
  # Situações que a instalação conta à central no resumo (Integrator::Report, bloco remote).
  REPORT_STATES = %w[off starting running manual other offline].freeze
  Error = Class.new(StandardError)

  module_function

  def providers = PROVIDERS.map { |n| const_get(n) }
  # Os que têm cartão com formulário na tela (o da central não: quem liga é ela).
  def editable_providers = providers.select(&:editable?)
  def provider(key) = providers.find { |p| p.key == key.to_s }
  def settings(tenant) = tenant.settings["remote_access"] || {}

  def seal(text) = ActiveRecord::Encryption.encryptor.encrypt(text.to_s)
  def unseal(text) = text.present? ? ActiveRecord::Encryption.encryptor.decrypt(text) : nil

  def save!(tenant, data) = tenant.update!(settings: tenant.settings.merge("remote_access" => settings(tenant).merge(data)))

  # Estado para a tela: o salvo + o que o supervisor vê (nil = sem supervisor ou fora do ar).
  def status(tenant)
    s = settings(tenant)
    live = (Apps::Supervisor.request(:get, "/system/remote")["data"] if Apps::Supervisor.configured?)
    { "provider" => s["provider"], "enabled" => s["enabled"] == true, "url" => s["url"], "central" => s["central"], "live" => live }
  rescue Apps::Supervisor::Error
    { "provider" => s["provider"], "enabled" => s["enabled"] == true, "url" => s["url"], "central" => s["central"], "live" => nil, "offline" => true }
  end

  def enable!(tenant, key, form)
    p = provider(key) or raise Error, I18n.t("remote.unknown")

    p.enable!(tenant, form)
  rescue Apps::Supervisor::Error => e
    raise Error, e.message
  end

  # Tenant que guarda o estado do túnel da central: o túnel do supervisor é por servidor, e na prática há uma empresa
  # por servidor; com mais de uma, a mais antiga (a primeira criada).
  def central_tenant = ActsAsTenant.without_tenant { Tenant.order(:created_at, :id).first }

  # Bloco remote do resumo: só a situação e a url do túnel da central (nada de token, IP ou nome; LGPD).
  def report(tenant = central_tenant)
    s = tenant ? settings(tenant) : {}
    return { "state" => "offline" } unless Apps::Supervisor.configured?

    live = Apps::Supervisor.request(:get, "/system/remote")["data"] || {}
    central = s["enabled"] == true && s["provider"] == IntegratorTunnel.key
    state = if live["manual"] then "manual"
            elsif central then live["state"] == "running" ? "running" : "starting"
            elsif s["enabled"] == true then "other"
            else "off"
            end
    { "state" => state, "url" => (s["url"] if %w[running starting].include?(state)) }.compact
  rescue Apps::Supervisor::Error
    { "state" => "offline" }
  end

  def disable!(tenant)
    raise Error, I18n.t("remote.central.managed") if settings(tenant)["provider"] == IntegratorTunnel.key && settings(tenant)["enabled"] == true

    provider(settings(tenant)["provider"])&.disable!(tenant)
    save!(tenant, "enabled" => false)
  rescue Apps::Supervisor::Error => e
    raise Error, e.message
  end

  # Interface de um provedor: `describe`, `fields` ([{key, secret}], rótulos em
  # `remote.<key>.fields.<campo>`), `enable!(tenant, form)` e `disable!(tenant)`.
  class Provider
    class << self
      attr_reader :key, :icon

      def describe(key:, icon:)
        @key = key
        @icon = icon
      end

      def label = I18n.t("remote.#{key}.label")
      def description = I18n.t("remote.#{key}.description")
      def fields = []
      def editable? = true
      def enable!(_tenant, _form) = raise(NotImplementedError)
      def disable!(_tenant) = nil
    end
  end

  # Cloudflare Tunnel: a pessoa cria o túnel no painel da Cloudflare (Zero
  # Trust → Tunnels), aponta o hostname para http://web:3000 e cola o token.
  class CloudflareTunnel < Provider
    describe key: "cloudflare", icon: "cloud"
    TOKEN = %r{\A[A-Za-z0-9_.=+/-]{20,4096}\z}

    def self.fields = [ { "key" => "token", "secret" => true }, { "key" => "url", "secret" => false } ]

    def self.enable!(tenant, form)
      s = RemoteAccess.settings(tenant)
      saved = (RemoteAccess.unseal(s["secret"]) if s["provider"] == key) # nunca o token da central
      token = form[:token].to_s.strip.presence || saved
      raise Error, I18n.t("remote.cloudflare.bad_token") unless token.to_s.match?(TOKEN)

      url = form[:url].to_s.strip
      raise Error, I18n.t("remote.bad_url") if url.present? && !url.match?(%r{\Ahttps://[\w.-]+\z})
      raise Error, I18n.t("remote.no_supervisor") unless Apps::Supervisor.configured?

      Apps::Supervisor.request(:post, "/system/remote", { provider: key, token: token })
      RemoteAccess.save!(tenant, "provider" => key, "enabled" => true, "url" => url.presence, "secret" => RemoteAccess.seal(token))
    end

    def self.disable!(_tenant)
      Apps::Supervisor.request(:delete, "/system/remote") if Apps::Supervisor.configured?
    end
  end

  # Túnel criado pela central do integrador (issues#143): sem campos e fora dos cartões editáveis. O token chega na
  # resposta do resumo (`Integrator.send_report!` → `apply!`) e o supervisor liga o mesmo cloudflared do provedor
  # "cloudflare". Só reaplica quando o token muda ou o container não está rodando (POST recria o container e
  # derrubaria o acesso a cada 5 min). Nunca passa por cima do túnel manual do compose nem do token colado pelo dono.
  class IntegratorTunnel < Provider
    describe key: "central", icon: "server"
    URL = %r{\Ahttps://[a-z0-9.-]+\z}

    def self.editable? = false
    def self.enable!(_tenant, _form) = raise(Error, I18n.t("remote.central.managed"))

    def self.disable!(_tenant)
      Apps::Supervisor.request(:delete, "/system/remote") if Apps::Supervisor.configured?
    end

    # body = a resposta da central. Sem a chave "tunnel" (central antiga) não mexe; null desliga o da central.
    # → a situação gravada (off, starting, running, manual, other, offline, error) ou nil quando não mexeu.
    def self.apply!(body, tenant: RemoteAccess.central_tenant, now: Time.current)
      return unless tenant && body.is_a?(Hash) && body.key?("tunnel")

      tunnel = body["tunnel"]
      return note(tenant, "error", I18n.t("remote.central.bad_payload"), now) unless tunnel.nil? || valid?(tunnel)
      return note(tenant, "offline", I18n.t("remote.no_supervisor"), now) unless Apps::Supervisor.configured?

      s = RemoteAccess.settings(tenant)
      ours = s["provider"] == key && s["enabled"] == true
      live = Apps::Supervisor.request(:get, "/system/remote")["data"] || {}
      return note(tenant, "manual", nil, now) if live["manual"]
      return note(tenant, "other", nil, now) if s["enabled"] == true && !ours

      if tunnel.nil?
        if ours
          Apps::Supervisor.request(:delete, "/system/remote")
          RemoteAccess.save!(tenant, "enabled" => false, "url" => nil, "secret" => nil)
        end
        return note(tenant, "off", nil, now)
      end

      url = tunnel["url"].to_s
      if ours && RemoteAccess.unseal(s["secret"]) == tunnel["token"] && live["state"] == "running"
        RemoteAccess.save!(tenant, "url" => url) if s["url"] != url
        return note(tenant, "running", nil, now)
      end

      Apps::Supervisor.request(:post, "/system/remote", { provider: CloudflareTunnel.key, token: tunnel["token"] })
      RemoteAccess.save!(tenant, "provider" => key, "enabled" => true, "url" => url, "secret" => RemoteAccess.seal(tunnel["token"]))
      note(tenant, "starting", nil, now)
    rescue Apps::Supervisor::Error => e
      note(tenant, "offline", e.message, now)
    end

    def self.valid?(tunnel)
      tunnel.is_a?(Hash) && tunnel["token"].to_s.match?(CloudflareTunnel::TOKEN) && tunnel["url"].to_s.match?(URL)
    end

    def self.note(tenant, state, error, now)
      RemoteAccess.save!(tenant, "central" => { "state" => state, "error" => error&.truncate(200), "at" => now.iso8601 })
      state
    end
  end
end
