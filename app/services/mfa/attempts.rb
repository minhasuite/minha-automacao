module Mfa
  # Trava do código do 2FA por pessoa (docs/seguranca.md, parte 4: P1-03), além do limite por IP: LIMIT códigos
  # errados (TOTP ou recuperação) em WINDOW, de qualquer IP, recusam o código por LOCK, na web e na API. Trava
  # só o passo do código: senha e passkey seguem (quem trava já tem a senha; o aviso faz a pessoa trocá-la, e a
  # conta do revisor da Play não fica presa). Ao travar, um aviso para o dono e outro para a própria pessoa.
  module Attempts
    LIMIT = 10
    WINDOW = 15.minutes
    LOCK = 15.minutes

    module_function

    def locked?(user) = Rails.cache.read(lock_key(user)).to_i > Time.current.to_i

    # Código errado: soma no contador da janela; no LIMIT-ésimo, trava e avisa (uma vez por trava).
    def failed!(user)
      count = Rails.cache.increment(count_key(user), 1, expires_in: WINDOW)
      return false if count.to_i < LIMIT || locked?(user)

      Rails.cache.write(lock_key(user), LOCK.from_now.to_i, expires_in: LOCK)
      alert!(user)
      true
    end

    def count_key(user) = "mfa_fail/#{user.id}/#{Time.current.to_i / WINDOW.to_i}"
    def lock_key(user) = "mfa_lock/#{user.id}"

    def alert!(user)
      stamp = Time.current.to_i / LOCK.to_i
      ActsAsTenant.with_tenant(user.tenant) do
        owners = User.where(tenant_id: user.tenant_id, role: "owner", disabled_at: nil).where.not(id: user.id)
        Notifier.notify!(kind: "sistema", user: user, title: I18n.t("security.mfa_lock.title"),
                         body: I18n.t("security.mfa_lock.body_self"), data: { "url" => "/configuracoes/seguranca" },
                         dedup_key: "mfa-lock:#{user.id}:#{user.id}:#{stamp}")
        owners.each do |owner|
          Notifier.notify!(kind: "sistema", user: owner, title: I18n.t("security.mfa_lock.title"),
                           body: I18n.t("security.mfa_lock.body_owner", name: user.name), data: { "url" => "/configuracoes/pessoas/#{user.id}" },
                           dedup_key: "mfa-lock:#{user.id}:#{owner.id}:#{stamp}")
        end
      end
    rescue StandardError => e
      Rails.logger.warn("[mfa] aviso da trava do código não saiu (user=#{user.id}): #{e.class}")
    end
  end
end
