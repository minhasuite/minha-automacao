module Notifications
  # Diagnóstico com IA do resumo diário (issues#137; docs/push.md, "Resumo diário"; docs/ia.md). Uma vez por dia,
  # de madrugada (DigestDiagnosisJob), para cada local de cada instalação com `ai.diagnosis_enabled`: monta os fatos
  # agregados de 7 dias (Facts), pede à IA da instalação até MAX_READINGS leituras de padrão em saída estruturada
  # (`Ai::Request`, origem "resumo", segundo plano) e guarda em `digest_diagnoses` (local + data, regravável).
  # O resumo, a tela e a API só leem a linha guardada (Notifications::Digest::Diagnosis); nunca chamam a IA.
  #
  # Nada é gravado (e a parte some) quando: está desligado, não há provedor, o dia não tem fato, o limite do mês
  # estourou, o local ou a instalação estão em sombra, o provedor não tem saída estruturada, a IA falhou ou
  # respondeu fora do formato, ou todas as leituras foram descartadas. Erro num local não para os outros.
  module DailyDiagnosis
    SOURCE = "resumo".freeze
    MAX_READINGS = 3
    MAX_TEXT = 200
    SUBJECT_TYPES = %w[point device server].freeze
    CONFIDENCES = %w[baixa média alta].freeze
    MAX_TOKENS = 4_000
    LANGUAGES = { "pt-BR" => "português do Brasil", "en" => "inglês (English)", "es" => "espanhol (español)" }.freeze

    SCHEMA = {
      type: "object",
      properties: {
        readings: {
          type: "array", maxItems: MAX_READINGS,
          items: {
            type: "object",
            properties: {
              text: { type: "string", description: "Frase curta (até #{MAX_TEXT} caracteres) com o padrão e a causa provável." },
              subject_type: { type: "string", enum: SUBJECT_TYPES },
              subject_id: { type: "string", description: "id do ponto ou aparelho citado (\"server\" para o servidor)." },
              confidence: { type: "string", enum: CONFIDENCES }
            },
            required: %w[text subject_type subject_id confidence]
          }
        }
      },
      required: %w[readings]
    }.freeze

    SYSTEM = <<~TXT.squish.freeze
      Você analisa os fatos agregados de uma instalação de automação (casa, loja ou fábrica) e aponta padrões
      que um técnico deixaria passar: quedas que se repetem nas mesmas faixas de horário, aparelho instável antes
      de ficar sem conexão, comandos que falham sempre no mesmo ponto, servidor quente ou sem rede.
      Escreva no máximo #{MAX_READINGS} leituras, cada uma uma frase curta (até #{MAX_TEXT} caracteres), em %<lang>s,
      citando o nome do ponto ou aparelho, as faixas de horário e a contagem quando ajudar.
      Use sempre linguagem de hipótese ("provável", "pode ser") e nunca dê ordem de acionar, ligar, desligar ou
      reiniciar aparelho. Cada leitura cita um único sujeito dos fatos pelo id exato (subject_type point ou device)
      ou o servidor (subject_type server, subject_id "server") só se houver o bloco "server".
      Sem padrão que valha a pena, devolva a lista vazia.
    TXT

    class BadAnswer < StandardError; end

    module_function

    def enabled?(tenant) = tenant.present? && tenant.settings.to_h.dig("ai", "diagnosis_enabled") == true

    # DigestDiagnosisJob: todas as instalações, um local por vez. Apaga primeiro o que passou de 30 dias.
    def run_all(now: Time.current)
      Tenant.find_each do |tenant|
        ActsAsTenant.with_tenant(tenant) { run(tenant, now: now) }
      rescue StandardError => e
        Rails.error.report(e, handled: true)
      end
    end

    def run(tenant, now: Time.current)
      today = date_for(tenant, now)
      DigestDiagnosis.where(date: ...(today - DigestDiagnosis::RETENTION_DAYS)).delete_all
      return unless enabled?(tenant)
      return unless AiAccount.pick(nil, default: Ai::Budget.for(tenant).default_provider)

      Site.order(:name).each do |site|
        generate!(site, now: now)
      rescue StandardError => e
        Rails.error.report(e, handled: true)
      end
    end

    def date_for(tenant, now) = now.in_time_zone(Notifications.zone(tenant)).to_date

    # Gera e guarda o diagnóstico do dia do local. Devolve a linha ou nil (nada guardado).
    def generate!(site, now: Time.current)
      tenant = site.tenant
      date = date_for(tenant, now)
      facts = Facts.new(site, now: now)
      return discard!(site, date) if facts.empty?

      locale = locale_for(tenant)
      res = Shadow.for_site(site) do
        Ai::Request.call(tenant: tenant, site: site, source: SOURCE, schema: SCHEMA, max_tokens: MAX_TOKENS,
                         system: format(SYSTEM, lang: LANGUAGES.fetch(locale, LANGUAGES["pt-BR"])), prompt: prompt(facts))
      end
      readings = accept(facts, parse(res.data))
      return discard!(site, date) if readings.empty?

      row = DigestDiagnosis.find_or_initialize_by(site_id: site.id, date: date)
      row.update!(readings: readings, locale: locale)
      row
    rescue Ai::Request::LimitReached, Shadow::Blocked
      nil
    rescue Ai::Client::Error, BadAnswer => e
      Rails.error.report(e, handled: true, context: { site_id: site.id, source: SOURCE })
      nil
    end

    def discard!(site, date)
      DigestDiagnosis.where(site_id: site.id, date: date).delete_all
      nil
    end

    def prompt(facts)
      [ "Fatos da instalação (JSON; faixas de hora no fuso indicado, contagens por faixa):", facts.to_h.to_json ].join("\n")
    end

    def parse(data)
      return data.deep_stringify_keys if data.is_a?(Hash)

      text = data.to_s
      json = text[text.index("{")..text.rindex("}")] if text.include?("{") && text.include?("}")
      JSON.parse(json.to_s).then { |h| h.is_a?(Hash) ? h : raise(BadAnswer, "diagnóstico: resposta fora do formato") }
    rescue JSON::ParserError
      raise BadAnswer, "diagnóstico: resposta fora do formato"
    end

    # Só as leituras que citam um ponto ou aparelho do próprio local (ou o servidor, com fato dele), com texto de
    # 1 a MAX_TEXT caracteres. O resto é descartado. Lista que não é lista = fora do formato.
    def accept(facts, data)
      list = data["readings"]
      raise BadAnswer, "diagnóstico: resposta sem a lista de leituras" unless list.is_a?(Array)

      list.select { |r| r.is_a?(Hash) }.filter_map do |r|
        text = Sensitive.scrub(r["text"].to_s.squish)
        type = r["subject_type"].to_s
        id = r["subject_id"].to_s
        next if text.empty? || text.length > MAX_TEXT
        next unless valid_subject?(facts, type, id)

        { "text" => text, "subject_type" => type, "subject_id" => (type == "server" ? "server" : id),
          "confidence" => r["confidence"].to_s.presence_in(CONFIDENCES) || "baixa" }
      end.first(MAX_READINGS)
    end

    def valid_subject?(facts, type, id)
      case type
      when "point" then facts.point_ids.include?(id)
      when "device" then facts.device_ids.include?(id)
      when "server" then facts.server?
      else false
      end
    end

    # Um idioma por instalação: o do dono mais antigo, senão o padrão.
    def locale_for(tenant)
      owner = User.where(tenant_id: tenant.id, role: "owner").order(:created_at).first
      owner&.dashboard_prefs.to_h["locale"].presence_in(LANGUAGES.keys) || I18n.default_locale.to_s
    end
  end
end
