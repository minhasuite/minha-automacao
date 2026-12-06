require "ipaddr"

# IP real do cliente (docs/seguranca.md, parte 4: P1-07). O ActionDispatch::RemoteIp aceita o X-Forwarded-For
# mesmo quando quem conectou não é proxy confiável (ele só tira os confiáveis da lista), e o `ip` do Rack confia
# em todo IP privado. Este middleware roda antes dos dois: se o REMOTE_ADDR não está em TRUSTED_PROXIES, tira
# os cabeçalhos de proxy, e o IP do pedido é o da conexão. Assim, pela LAN, ninguém troca de "IP" no
# rate_limit nem no Rack::Attack; atrás do túnel, do cloudflared e do Caddy (rede do Docker), o cabeçalho vale.
class TrustedProxyHeaders
  HEADERS = %w[HTTP_X_FORWARDED_FOR HTTP_CLIENT_IP HTTP_X_REAL_IP HTTP_FORWARDED].freeze
  DEFAULT = "127.0.0.0/8,::1,172.16.0.0/12".freeze

  # Lista de CIDR de TRUSTED_PROXIES. Vazia ou ausente (o .env.example deixa `TRUSTED_PROXIES=`) = o padrão.
  def self.parse(value)
    (value.presence || DEFAULT).split(/[\s,]+/).compact_blank.map { |cidr| IPAddr.new(cidr) }
  end

  def initialize(app, proxies)
    @app = app
    @proxies = proxies
  end

  def call(env)
    HEADERS.each { |h| env.delete(h) } unless trusted?(env["REMOTE_ADDR"])
    @app.call(env)
  end

  private

  def trusted?(addr)
    ip = IPAddr.new(addr.to_s.split(",").last.to_s.strip)
    @proxies.any? { |proxy| proxy.include?(ip) }
  rescue IPAddr::Error
    false
  end
end
