# Acesso técnico temporário (issues#133), igual na web (Pessoas) e na API (/api/v1/support_accesses).
#
# - `grant!`: só o Dono (`User#owner?`) libera, para pessoa ativa que não é administradora nem dona (essas já têm
#   tudo em todo local, Site#role_for), nos locais escolhidos, por 1, 4, 24 ou 72 h ou até uma data futura em até
#   30 dias. Uma liberação ativa por pessoa: para mudar o prazo, encerra e libera de novo. AuditEvent `support.grant`.
# - `revoke!`: encerra na hora (`revoked_at`), AuditEvent `support.revoke`, derruba o /cable do técnico e avisa ele.
# - `sweep!` (SupportAccessSweepJob, a cada minuto): aviso de 15 min para quem liberou e, no vencimento, AuditEvent
#   `support.expire` (sem usuário), /cable derrubado e aviso para quem liberou e para o técnico. Cada coisa uma vez só
#   (`warned_at`/`ended_at` gravados por update condicional + `dedup_key` do aviso).
# O corte do acesso não depende da varredura: Site#role_for confere o prazo a cada pedido.
module SupportAccesses
  class Error < StandardError; end

  module_function

  # hours: 1/4/24/72, ou until: Time (data própria). → SupportAccess
  def grant!(by:, user:, site_ids:, hours: nil, until_at: nil)
    raise Error, I18n.t("support_access.errors.owner_only") unless by&.owner?
    raise Error, I18n.t("support_access.errors.self") if user == by
    raise Error, I18n.t("support_access.errors.admin") if user.admin?
    raise Error, I18n.t("support_access.errors.disabled") if user.disabled?
    raise Error, I18n.t("support_access.errors.already") if SupportAccess.active.exists?(user_id: user.id)

    expires_at = expiry(hours, until_at)
    ids = Site.where(id: Array(site_ids).compact_blank).ids
    access = SupportAccess.new(user: user, granted_by: by, site_ids: ids, expires_at: expires_at)
    raise Error, access.errors.full_messages.to_sentence unless access.save

    audit!(access, "support.grant", by, sites: site_names(access), expires_at: access.expires_at.iso8601, person: user.name)
    access
  end

  def revoke!(access, by:)
    raise Error, I18n.t("support_access.errors.owner_only") unless by&.owner?
    return access unless access.active?

    now = Time.current
    access.update!(revoked_at: now, revoked_by: by, ended_at: now)
    audit!(access, "support.revoke", by, by: by.name, person: access.user.name, expires_at: access.expires_at.iso8601)
    disconnect(access.user)
    notify(access, access.user, :revoked, "support:#{access.id}:end:user")
    access
  end

  # Todas as instalações com liberação perto do fim ou vencida e ainda não tratada.
  def sweep!(now = Time.current)
    tenant_ids = ActsAsTenant.without_tenant do
      SupportAccess.where(ended_at: nil).where(SupportAccess.arel_table[:expires_at].lteq(now + SupportAccess::WARN_BEFORE)).distinct.pluck(:tenant_id)
    end
    Tenant.where(id: tenant_ids).find_each { |tenant| ActsAsTenant.with_tenant(tenant) { sweep_tenant!(now) } }
  end

  def sweep_tenant!(now)
    SupportAccess.active(now).where(warned_at: nil).where(SupportAccess.arel_table[:expires_at].lteq(now + SupportAccess::WARN_BEFORE)).find_each do |access|
      next unless claim(access, :warned_at, now)

      notify(access, access.granted_by, :warn, "support:#{access.id}:warn") if access.granted_by
    end
    SupportAccess.where(ended_at: nil, revoked_at: nil).where(SupportAccess.arel_table[:expires_at].lteq(now)).find_each do |access|
      next unless claim(access, :ended_at, now)

      audit!(access, "support.expire", nil, person: access.user.name, expires_at: access.expires_at.iso8601)
      disconnect(access.user)
      notify(access, access.granted_by, :ended, "support:#{access.id}:end") if access.granted_by
      notify(access, access.user, :ended_self, "support:#{access.id}:end:user")
    end
  end

  def expiry(hours, until_at)
    h = Integer(hours.to_s, 10, exception: false) # "4abc" não vira 4
    return Time.current + h.hours if h && SupportAccess::HOURS.include?(h)
    return until_at if until_at.is_a?(Time) || until_at.is_a?(ActiveSupport::TimeWithZone)

    raise Error, I18n.t("support_access.errors.duration")
  end

  # Grava a marca só se ninguém gravou antes (duas rodadas da varredura ao mesmo tempo não repetem).
  def claim(access, column, now)
    SupportAccess.where(id: access.id, column => nil).update_all(column => now, updated_at: now).positive? # rubocop:disable Rails/SkipsModelValidations
  end

  def disconnect(user)
    ActionCable.server.remote_connections.where(current_user: user).disconnect
  rescue StandardError => e
    Rails.logger.warn("[support] /cable não derrubado (user=#{user.id}): #{e.class}")
  end

  def audit!(access, action, by, **details)
    AuditEvent.create!(tenant_id: access.tenant_id, user_id: by&.id, action: action, auditable_type: "SupportAccess", auditable_id: access.id,
                       details: details.merge(user_id: access.user_id, site_ids: access.site_ids))
  end

  def site_names(access) = access.sites.map(&:name)

  # Aviso no idioma da pessoa, com a hora no fuso do local.
  def notify(access, user, kind, dedup_key)
    locale = Localized.valid(user.dashboard_prefs.to_h["locale"]) || I18n.default_locale
    I18n.with_locale(locale) do
      args = { name: access.user.name, until: access.until_label, sites: site_names(access).to_sentence }
      Notifier.notify!(kind: "sistema", user: user, title: I18n.t("support_access.notify.#{kind}.title", **args),
                       body: I18n.t("support_access.notify.#{kind}.body", **args), dedup_key: dedup_key,
                       data: { "url" => (user == access.user ? "/" : "/configuracoes/pessoas/#{access.user_id}") })
    end
  rescue StandardError => e
    Rails.logger.warn("[support] aviso não saiu (#{dedup_key}): #{e.class}")
  end
end
