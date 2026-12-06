module Integrator
  # Promoção da beta para a estável (issues#144): uma beta fica apta quando ao menos um piloto a roda há N dias
  # (do início dela nele até agora, com resumo há menos de Watch::OFFLINE_AFTER) e nenhuma falha dela foi registrada
  # em piloto algum (`installations.beta_runs`: atualização que voltou ou falhou, `queue` ou `health` abertos depois
  # do início). Com mais de uma apta, vale a mais nova. N é por empresa (`tenants.settings["integrator"]["beta_days"]`,
  # 1 a 30, padrão 3). Usado pela tela /integrador (bloco "Canais") e pelo `GET /api/v1/integrador/promocao`, que o
  # promover-estavel.yml consulta antes de criar a estável.
  module Promotion
    KEY = "integrator".freeze
    DAYS_DEFAULT = 3
    DAYS = (1..30)
    REASONS = %w[apta falhou curta sem_piloto sem_beta].freeze

    # beta: a apta mais nova (ou nil); reason: um de REASONS; testing: a beta mais nova rodando em piloto;
    # runs: os pilotos nela ([{installation, since, days, online}]); failures: as falhas dela
    # ([{installation, reason, at}]); apt_at: quando ela fica apta (nil = com falha ou sem piloto com sinal);
    # stable_clients: quantos clientes contaram que rodam a estável.
    Result = Data.define(:beta, :reason, :testing, :runs, :failures, :apt_at, :days, :pilots, :stable_clients) do
      def apt? = reason == "apta"
      def testing_apt? = testing.present? && testing == beta
    end

    module_function

    def days(tenant)
      n = tenant.settings.to_h.dig(KEY, "beta_days").to_i
      DAYS.cover?(n) ? n : DAYS_DEFAULT
    end

    # Grava N (com AuditEvent). → true/false (fora de 1..30 ou não é número).
    def set_days!(tenant, value, user: nil)
      n = Integer(value.to_s.strip, exception: false)
      return false unless n && DAYS.cover?(n)

      before = days(tenant)
      return true if before == n

      settings = tenant.settings.to_h
      tenant.update!(settings: settings.merge(KEY => settings[KEY].to_h.merge("beta_days" => n)))
      AuditEvent.create!(tenant_id: tenant.id, user_id: user&.id, action: "integrador.dias_beta", auditable_type: "Tenant",
                         auditable_id: tenant.id, details: { "from" => before, "to" => n })
      true
    end

    # A régua de todas as instalações da central (a API não tem empresa): o N mais exigente entre as empresas.
    def evaluate_all(now: Time.current)
      list = ActsAsTenant.without_tenant { Installation.includes(:tenant).to_a }
      n = list.map(&:tenant).uniq.map { |t| days(t) }.max || DAYS_DEFAULT
      evaluate(list, days: n, now: now)
    end

    def evaluate(installations, days:, now: Time.current)
      pilots = installations.select(&:pilot?)
      stable_clients = installations.count { |i| !i.pilot? && i.reported_channel == "stable" }
      base = { days: days, pilots: pilots.size, stable_clients: stable_clients, testing: nil, runs: [], failures: [], apt_at: nil, beta: nil }
      return Result.new(**base, reason: "sem_piloto") if pilots.empty?

      failures = failures_by_tag(installations)
      runs = pilots.filter_map { |i| (since = i.beta_since) && { installation: i, tag: i.version_tag, since: since, online: online?(i, now) } }
                   .group_by { |r| r[:tag] }
      apt = runs.keys.select { |tag| apt?(runs[tag], failures[tag], days, now) }.max_by { |tag| Updates.version(tag) }
      testing = runs.keys.max_by { |tag| Updates.version(tag) }
      return Result.new(**base, reason: "sem_beta") if testing.nil? # apt ⊂ testing: sem beta rodando, nenhuma apta

      test_runs = runs[testing].map { |r| r.except(:tag).merge(days: ((now - r[:since]) / 1.day).floor(1)) }.sort_by { |r| r[:since] }
      test_failures = failures[testing].to_a
      online = test_runs.select { |r| r[:online] }
      apt_at = (online.map { |r| r[:since] }.min + days.days if test_failures.empty? && online.any?)
      reason = if apt then "apta"
      elsif test_failures.any? then "falhou"
      else "curta"
      end
      Result.new(**base, beta: apt, reason: reason, testing: testing, runs: test_runs, failures: test_failures, apt_at: apt_at)
    end

    def apt?(runs, failures, days, now)
      failures.blank? && runs.any? { |r| r[:online] && r[:since] <= now - days.days }
    end

    def online?(i, now) = i.last_seen_at.present? && i.last_seen_at > now - Watch::OFFLINE_AFTER

    # {tag → [{installation, reason, at}]}, de todas as instalações (um piloto que virou cliente não apaga a falha).
    def failures_by_tag(installations)
      installations.each_with_object(Hash.new { |h, k| h[k] = [] }) do |i, out|
        i.beta_runs.to_h.each do |tag, run|
          Array(run["failures"]).each { |f| out[tag] << { installation: i, reason: f["reason"], at: Watch.parse_time(f["at"]) } }
        end
      end
    end

    # A resposta da API (sem nome de instalação: o log do GitHub Actions não leva dado de cliente).
    def as_api(result)
      { beta: result.beta, reason: result.reason,
        detalhes: { dias: result.days, pilotos: result.pilots, em_teste: result.testing, apta_em: result.apt_at&.iso8601,
                    rodando: result.runs.map { |r| { instalacao: r[:installation].id, desde: r[:since].iso8601, dias: r[:days], com_sinal: r[:online] } },
                    falhas: result.failures.map { |f| { instalacao: f[:installation].id, motivo: f[:reason], em: f[:at]&.iso8601 } } } }
    end
  end
end
