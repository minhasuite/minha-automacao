class Rack::Attack
  Rack::Attack.cache.store = Rails.cache

  # IP do contador = o `remote_ip` do ActionDispatch (o X-Forwarded-For só vale vindo de TRUSTED_PROXIES:
  # TrustedProxyHeaders e config/application.rb). O `ip` do Rack confia em todo IP privado: pela LAN, cada pedido
  # forjava um IP.
  class Request < ::Rack::Request
    def remote_ip = ActionDispatch::Request.new(env).remote_ip.to_s
  end

  throttle("logins/ip", limit: 5, period: 1.minute) do |req|
    req.remote_ip if req.path == "/api/v1/auth/login" && req.post?
  end

  throttle("signup/ip", limit: 5, period: 1.minute) do |req|
    req.remote_ip if req.path == "/api/v1/auth/signup" && req.post?
  end

  throttle("google/ip", limit: 10, period: 1.minute) do |req|
    req.remote_ip if req.path == "/api/v1/auth/google" && req.post?
  end

  # Entrar numa empresa é adivinhar um código: teto apertado.
  throttle("company_join/ip", limit: 5, period: 5.minutes) do |req|
    req.remote_ip if req.path == "/api/v1/company/join" && req.post?
  end

  # Esqueci a senha: por IP (o controller ainda limita 3/h por e-mail).
  throttle("password_forgot/ip", limit: 5, period: 15.minutes) do |req|
    req.remote_ip if req.path == "/api/v1/auth/password/forgot" && req.post?
  end

  throttle("password_reset/ip", limit: 10, period: 15.minutes) do |req|
    req.remote_ip if req.path == "/api/v1/auth/password/reset" && req.post?
  end

  # Entrar na TV (minha-automacao-app#35): pedir código, consultar (a TV pergunta a cada 5 s; folga para mais de uma
  # TV na mesma rede) e confirmar, que é adivinhar o código de 8 caracteres: o teto apertado vale para o approve, o
  # lookup e o POST da tela /tv, somados.
  throttle("tv_start/ip", limit: 10, period: 1.minute) do |req|
    req.remote_ip if req.path == "/api/v1/auth/tv/start" && req.post?
  end

  throttle("tv_poll/ip", limit: 30, period: 1.minute) do |req|
    req.remote_ip if req.path == "/api/v1/auth/tv/poll" && req.post?
  end

  # O GET /tv com ?codigo= também consulta o código (mostra o nome da TV): entra na mesma conta.
  TV_DECIDE = [ [ "/api/v1/auth/tv/approve", "POST" ], [ "/api/v1/auth/tv/lookup", "GET" ], [ "/tv", "POST" ] ].freeze
  throttle("tv_decide/ip", limit: 10, period: 5.minutes) do |req|
    req.remote_ip if TV_DECIDE.include?([ req.path, req.request_method ]) || (req.path == "/tv" && req.get? && req.params["codigo"].present?)
  end

  throttle("api/token", limit: 300, period: 1.minute) do |req|
    req.env["HTTP_AUTHORIZATION"] if req.path.start_with?("/api/v1/") && req.env["HTTP_AUTHORIZATION"].present?
  end

  # Alexa (F9): troca de token (adivinhar código/segredo) e diretivas.
  throttle("oauth_token/ip", limit: 20, period: 1.minute) do |req|
    req.remote_ip if req.path == "/oauth/token" && req.post?
  end

  throttle("alexa/ip", limit: 120, period: 1.minute) do |req|
    req.remote_ip if req.path == "/alexa/smart_home" && req.post?
  end

  # O mesmo corpo vale para o código do 2FA travado por pessoa (Api::V1::AuthController, Mfa::Attempts).
  RATE_LIMITED_BODY = { error: { code: "rate_limited", message: "Muitas requisições, tente de novo em instantes." } }.to_json.freeze

  self.throttled_responder = lambda do |_request|
    [ 429, { "Content-Type" => "application/json" }, [ RATE_LIMITED_BODY ] ]
  end
end
