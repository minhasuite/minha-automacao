module Bridges
  # Ponte Matter ligada pela aba "Matter" (sem compose nem .env): o Rails emite
  # a chave do serviço (ler e comandar todos os locais da instalação) e a passa
  # ao supervisor (`/system/matter-bridge`), que sobe o container com ela em
  # MA_API_KEY. A chave em claro só existe nesse pedido: não vai para a tela,
  # o flash, o AuditEvent nem o log. Desligar revoga a chave. Local criado com
  # a ponte ligada entra na chave (`site_added`).
  #
  # Estado em `tenants.settings["matter_bridge"]` = {enabled, key_id, user_id}.
  module MatterService
    PATH = "/system/matter-bridge".freeze
    Error = Class.new(StandardError)

    module_function

    def available? = Apps::Supervisor.configured?
    def settings(tenant) = tenant.settings["matter_bridge"] || {}
    def enabled?(tenant) = settings(tenant)["enabled"] == true

    # Para a tela: "off" | "starting" | "on" | "manual" | "unavailable" (sem supervisor) | "offline" (supervisor fora do ar).
    def state(tenant, status = Bridges.status(Bridges::MatterBridge, tenant))
      return "unavailable" unless available?

      live = Apps::Supervisor.request(:get, PATH)["data"].to_h
      return "manual" if live["manual"]
      return "off" unless live["state"].present?

      live["state"] == "running" && status ? "on" : "starting"
    rescue Apps::Supervisor::Error
      "offline"
    end

    def enable!(tenant, user)
      raise Error, I18n.t("matter_bridge.no_supervisor") unless available?

      old = current_key(tenant)
      key, plain = ActsAsTenant.with_tenant(tenant) do
        ServiceApiKey.issue(user, name: I18n.t("matter_bridge.key_name"), scopes: %w[read command], site_ids: Site.pluck(:id))
      end
      begin
        Apps::Supervisor.request(:post, PATH, { key: plain }, timeout: 300)
      rescue Apps::Supervisor::Error => e
        key.revoke!
        raise Error, e.message
      end
      old&.revoke! # só depois do supervisor confirmar: se ele falhar, a chave anterior segue valendo
      Rails.cache.delete(Bridges.status_key(Bridges::MatterBridge, tenant))
      save!(tenant, "enabled" => true, "key_id" => key.id, "user_id" => user.id)
    end

    def disable!(tenant)
      Apps::Supervisor.request(:delete, PATH) if available?
      revoke!(tenant)
      Rails.cache.delete(Bridges.status_key(Bridges::MatterBridge, tenant)) # sem QR/pareada velhos na tela, e religar volta a "ligando"
      save!(tenant, "enabled" => false, "key_id" => nil)
    rescue Apps::Supervisor::Error => e
      raise Error, e.message
    end

    # Local novo entra na chave da ponte ligada (o serviço passa a ver o que for exposto nele).
    # Recalcula pelos locais que existem: um local apagado na chave a deixaria inválida.
    def site_added(site)
      key = current_key(site.tenant) or return
      key.update!(site_ids: ActsAsTenant.without_tenant { Site.where(tenant_id: site.tenant_id).pluck(:id) })
    end

    def current_key(tenant)
      id = settings(tenant)["key_id"] or return
      ServiceApiKey.of_tenant(tenant).active.find_by(id: id)
    end

    def revoke!(tenant) = current_key(tenant)&.revoke!

    def save!(tenant, data) = tenant.update!(settings: tenant.settings.merge("matter_bridge" => settings(tenant).merge(data)))
  end
end
