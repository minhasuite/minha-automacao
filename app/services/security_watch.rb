require "ipaddr"

# Vigia de acesso incomum (issues#147, docs/seguranca.md "Avisos de acesso incomum"). Quatro regras, todas só
# avisam (nunca barram nem atrasam login, requisição ou comando) e nunca quebram quem chamou: erro aqui é logado
# e engolido.
#
#   new_login      entrada de rede + aparelho nunca vistos para a pessoa (a primeira entrada só aprende)
#   failed_logins  LIMIT falhas de login em WINDOW pelo mesmo e-mail ou pelo mesmo IP
#   api_key        chave de integração usada de rede nova ou depois de IDLE dias parada
#   command_burst  LIMIT comandos em pontos críticos em WINDOW pelo mesmo autor (pessoa ou chave)
#
# Cada alerta = AuditEvent "security.<regra>" (Diário, fonte "Segurança"; contagem no resumo do integrador) +
# aviso pelo Notifier (in-app + push) sem `user` (dono e administradores) e, no login, também para a pessoa
# quando ela não é administradora. Limites em DEFAULTS, ajustáveis em tenants.settings["security"].
module SecurityWatch
  RULES = %w[new_login failed_logins api_key command_burst].freeze
  DEFAULTS = {
    "failed_logins_limit" => 5, "failed_logins_window_min" => 15,
    "api_key_idle_days" => 30,
    "command_burst_limit" => 5, "command_burst_window_s" => 120
  }.freeze
  # Marcas guardadas por pessoa (rede + aparelho) e por chave (rede): as mais recentes.
  MAX_MARKS = 20
  URLS = { "new_login" => "/configuracoes/seguranca", "failed_logins" => "/configuracoes/pessoas",
           "api_key" => "/configuracoes/chaves", "command_burst" => "/diario" }.freeze

  module_function

  # Limites da instalação: DEFAULTS com o que `tenants.settings["security"]` trouxer (inteiro positivo).
  def limits(tenant)
    custom = tenant&.settings.to_h["security"]
    return DEFAULTS unless custom.is_a?(Hash)

    DEFAULTS.to_h { |k, v| [ k, (n = Integer(custom[k].to_s, exception: false)) && n.positive? ? n : v ] }
  end

  # Prefixo de rede do IP: /24 no IPv4, /64 no IPv6 (IPv4 dentro do IPv6 vira IPv4). nil se não for IP.
  def network(ip)
    addr = IPAddr.new(ip.to_s)
    addr = addr.native
    addr.ipv4? ? "#{addr.mask(24)}/24" : "#{addr.mask(64)}/64"
  rescue IPAddr::Error, ArgumentError
    nil
  end

  # Família do aparelho pelo User-Agent: navegador + sistema ("Chrome · Android"), sem versão.
  BROWSERS = [ [ /Edg(e|A|iOS)?\//, "Edge" ], [ /OPR\/|Opera/, "Opera" ], [ /SamsungBrowser/, "Samsung Internet" ],
               [ /Firefox|FxiOS/, "Firefox" ], [ /Chrome|CriOS|Chromium/, "Chrome" ], [ /Safari/, "Safari" ],
               [ /Dart\//, "App" ] ].freeze
  SYSTEMS = [ [ /Android/, "Android" ], [ /iPhone|iPad|iPod/, "iOS" ], [ /CrOS/, "ChromeOS" ], [ /Windows/, "Windows" ],
              [ /Mac OS X|Macintosh/, "macOS" ], [ /Linux/, "Linux" ] ].freeze

  def family(user_agent)
    ua = user_agent.to_s
    browser = BROWSERS.find { |re, _| ua.match?(re) }&.last
    system = SYSTEMS.find { |re, _| ua.match?(re) }&.last
    [ browser, system ].compact.join(" · ").presence || "?"
  end

  # Digest (HMAC com o segredo do servidor) do que é guardado: nunca o IP nem o aparelho em claro.
  def mark(*parts) = OpenSSL::HMAC.hexdigest("SHA256", secret, parts.join("|")).first(32)
  def secret = Rails.application.secret_key_base.to_s

  # --- new_login ----------------------------------------------------------------------------------------------

  # Entrada de verdade (web: sign_in!; API: AuthController#issue). `via` = web/app; `method` = como entrou
  # (password, google, passkey, bridge, signup, invite, onboarding); `device` = device_name do app (ou nil).
  def login!(user, ip:, user_agent:, via:, method:, device: nil)
    net = network(ip)
    fam = device.to_s.squish.first(60).presence || family(user_agent)
    digest = mark("login", net || ip.to_s, fam)
    marks = Array(user.security_marks)
    user.update_column(:security_marks, ([ digest ] + (marks - [ digest ])).first(MAX_MARKS)) unless marks.first == digest # rubocop:disable Rails/SkipsModelValidations
    return if marks.empty? || marks.include?(digest) # primeira entrada (ou conta de antes do vigia): só aprende

    when_text = I18n.l(Time.current.in_time_zone(user.tenant.timezone), format: :short)
    how = I18n.t("security.watch.methods.#{method}", default: method.to_s)
    where = I18n.t("security.watch.via.#{via}", default: via.to_s)
    alert!(user.tenant, "new_login", person: user, dedup: "#{user.id}:#{digest}:#{Time.current.to_date}",
                                     title: I18n.t("security.watch.new_login.title"),
                                     body: I18n.t("security.watch.new_login.body", name: user.name, at: when_text, ip: ip, device: fam, via: where, method: how),
                                     self_body: I18n.t("security.watch.new_login.body_self", at: when_text, ip: ip, device: fam, via: where, method: how),
                                     details: { "via" => via, "method" => method, "ip" => ip.to_s, "device" => fam },
                                     auditable: user)
  rescue StandardError => e
    log(e, "login user=#{user&.id}")
  end

  # --- failed_logins ------------------------------------------------------------------------------------------

  # Senha ou código errado. Conta pelo e-mail (exista ou não a conta: o tempo é o mesmo) e pelo IP.
  def failed_login!(email:, ip:, via:)
    email = email.to_s.strip.downcase
    user = User.find_by(email: email) if email.present?
    home = single_tenant # sempre consultado: o tempo não muda com a conta existir ou não
    lim = limits(user&.tenant || home)
    window = lim["failed_logins_window_min"].minutes.to_i
    bucket = Time.current.to_i / window
    by_email = email.present? && bump("secwatch/fail/e/#{mark('email', email)}/#{bucket}", window) == lim["failed_logins_limit"]
    by_ip = ip.present? && bump("secwatch/fail/ip/#{mark('ip', ip)}/#{bucket}", window) == lim["failed_logins_limit"]
    return unless by_email || by_ip

    details = { "via" => via, "ip" => ip.to_s, "count" => lim["failed_logins_limit"], "window_min" => lim["failed_logins_window_min"] }
    if by_email && user
      failed_alert!(user.tenant, user, details, "#{user.id}:#{bucket}")
    elsif by_ip && home # pelo IP (e-mail inexistente ou várias contas): só no servidor de uma instalação
      failed_alert!(home, nil, details, "ip:#{mark('ip', ip)}:#{bucket}")
    else
      Rails.logger.warn("[security] #{lim['failed_logins_limit']} falhas de login em #{lim['failed_logins_window_min']} min (#{by_email ? 'e-mail' : 'IP'}; sem aviso)")
    end
  rescue StandardError => e
    log(e, "failed_login")
  end

  def failed_alert!(tenant, user, details, dedup)
    args = { n: details["count"], min: details["window_min"], ip: details["ip"], via: I18n.t("security.watch.via.#{details['via']}") }
    alert!(tenant, "failed_logins", person: user, dedup: dedup, details: details, auditable: user,
                                    title: I18n.t("security.watch.failed_logins.title"),
                                    body: user ? I18n.t("security.watch.failed_logins.body", name: user.name, **args) : I18n.t("security.watch.failed_logins.body_ip", **args),
                                    self_body: I18n.t("security.watch.failed_logins.body_self", **args))
  end

  # A única instalação do servidor (a casa); nil com várias (instância de demonstração).
  def single_tenant
    Tenant.count == 1 ? Tenant.first : nil
  end

  # --- api_key ------------------------------------------------------------------------------------------------

  # Chave usada (antes do touch_usage!: `last_used_at` é o uso anterior).
  def api_key_used!(key, ip:, last_used_at:)
    net = network(ip) || ip.to_s
    digest = mark("key", net)
    nets = Array(key.security_networks)
    known = nets.include?(digest)
    key.update_column(:security_networks, ([ digest ] + (nets - [ digest ])).first(MAX_MARKS)) unless nets.first == digest # rubocop:disable Rails/SkipsModelValidations
    tenant = key.user.tenant
    idle_days = limits(tenant)["api_key_idle_days"]
    details = { "key" => key.name, "ip" => ip.to_s }
    if last_used_at && last_used_at < idle_days.days.ago
      days = ((Time.current - last_used_at) / 1.day).floor
      alert!(tenant, "api_key", dedup: "#{key.id}:idle:#{Time.current.to_date}", details: details.merge("reason" => "idle", "days" => days), auditable: key,
                                title: I18n.t("security.watch.api_key.title"),
                                body: I18n.t("security.watch.api_key.body_idle", name: key.name, days: days, ip: ip))
    end
    return if nets.empty? || known # primeiro uso (ou chave de antes do vigia): só aprende a rede

    alert!(tenant, "api_key", dedup: "#{key.id}:#{digest}", details: details.merge("reason" => "network"), auditable: key,
                              title: I18n.t("security.watch.api_key.title"),
                              body: I18n.t("security.watch.api_key.body_network", name: key.name, ip: ip))
  rescue StandardError => e
    log(e, "api_key key=#{key&.id}")
  end

  # --- command_burst ------------------------------------------------------------------------------------------

  # Comando em ponto crítico (Points::Command). Automação não conta. Autor = a chave (X-Api-Key) ou a pessoa.
  def command!(point, source:, user:, key: Current.service_api_key)
    return if source.to_s == "automation" || point.risk != "critical"

    author = key ? "key:#{key.id}" : (user && "user:#{user.id}")
    return unless author

    tenant = point.site.tenant
    lim = limits(tenant)
    window = lim["command_burst_window_s"]
    bucket = Time.current.to_i / window
    return unless bump("secwatch/cmd/#{author}/#{bucket}", window) == lim["command_burst_limit"]

    who = key ? I18n.t("security.watch.command_burst.key", name: key.name) : user.name
    alert!(tenant, "command_burst", dedup: "#{author}:#{bucket}", auditable: key || user,
                                    details: { "author" => key ? "key" : "user", "key" => key&.name, "count" => lim["command_burst_limit"], "window_s" => window }.compact,
                                    user_id: user&.id,
                                    title: I18n.t("security.watch.command_burst.title"),
                                    body: I18n.t("security.watch.command_burst.body", who: who, n: lim["command_burst_limit"], s: window))
  rescue StandardError => e
    log(e, "command point=#{point&.id}")
  end

  # --- comum --------------------------------------------------------------------------------------------------

  def bump(key, window) = Rails.cache.increment(key, 1, expires_in: window + 60).to_i

  # Aviso sem `user` (dono e administradores) + AuditEvent; `person` não administradora recebe o dela também.
  # dedup repetido = nada de novo (nem aviso nem AuditEvent).
  def alert!(tenant, rule, title:, body:, dedup:, details:, auditable: nil, person: nil, self_body: nil, user_id: nil)
    ActsAsTenant.with_tenant(tenant) do
      data = { "tag" => "seguranca:#{rule}", "url" => URLS.fetch(rule) }
      sent = Notifier.notify!(kind: "sistema", title: title, body: body, data: data, dedup_key: "security:#{rule}:#{dedup}")
      next unless sent

      AuditEvent.create!(tenant_id: tenant.id, user_id: person&.id || user_id, action: "security.#{rule}",
                         auditable_type: auditable&.class&.name || "Tenant", auditable_id: auditable&.id || tenant.id, details: details)
      if person && !person.admin? && self_body
        Notifier.notify!(kind: "sistema", user: person, title: title, body: self_body, data: data.merge("url" => "/configuracoes/seguranca"),
                         dedup_key: "security:#{rule}:#{dedup}:#{person.id}")
      end
      sent
    end
  end

  def log(error, what)
    Rails.logger.warn("[security] vigia falhou (#{what}): #{error.class}: #{error.message.to_s.truncate(200)}")
    nil
  end
end
