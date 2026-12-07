# Instalação de um cliente acompanhada pela central do integrador (Integrator, só com INTEGRATOR_HUB=1).
# O cliente recebe o token pelo **código de registro** (issues#142): curto (ABCD-2345), de uso único e válido por
# 7 dias, mostrado uma vez ao criar (ou em "Gerar novo código"). A instalação troca o código por um token novo em
# `POST /api/v1/integrador/registro` (`redeem!`), sem ninguém editar .env. Alternativa manual: as linhas
# INTEGRATOR_URL/INTEGRATOR_TOKEN no .env do cliente. Aqui só os digests (token e código), nunca o valor.
# `last_report` = o último resumo (Integrator::Report); `alerts` = os avisos ativos ({chave → desde}), para avisar
# uma vez e avisar de novo no "voltou"; `max_version` = freio: o cliente não atualiza além dela.
# issues#141: `wave` (Piloto/Todos; a versão liberada por onda em `Integrator::Waves`) e
# `technical_alerts_to_integrator` (os avisos técnicos do servidor do cliente vão só para o integrador).
# issues#144: a onda é também o grupo da instalação (Piloto ou Cliente) e define o canal que a central impõe
# (`channel`: Piloto no beta, Cliente no estável). `beta_runs` = quando este piloto passou a rodar cada beta e as
# falhas dela aqui ({tag → {"since", "failures" => [{"reason", "at"}]}}), lido pelo `Integrator::Promotion`.
# `tunnel_*` = o acesso remoto criado pela central (Integrator::Tunnel, issues#143): o token (cifrado) só sai na
# resposta do resumo; `tunnel_state` = o que a instalação contou no resumo (bloco remote).
class Installation < ApplicationRecord
  acts_as_tenant :tenant

  STATUSES = %w[waiting ok warn error offline].freeze
  VERSION_FORMAT = /\Av\d+\.\d+\.\d+(-beta\.\d+)?\z/
  # Chaves de `alerts` que guardam estado e não são aviso: o fim da última queda contada e o início da diferença
  # de versão (o aviso "versão atrás" só sai depois de `Integrator::Watch::VERSION_GRACE`).
  META_ALERTS = %w[last_outage_to version_behind_since channel_off_since].freeze
  SAMPLE_KEEP = 30.days
  BETA_FORMAT = /\Av\d+\.\d+\.\d+-beta\.\d+\z/
  BETA_RUNS_KEEP = 90.days
  # O canal que a central impõe por grupo (a onda): Piloto no beta, Cliente (onda "Todos") no estável.
  CHANNELS = { "pilot" => "beta", "all" => "stable" }.freeze
  UPDATE_FAILED = %w[rolled_back failed].freeze
  # Sem os ambíguos 0/O, 1/I/L: o código é lido em voz alta ou digitado do papel.
  CODE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789".chars.freeze
  CODE_TTL = 7.days
  # Situação do acesso remoto que a instalação conta no resumo (Integrator::Report, bloco remote).
  TUNNEL_STATES = %w[off starting running manual other offline].freeze

  encrypts :tunnel_token

  has_many :samples, class_name: "InstallationSample", dependent: nil # cascade no banco

  validates :name, presence: true, length: { maximum: 80 }, uniqueness: { scope: :tenant_id }
  validates :status, inclusion: { in: STATUSES }
  validates :max_version, format: { with: VERSION_FORMAT }, allow_blank: true
  validates :wave, inclusion: { in: Integrator::Waves::ALL }

  normalizes :name, with: ->(v) { v.to_s.squish }
  normalizes :max_version, with: ->(v) { v.to_s.strip.presence }

  # → [instalação, token em claro, código de registro] (token e código só existem nesta resposta).
  def self.create_with_token!(**attrs)
    token = new_token
    installation = create!(**attrs, token_digest: digest(token))
    [ installation, token, installation.generate_code! ]
  end

  def self.new_token = "ma_inst_#{SecureRandom.urlsafe_base64(32)}"
  def self.digest(token) = OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, "installation:#{token}")
  def self.code_digest(code) = OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, "installation-code:#{code}")

  # "abcd 2345", "ABCD2345", "abcd-2345" → "ABCD2345"; nil se não tem a cara de um código.
  def self.normalize_code(raw)
    code = raw.to_s.upcase.gsub(/[^A-Z0-9]/, "")
    code if code.size == 8 && code.chars.all? { |c| CODE_ALPHABET.include?(c) }
  end

  def self.format_code(code) = "#{code[0, 4]}-#{code[4, 4]}"

  # Troca o código por um token novo, uma vez só (sem empresa atual: a API do registro não tem sessão).
  # → [instalação, token em claro] ou nil (código errado, usado ou vencido: quem chama não diz qual).
  def self.redeem!(raw, now: Time.current)
    code = normalize_code(raw) or return
    ActsAsTenant.without_tenant do
      transaction do
        installation = lock.where(code_expires_at: now..).find_by(code_digest: code_digest(code))
        if installation
          token = new_token
          installation.update!(token_digest: digest(token), code_digest: nil, code_expires_at: nil)
          [ installation, token ]
        end
      end
    end
  end

  # Pelo token do resumo (sem empresa atual: a API do resumo não tem sessão).
  def self.find_by_token(token)
    return if token.blank?

    ActsAsTenant.without_tenant { find_by(token_digest: digest(token)) }
  end

  # Código novo (o anterior deixa de valer); → o código formatado, só nesta resposta.
  def generate_code!(now: Time.current)
    code = Array.new(8) { CODE_ALPHABET[SecureRandom.random_number(CODE_ALPHABET.size)] }.join
    update!(code_digest: self.class.code_digest(code), code_expires_at: now + CODE_TTL)
    self.class.format_code(code)
  end

  def code_pending?(now = Time.current) = code_digest.present? && code_expires_at.present? && code_expires_at > now

  def report = last_report.to_h
  def server = report["server"].to_h
  def backup = report["backup"].to_h
  def house = report["house"].to_h
  def health = report["health"].to_h
  # issues#161: a situação dos segredos (Integrator::Report) ou nil = sem dado (resumo de schema 1, instalação
  # desatualizada ou bloco malformado). A tela diferencia "sem dado" de "em dia" (zeros); nenhuma regra dispara pela falta.
  def secrets = (s = report["secrets"]).is_a?(Hash) ? s : nil
  def secrets_pending = Array(secrets&.dig("pending")).select { |p| p.is_a?(Hash) && p["kind"].present? }

  # Tipo de segredo do resumo ("ai:anthropic") em texto: a tradução de `integrator.secret_kinds.<kind>`; sem ela, a
  # da origem com o detalhe ("IA · anthropic"); tipo desconhecido da central = a própria chave.
  def self.secret_kind_label(kind)
    kind = kind.to_s
    source, detail = kind.split(":", 2)
    base = I18n.t("integrator.secret_kinds.#{source}", default: source)
    I18n.t("integrator.secret_kinds.#{kind}", default: detail.present? ? "#{base} · #{detail}" : base)
  end

  # Os avisos ativos ({chave → desde}), sem as chaves de estado.
  def active_alerts = alerts.to_h.except(*META_ALERTS)

  # A versão que a central libera para esta instalação: a menor entre a da onda e o freio dela; nil = sem limite.
  def released_version = Integrator::Waves.lowest(Integrator::Waves.version(tenant, wave), max_version)

  def technical_alerts = technical_alerts_to_integrator? ? "integrator" : "owner"

  def pilot? = wave == "pilot"
  # Canal imposto pela central (vai na resposta do resumo) e o que a instalação contou que usa (nil = não contou).
  def channel = CHANNELS.fetch(wave, "stable")
  def reported_channel = report.dig("version", "channel").presence
  def beta? = version_tag.to_s.match?(BETA_FORMAT)
  # Desde quando este piloto roda a beta atual (nil = não é piloto, não está numa beta ou ainda não registrado).
  def beta_since = (beta? && Integrator::Watch.parse_time(beta_runs.to_h.dig(version_tag, "since")))

  def tunnel? = tunnel_id.present?
  def tunnel_url = ("https://#{tunnel_hostname}" if tunnel_hostname.present?)

  # O que vai na chave "tunnel" da resposta do resumo: {url, token} ou nil (= a instalação desliga o da central).
  def tunnel_payload = (tunnel? && tunnel_token.present? ? { "url" => tunnel_url, "token" => tunnel_token } : nil)

  # Situação pelo último resumo (sem rede; a lista usa esta, a página confere ao vivo em Integrator::Tunnel.situation).
  def tunnel_situation
    unless tunnel?
      return tunnel_state == "manual" ? "manual" : "none"
    end

    case tunnel_state
    when "running" then "connected"
    when "manual", "other" then tunnel_state
    when "offline" then "error"
    else tunnel_error.present? ? "error" : "waiting"
    end
  end

  # Grava o resumo que chegou (e uma amostra para os gráficos). No piloto, também o início da beta e a falha da
  # atualização para uma beta (issues#144).
  def receive!(payload, now: Time.current)
    tag = payload.dig("version", "tag")
    remote = payload["remote"]
    attrs = { last_report: payload, last_seen_at: now, version_tag: tag, beta_runs: beta_runs_with(payload, tag, now) }
    attrs[:tunnel_state] = remote["state"].presence_in(TUNNEL_STATES) if remote.is_a?(Hash)
    update!(attrs)
    s = payload["server"].to_h
    InstallationSample.insert_all!([ { installation_id: id, at: now, temp: s["temp"], cpu: s["cpu"], memory: s["memory"],
                                       disk_used: s.dig("disk", "used"), online: s["online"] } ])
  end

  # Falha da beta neste piloto (sem repetir a mesma). → o `beta_runs` novo (sem gravar).
  def beta_failure(runs, tag, reason, at)
    run = runs[tag].to_h
    failures = Array(run["failures"])
    return runs if failures.any? { |f| f["reason"] == reason && f["at"] == at }

    runs.merge(tag => run.merge("failures" => failures + [ { "reason" => reason, "at" => at } ]))
  end

  # Tira as betas com mais de BETA_RUNS_KEEP (pelo início ou, sem início, pela última falha). → true se mudou.
  def prune_beta_runs!(now = Time.current)
    limit = now - BETA_RUNS_KEEP
    kept = beta_runs.to_h.reject do |_tag, run|
      at = Integrator::Watch.parse_time(run["since"]) || Array(run["failures"]).filter_map { |f| Integrator::Watch.parse_time(f["at"]) }.max
      at.nil? || at < limit
    end
    return false if kept == beta_runs.to_h

    update_columns(beta_runs: kept)
    true
  end

  private

  # Só piloto: a beta que ele roda agora ganha o início (uma vez por beta) e a atualização para uma beta que
  # voltou ou falhou vira falha dela. Cliente não entra: a régua da estável é só a dos pilotos.
  def beta_runs_with(payload, tag, now)
    runs = beta_runs.to_h
    return runs unless pilot?

    runs = runs.merge(tag => runs[tag].to_h.merge("since" => now.iso8601)) if tag.to_s.match?(BETA_FORMAT) && runs.dig(tag, "since").blank?
    up = payload["update"]
    if up.is_a?(Hash) && UPDATE_FAILED.include?(up["state"]) && up["tag"].to_s.match?(BETA_FORMAT) && up["at"].present?
      runs = beta_failure(runs, up["tag"].to_s, up["state"], up["at"].to_s)
    end
    runs
  end
end
