module Alexa
  # Renomeia na Alexa o aparelho da ponte Matter quando o nome publicado muda
  # no MA (issues#306; docs/integracoes.md, "Nome na Alexa"). A Alexa guarda o
  # nome do pareamento e não relê o `nodeLabel`; pela sessão da conta (a mesma
  # dos grupos, issues#305) o MA troca o `friendlyName` do aparelho casado.
  #
  # Regras duras:
  # - Só a mudança do `BridgeExposure#label` dispara (callbacks da exposição e
  #   do ponto). Nada periódico compara nem reenvia o nome: um nome dado depois
  #   no app Alexa não é desfeito.
  # - Sem conta Alexa no local, conta com erro de credencial ou aparelho que a
  #   Alexa ainda não achou: nenhuma escrita sai e a aba Matter pede para
  #   renomear no app Alexa.
  # - Falha na Alexa nunca desfaz o nome no MA.
  # - Situação por exposição em `bridge_exposures.alexa_name`:
  #   {status: pending|ok|error|manual, sent: último nome aceito, reason, at}.
  #   Nunca cookie, token nem corpo da resposta.
  class BridgeRename
    BRIDGE = GroupsSync::BRIDGE
    # matter-bridge/index.js: nodeLabel = d.name.slice(0, 32).
    NAME_MAX = 32
    STATUSES = %w[pending ok error manual].freeze
    REASONS = %w[no_account account_error not_found shadow].freeze

    class << self
      # Nome que a ponte publica (o mesmo corte do nodeLabel).
      def published(label) = label.to_s[0, NAME_MAX].strip

      # Conta Alexa do local: a primeira sem erro de credencial; [conta, motivo].
      def account(site_id)
        list = Integration.where(site_id: site_id, driver: "alexa").order(:created_at).to_a
        return [ nil, "no_account" ] if list.empty?

        ok = list.find { |i| !i.auth_error? }
        ok ? [ ok, nil ] : [ nil, "account_error" ]
      end

      # O label publicado mudou (callback da exposição ou do ponto): marca e
      # enfileira, ou já mostra a dica de renomear à mão. Nunca atrapalha quem gravou.
      def changed(exposure)
        return unless exposure.bridge == BRIDGE && exposure.persisted?

        _, reason = account(exposure.site_id)
        return mark(exposure, "manual", reason: reason) if reason

        mark(exposure, "pending")
        AlexaBridgeRenameJob.perform_later(exposure.id)
      rescue StandardError => e
        Rails.logger.warn("[alexa] renomear: #{e.message.truncate(160)}")
      end

      def mark(exposure, status, reason: nil, sent: exposure.alexa_name.to_h["sent"])
        state = { "status" => status, "sent" => sent, "reason" => reason&.to_s&.truncate(200), "at" => Time.current.iso8601 }.compact
        exposure.update_column(:alexa_name, state)
        state
      end
    end

    attr_reader :exposure

    def initialize(exposure, client: nil)
      @exposure = exposure
      @client = client
    end

    # Roda no job: lê o nome atual, confere a conta e o casamento e renomeia.
    # Devolve o status gravado. Levanta Client::Busy (e erro de conexão) para o job repetir.
    def call
      name = self.class.published(exposure.label)
      state = exposure.alexa_name.to_h
      return mark("ok") if state["sent"] == name # o último nome já foi aceito: nada sai

      integration, reason = self.class.account(exposure.site_id)
      return mark("manual", reason: reason) if reason

      site = exposure.site
      begin
        Shadow.for_site(site) { Shadow.block!("Renomear na Alexa: #{exposure.point.name} → #{name} (#{site.name})") }
      rescue Shadow::Blocked
        return mark("manual", reason: "shadow")
      end

      client = @client || Drivers::Alexa.client_for(integration)
      serial = exposure.point_id.to_s[0, GroupsSync::SERIAL_MAX]
      appliance = client.appliances.find { |a| GroupsSync.bridge_serial(a)&.slice(0, GroupsSync::SERIAL_MAX) == serial }
      return mark("manual", reason: "not_found") unless appliance

      client.rename_appliance(appliance, name)
      mark("ok", sent: name)
    rescue Client::Error, Integrations::Error, Drivers::Alexa::Error => e
      raise if Transient.retryable?(e)

      integration&.error!(e) if e.is_a?(Integrations::AuthError)
      mark("error", reason: e.message)
    end

    private

    def mark(status, reason: nil, sent: exposure.alexa_name.to_h["sent"]) = self.class.mark(exposure, status, reason: reason, sent: sent)
  end
end
