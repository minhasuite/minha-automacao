module Secrets
  # Troca guiada em 3 passos (issues#146): 1) o que trocar do lado do aparelho/serviço (texto que o driver ou o
  # provedor declara: `secret_hint`), 2) o valor novo, 3) um teste só de leitura com o valor novo, ainda sem gravar.
  # Uma tentativa só, sem nova tentativa automática (senha errada repetida bloqueia o DVR) e nunca um comando.
  # Falhou: o valor antigo fica e o erro sai saneado. Passou: grava e deixa o AuditEvent `secret.rotated` (sem valor).
  #
  # Aparelho: o driver (`Drivers.klass`) responde a `secret_test(device, value)` e `secret_testable?(device)`; quem
  # não tem teste de leitura não ganha a troca guiada (a linha leva à página do aparelho). IA: o provedor da conta.
  module Rotation
    class Failed < StandardError; end

    Target = Data.define(:key, :record, :label, :hint) do
      def device? = record.is_a?(Device)
    end

    module_function

    def guided?(device)
      driver = Drivers.klass(device.driver)
      driver.respond_to?(:secret_test) && (!driver.respond_to?(:secret_testable?) || driver.secret_testable?(device))
    end

    # "device-<uuid>" / "ai-<provedor>" → Target, ou nil (não existe ou não tem troca guiada).
    def target(key)
      kind, id = key.to_s.split("-", 2)
      case kind
      when "device"
        device = Device.find_by(id: id) or return
        return unless guided?(device)

        driver = Drivers.klass(device.driver)
        Target.new(key: key, record: device, label: "#{device.name} · #{device.site.name}",
                   hint: driver.respond_to?(:secret_hint) ? driver.secret_hint : I18n.t("secrets.hints.default"))
      when "ai"
        account = AiAccount.find_by(provider: id) or return
        plugin = account.plugin or return
        return unless account.api_key.present? || plugin.key_required? # mesma regra do inventário (Sources::AiAccounts)

        Target.new(key: key, record: account, label: plugin.label, hint: I18n.t("secrets.hints.ai", name: plugin.label))
      end
    end

    # Testa (uma vez) e grava. Devolve nil; levanta Failed com a mensagem saneada.
    def rotate!(tenant, target, value, user:)
      value = value.to_s.strip
      raise Failed, I18n.t("secrets.errors.blank") if value.empty?

      old = current(target.record)
      raise Failed, I18n.t("secrets.errors.same") if old.present? && ActiveSupport::SecurityUtils.secure_compare(old, value)

      begin
        test!(target.record, value)
      rescue StandardError => e
        message = Secrets.sanitize(e.message.presence || e.class.name, value, old)
        Rails.logger.info("[segredos] teste de #{target.key} falhou: #{message}")
        raise Failed, message
      end
      save!(target.record, value)
      Secrets.audit!(tenant, user, "secret.rotated", target.key, record: target.record)
      nil
    end

    def current(record) = record.is_a?(Device) ? record.credential.to_s : record.api_key.to_s

    def test!(record, value)
      return Drivers.klass(record.driver).secret_test(record, value) if record.is_a?(Device)

      ai_test!(record, value)
    end

    def save!(record, value)
      record.is_a?(Device) ? record.update!(credential: value) : record.update!(api_key: value, last_error: nil, last_ok_at: Time.current)
    end

    # O teste de Configurações → IA (pergunta curta, ou fala curta no provedor só de voz) com a chave nova, sem gravar
    # e sem a nova tentativa do Ai::Request.
    def ai_test!(account, value)
      probe = account.dup.tap { _1.api_key = value }
      plugin = probe.plugin
      if plugin.supports?(:text)
        probe.client.complete(model: probe.model_or_default, system: Ai::Request::SYSTEM, user: "Responda apenas com a palavra OK.",
                              schema: nil, max_tokens: 1_000, timeout: 30)
      else
        probe.client.speak(text: "OK", model: probe.model_or_default, voice: plugin.tts_voice, timeout: 30)
      end
    end
  end
end
