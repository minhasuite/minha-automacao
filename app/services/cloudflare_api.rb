require "net/http"
require "json"

# Cliente da API da Cloudflare usado só pela central do integrador (issues#143): cria e mantém o túnel de cada
# instalação na conta da MinhaSuite. Destino fixo (api.cloudflare.com), por isso Net::HTTP direto e não o SafeHttp.
# Ambiente da central: CF_API_TOKEN (só Account › Cloudflare Tunnel: Edit e Zone › DNS: Edit na zona), CF_ACCOUNT_ID,
# CF_ZONE_ID e CF_ZONE_NAME (minhasuite.com). Sem as quatro, a função fica desligada (`configured?`).
#
# Nada daqui vai para log: o token do túnel (resposta de `tunnel_token`) só sai pela resposta do resumo.
module CloudflareApi
  BASE = "https://api.cloudflare.com/client/v4".freeze
  VARS = %w[CF_API_TOKEN CF_ACCOUNT_ID CF_ZONE_ID CF_ZONE_NAME].freeze
  TIMEOUT = 10

  # status = o HTTP da Cloudflare (nil = sem resposta), para quem precisa tolerar 404 ao remover.
  class Error < StandardError
    attr_reader :status

    def initialize(message, status: nil)
      super(message)
      @status = status
    end

    def not_found? = status == 404
  end

  module_function

  def configured? = VARS.all? { |k| ENV[k].present? }
  def zone_name = ENV["CF_ZONE_NAME"].to_s.strip.downcase

  def account = "/accounts/#{ENV.fetch('CF_ACCOUNT_ID')}"
  def zone = "/zones/#{ENV.fetch('CF_ZONE_ID')}"

  # Túnel remotamente gerenciado (a configuração de entrada mora na Cloudflare) → {"id", ...}.
  def create_tunnel(name) = request(:post, "#{account}/cfd_tunnel", { name: name, config_src: "cloudflare" })

  # hostname → http://web:3000 e o 404 para o resto (obrigatório no fim da lista).
  def configure_tunnel(id, hostname, service: "http://web:3000")
    request(:put, "#{account}/cfd_tunnel/#{id}/configurations",
            { config: { ingress: [ { hostname: hostname, service: service }, { service: "http_status:404" } ] } })
  end

  def tunnel_token(id) = request(:get, "#{account}/cfd_tunnel/#{id}/token").to_s

  # Gira o segredo: o token antigo deixa de valer e o novo sai em `tunnel_token`.
  def rotate_secret(id) = request(:patch, "#{account}/cfd_tunnel/#{id}", { tunnel_secret: [ SecureRandom.bytes(32) ].pack("m0") })

  # Conexões ativas (cada cloudflared ligado tem até 4) → Integer.
  def connections(id, timeout: 4)
    Array(request(:get, "#{account}/cfd_tunnel/#{id}/connections", timeout: timeout)).sum { |c| Array(c["conns"]).size }
  end

  # Remove o túnel: derruba as conexões e apaga (um cloudflared ainda ligado impediria o DELETE).
  def delete_tunnel(id)
    request(:delete, "#{account}/cfd_tunnel/#{id}/connections")
    request(:delete, "#{account}/cfd_tunnel/#{id}")
  end

  # Registros da zona com esse nome exato (qualquer tipo).
  def dns_records(name) = Array(request(:get, "#{zone}/dns_records?name=#{ERB::Util.url_encode(name)}"))

  def create_cname(name, tunnel_id)
    request(:post, "#{zone}/dns_records", { type: "CNAME", name: name, content: "#{tunnel_id}.cfargotunnel.com", proxied: true, ttl: 1,
                                            comment: "Minha Automação: acesso remoto pela central do integrador" })
  end

  # Só pelo id gravado pela central: nunca por nome.
  def delete_dns(record_id) = request(:delete, "#{zone}/dns_records/#{record_id}")

  def request(method, path, body = nil, timeout: TIMEOUT)
    uri = URI("#{BASE}#{path}")
    req = Net::HTTP.const_get(method.to_s.capitalize).new(uri, "Authorization" => "Bearer #{ENV.fetch('CF_API_TOKEN')}",
                                                               "Content-Type" => "application/json")
    req.body = JSON.generate(body) if body
    res = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: [ timeout, 5 ].min, read_timeout: timeout) { |h| h.request(req) }
    data = JSON.parse(res.body.presence || "{}")
    return data["result"] if res.is_a?(Net::HTTPSuccess) && data["success"] != false

    raise Error.new(message(data, res.code), status: res.code.to_i)
  rescue SystemCallError, Net::OpenTimeout, Net::ReadTimeout, SocketError, IOError, OpenSSL::SSL::SSLError, JSON::ParserError
    raise Error, I18n.t("integrator.tunnel.errors.unreachable")
  end

  def message(data, code)
    detail = Array(data["errors"]).filter_map { |e| e["message"].presence }.join("; ").truncate(200)
    I18n.t("integrator.tunnel.errors.refused", code: code, detail: detail.presence || "—")
  end
end
