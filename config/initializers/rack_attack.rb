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
