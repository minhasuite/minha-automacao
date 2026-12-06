module Integrator
  # Ondas de atualização da central (issues#141): cada instalação é do Piloto ou de Todos (`installations.wave`) e o
  # integrador libera uma versão por onda, por empresa (`tenants.settings["integrator_waves"]`, nunca global). A
  # versão liberada de uma instalação é a menor entre a da onda e o freio dela (`installations.max_version`), pela
  # mesma comparação do `Updates`; é a que vai em `max_version` na resposta do resumo e a régua do aviso
  # "versão atrás" (`Integrator::Watch`).
  module Waves
    ALL = %w[pilot all].freeze
    KEY = "integrator_waves".freeze

    module_function

    def versions(tenant) = tenant.settings.to_h[KEY].to_h.slice(*ALL)
    def version(tenant, wave) = versions(tenant)[wave.to_s].presence

    # Grava a versão liberada da onda (vazio = sem freio). → true/false (formato inválido).
    def set!(tenant, wave, version, user: nil)
      raise ArgumentError, "onda desconhecida: #{wave}" unless ALL.include?(wave.to_s)

      version = version.to_s.strip.presence
      return false if version && !version.match?(Installation::VERSION_FORMAT)

      before = version(tenant, wave)
      return true if before == version

      tenant.update!(settings: tenant.settings.to_h.merge(KEY => versions(tenant).merge(wave.to_s => version).compact))
      AuditEvent.create!(tenant_id: tenant.id, user_id: user&.id, action: "integrador.onda_versao", auditable_type: "Tenant",
                         auditable_id: tenant.id, details: { "wave" => wave.to_s, "from" => before, "to" => version })
      true
    end

    # A menor das duas versões (por `Updates.newer?`); só uma = ela; nenhuma = nil.
    def lowest(a, b)
      return a.presence || b.presence if a.blank? || b.blank?

      Updates.newer?(a, b) ? b : a
    end

    # Versão da instalação na frente: a liberada para ela ou, sem nenhum freio, a maior que a frota da empresa usa.
    def target(installation, fleet_tags)
      installation.released_version || highest(fleet_tags)
    end

    # Só as tags no padrão vX.Y.Z (latest, sha-* não entram na régua).
    def highest(tags)
      tags.select { |t| Updates.version(t) }.uniq.reduce(nil) { |best, t| best.nil? || Updates.newer?(t, best) ? t : best }
    end
  end
end
