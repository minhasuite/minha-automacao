require "net/http"
require "json"

# Integrador (docs/PROPOSTA-integrador.md, 24/11/2026): o integrador instala e mantém o MA nos clientes e acompanha
# todos de uma central. Dois papéis, no mesmo código:
#
<<<<<<< HEAD
# - **Instalação** (`INTEGRATOR_URL` + `INTEGRATOR_TOKEN`): a cada 5 min o `IntegratorReportJob` manda o resumo
#   (`Integrator::Report`) para a central e guarda a resposta (versão liberada pela central) em
#   `storage/integrator.json`. Sem as duas variáveis, desligado. A resposta também traz o canal (issues#144):
#   `Integrator.channel` vale acima do que o servidor escolheu (`Updates.channel`); resposta sem ele = o do servidor.
#   Com `technical_alerts: "integrator"` na resposta (issues#141) e a central respondendo há menos de TECHNICAL_FALLBACK, os avisos técnicos do servidor (Saúde,
#   `ServerVitals`, resultado da atualização sozinha) vão só para o integrador; central sumida = voltam ao dono.
=======
# - **Instalação**: a cada 5 min o `IntegratorReportJob` manda o resumo (`Integrator::Report`) para a central e
#   guarda a resposta (versão liberada pela central) em `storage/integrator.json`. URL e token vêm do `.env`
#   (`INTEGRATOR_URL` + `INTEGRATOR_TOKEN`, "Definida no servidor") ou do **registro por código** (issues#142,
#   `register!`: primeira configuração, Configurações → Sistema ou `MA_CODIGO` no install.sh), que grava a URL, o
#   nome e o token cifrado (ActiveRecord::Encryption) no mesmo arquivo; o próximo envio já usa, sem reiniciar nada.
#   O `.env` vale primeiro. Sem nenhum dos dois, desligado.
#   Com `technical_alerts: "integrator"` na resposta (issues#141) e a central respondendo há menos de
#   TECHNICAL_FALLBACK, os avisos técnicos do servidor (Saúde, `ServerVitals`, resultado da atualização sozinha)
#   vão só para o integrador; central sumida = voltam ao dono.
>>>>>>> 6cc5851 (Registrar a instalação na central do integrador por código, sem editar .env (issues#142))
# - **Central** (`INTEGRATOR_HUB=1`): recebe os resumos em `POST /api/v1/integrador/resumo` (token de cada
#   instalação), mostra a lista em `/integrador` e avisa o integrador (`Integrator::Watch`). Canais (issues#144):
#   impõe o canal pelo grupo (onda Piloto = beta, Cliente = estável), registra as betas dos pilotos e diz qual
#   está apta à estável (`Integrator::Promotion`, `GET /api/v1/integrador/promocao`, lido pelo promover-estavel.yml).
#
# O resumo leva só contagens e situações: nada de imagem, nome de pessoa, nome de aparelho, localização ou conteúdo
# de aviso (LGPD). A central sabe SE a casa está bem, não O QUE acontece nela.
module Integrator
  class Error < StandardError; end

  SEND_EVERY = 5.minutes
  TIMEOUT = 10
  TECHNICAL_FALLBACK = 1.hour
  DEFAULT_URL = "https://central-automacao.minhasuite.com".freeze
  # O que o registro grava (e o "Desligar" apaga) em storage/integrator.json.
  LINK_KEYS = %w[url token_enc name linked_at].freeze

  module_function

  def env? = ENV["INTEGRATOR_URL"].present? && ENV["INTEGRATOR_TOKEN"].present?
  def url = env? ? ENV["INTEGRATOR_URL"] : state["url"].presence
  def token = env? ? ENV["INTEGRATOR_TOKEN"] : registered_token
  def reporting? = url.present? && token.present?
  def hub? = ENV["INTEGRATOR_HUB"] == "1"

  # De onde vem a ligação: "env" (o .env manda), "registered" (código) ou nil (desligada).
  def source
    return "env" if env?

    "registered" if reporting?
  end

  # Ligar/desligar mexe no servidor inteiro: só o dono, e só num servidor de uma empresa (a casa ou a loja do
  # cliente; na VPS de demonstração, com várias contas, ninguém liga por aqui).
  def manageable_by?(user) = user.present? && user.owner? && !Tenant.where.not(id: user.tenant_id).exists?

  # Nome da instalação na central (o que o registro devolveu).
  def name = (state["name"].presence unless env?)

  def registered_token
    enc = state["token_enc"].presence or return
    ActiveRecord::Encryption.encryptor.decrypt(enc)
  rescue ActiveRecord::Encryption::Errors::Base
    nil
  end

  # Troca o código de registro por um token na central e grava URL, nome e token (cifrado). → o nome da
  # instalação na central. Levanta Error com a mensagem para a tela (nada é gravado). `user:` vira o AuditEvent
  # `integrator.link` (sem token). A URL é digitada: sai pelo SafeHttp.
  def register!(central_url, code, user: nil, now: Time.current)
    raise Error, I18n.t("integrator.link.already_env") if env?

    base = normalize_url(central_url)
    raise Error, I18n.t("integrator.link.invalid_code") if code.to_s.gsub(/[^0-9A-Za-z]/, "").size != 8

    res = SafeHttp.request("POST", URI.join(base, "/api/v1/integrador/registro").to_s, timeout: TIMEOUT, allow: http_allow,
                                   headers: { "Content-Type" => "application/json" }, body: JSON.generate(code: code.to_s.strip))
    raise Error, register_error(res.status) unless res.status == 200

    body = JSON.parse(res.body.presence || "{}")
    raise Error, register_error(0) unless body["token"].to_s.start_with?("ma_inst_")

    save_state!("url" => base, "token_enc" => ActiveRecord::Encryption.encryptor.encrypt(body["token"]), "name" => body["name"].to_s.truncate(80),
                "linked_at" => now.iso8601, "sent_at" => nil, "error" => nil, "error_at" => nil, "max_version" => nil)
    audit!(user, "integrator.link", "url" => base, "name" => body["name"].to_s.truncate(80))
    name
  rescue SafeHttp::Error => e
    raise Error, I18n.t("integrator.link.network", detail: e.message)
  rescue JSON::ParserError
    raise Error, register_error(0)
  end

  # Apaga só o que o registro gravou (a ligação pelo .env fica: é do servidor), inclusive o freio de versão
  # e o destino dos avisos técnicos que aquela central mandou.
  def unlink!(user: nil)
    return false if env? || state["token_enc"].blank?

    old = state
    File.write(state_path, JSON.generate(old.except(*LINK_KEYS, "sent_at", "error", "error_at", "max_version", "technical_alerts")))
    audit!(user, "integrator.unlink", "url" => old["url"], "name" => old["name"])
    true
  end

  def normalize_url(raw)
    text = raw.to_s.strip.presence || DEFAULT_URL
    text = "https://#{text}" unless text.match?(%r{\Ahttps?://}i)
    uri = URI.parse(text)
    raise Error, I18n.t("integrator.link.invalid_url") unless uri.is_a?(URI::HTTP) && uri.host.present?

    "#{uri.scheme}://#{uri.host}#{":#{uri.port}" unless uri.port == uri.default_port}"
  rescue URI::InvalidURIError
    raise Error, I18n.t("integrator.link.invalid_url")
  end

  def register_error(status)
    case status
    when 422 then I18n.t("integrator.link.invalid_code")
    when 429 then I18n.t("integrator.link.too_many")
    when 404 then I18n.t("integrator.link.not_central")
    else I18n.t("integrator.link.unexpected", status: status)
    end
  end

  # Liberação de endereço interno da instalação (Configurações → Sistema): o job não tem empresa atual.
  def http_allow = (ActsAsTenant.current_tenant || Tenant.order(:created_at).first)&.http_allow || []

  def audit!(user, action, details)
    tenant_id = user&.tenant_id || Tenant.order(:created_at).first&.id
    return unless tenant_id # instalador antes da primeira configuração: ainda não há empresa para registrar

    AuditEvent.create!(tenant_id: tenant_id, user_id: user&.id, action: action, auditable_type: "Tenant", auditable_id: tenant_id, details: details.compact)
  rescue StandardError => e
    Rails.logger.warn("[audit] #{e.class}: #{e.message}")
  end

  def state_path = Rails.root.join("storage/integrator.json")

  def state
    File.exist?(state_path) ? JSON.parse(File.read(state_path)) : {}
  rescue JSON::ParserError
    {}
  end

  def save_state!(patch)
    FileUtils.mkdir_p(File.dirname(state_path))
    File.write(state_path, JSON.generate(state.merge(patch)))
  end

  # Versão mais nova que a central libera (freio de atualização); nil = sem limite.
  def max_version = state["max_version"].presence

  # Canal imposto pela central (issues#144: Cliente no estável, Piloto no beta); nil = o servidor escolhe
  # (`Updates.channel` volta ao storage/update-settings.json). Sem a central configurada, nunca travado.
  def channel
    return nil unless reporting?

    state["channel"].presence_in(Updates::CHANNELS)
  end

  # Os avisos técnicos do servidor ficam só com o integrador? Só ligado à central, com ela pedindo ("integrator") e
  # o último envio bem-sucedido há menos de TECHNICAL_FALLBACK; fora disso, tudo vai ao dono como sempre.
  def technical_to_integrator?(now = Time.current)
    return false unless reporting?

    sent = last_sent_at
    state["technical_alerts"] == "integrator" && sent.present? && sent > now - TECHNICAL_FALLBACK
  end

  # Último resumo aceito pela central; nil se nunca enviou ou se o storage/integrator.json traz data inválida.
  def last_sent_at
    raw = state["sent_at"].presence
    raw && Time.zone.parse(raw)
  rescue ArgumentError
    nil
  end

  # Manda o resumo; → a resposta da central (Hash). Falha fica no estado e o próximo envio tenta de novo.
  # URL do registro (digitada) sai pelo SafeHttp; a do .env (do administrador do servidor), direto.
  def send_report!(payload = Report.build, now: Time.current)
    status, raw = env? ? post_direct(payload) : post_safe(payload)
    raise Error, "a central respondeu #{status}" unless (200..299).cover?(status)

    body = JSON.parse(raw.presence || "{}")
    save_state!("sent_at" => now.iso8601, "error" => nil, "max_version" => body["max_version"],
                "technical_alerts" => body["technical_alerts"].presence_in(%w[integrator owner]),
                "channel" => body["channel"].presence_in(Updates::CHANNELS))
    body
  rescue SystemCallError, SocketError, Timeout::Error, IOError, OpenSSL::SSL::SSLError, JSON::ParserError, SafeHttp::Error, Error => e
    save_state!("error" => e.message.truncate(200), "error_at" => now.iso8601)
    raise Error, e.message
  end

  def report_headers = { "Content-Type" => "application/json", "Authorization" => "Bearer #{token}" }

  def post_direct(payload)
    uri = URI.join(url, "/api/v1/integrador/resumo")
    req = Net::HTTP::Post.new(uri, report_headers)
    req.body = JSON.generate(payload)
    res = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: TIMEOUT, read_timeout: TIMEOUT) { |h| h.request(req) }
    [ res.code.to_i, res.body ]
  end

  def post_safe(payload)
    res = SafeHttp.request("POST", URI.join(url, "/api/v1/integrador/resumo").to_s, headers: report_headers, body: JSON.generate(payload),
                                   timeout: TIMEOUT, allow: http_allow)
    [ res.status, res.body ]
  end
end
