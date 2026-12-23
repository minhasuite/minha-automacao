require "net/http"

module Tuya
  # OpenAPI do projeto Tuya IoT (issues#402): o caminho que a API de
  # compartilhamento (login por QR, Tuya::Cloud) não tem, hoje só o IR do ar
  # (Tuya::IrAc). A pessoa cria o projeto no Tuya IoT Platform, liga a conta
  # Smart Life a ele e põe na integração Tuya o Access ID, o Access Secret e a
  # região (credentials cifrados: access_id, access_secret, region; o token
  # fica em `openapi_token`).
  #
  # Assinatura (o "novo" algoritmo da Tuya, o mesmo do tinytuya e do SDK
  # oficial): sign = HMAC-SHA256(secret, client_id [+ access_token] + t + nonce +
  # stringToSign) em maiúsculas, com stringToSign = método \n sha256(corpo) \n
  # (cabeçalhos assinados, vazio) \n caminho?query ordenada.
  #
  # Erros: 429/502/503/504 = Busy (Transient, repete); conexão que não abriu =
  # Error com a causa de conexão (Transient.connect?); resto do 4xx e recusa da
  # Tuya = Error sem repetir. Credencial recusada = Integrations.auth, e a
  # integração guarda `openapi_denied` para a Saúde (Diagnostics::Rules::IrAcCredential).
  # Toda mensagem passa pelo Secrets.sanitize com o id, o secret e o token.
  class OpenApi
    class Error < Integrations::Error; end
    class Busy < Error
      include Transient::Busy
    end

    # Região do projeto → host (o "Data Center" escolhido ao criar o projeto).
    REGIONS = {
      "us" => "https://openapi.tuyaus.com", "us_e" => "https://openapi-ueaz.tuyaus.com",
      "eu" => "https://openapi.tuyaeu.com", "eu_w" => "https://openapi-weaz.tuyaeu.com",
      "in" => "https://openapi.tuyain.com", "sg" => "https://openapi-sg.iotbing.com", "cn" => "https://openapi.tuyacn.com"
    }.freeze
    DEFAULT_REGION = "us".freeze
    KEYS = %w[access_id access_secret region].freeze
    # Códigos da Tuya de credencial ou permissão (token, assinatura, client_id, projeto sem a API ou sem a conta).
    AUTH_CODES = [ 1004, 1005, 1010, 1011, 1106, 2009, 2017, 28_841_002 ].freeze
    TOKEN_CODES = [ 1010, 1011 ].freeze

    def self.configured?(integration)
      s = integration&.secrets || {}
      s["access_id"].present? && s["access_secret"].present?
    end

    # A Tuya recusou a credencial na última tentativa (a Saúde avisa).
    def self.denied?(integration) = integration&.settings.to_h["openapi_denied"] == true

    def self.host(region) = REGIONS.fetch(region.to_s.presence || DEFAULT_REGION, REGIONS[DEFAULT_REGION])

    def self.sign(secret, text) = OpenSSL::HMAC.hexdigest("SHA256", secret.to_s, text).upcase

    def self.string_to_sign(method, path_with_query, body)
      "#{method.to_s.upcase}\n#{Digest::SHA256.hexdigest(body.to_s)}\n\n#{path_with_query}"
    end

    def initialize(integration)
      @integration = integration
      @s = integration.secrets
      raise Integrations.auth(Error.new(I18n.t("tuya_ir.missing"))) unless self.class.configured?(integration)
    end

    # Ar-condicionado IR: estado inteiro numa chamada (power 0/1, mode 0..4, temp, wind 0..3).
    def ac_command(hub, remote, state)
      request(:post, "/v2.0/infrareds/#{seg(hub)}/air-conditioners/#{seg(remote)}/scenes/command", state)
    end

    # Último estado que a Tuya mandou ao ar ({power, mode, temp, wind}); só leitura.
    def ac_status(hub, remote) = request(:get, "/v2.0/infrareds/#{seg(hub)}/remotes/#{seg(remote)}/ac/status")

    def request(method, path, payload = nil, retried: false)
      body = payload.nil? ? "" : payload.to_json
      res = call(method, path, body, token: access_token)
      if res["success"] != true && TOKEN_CODES.include?(res["code"].to_i) && !retried
        @token = nil
        @integration.merge_secrets!("openapi_token" => nil)
        return request(method, path, payload, retried: true)
      end
      check!(res)
      denied!(false)
      res["result"]
    end

    private

    def seg(id) = ERB::Util.url_encode(id.to_s)

    def access_token
      cached = @token || @s["openapi_token"]
      return cached["access_token"] if cached.is_a?(Hash) && cached["expire_at"].to_i > Time.now.to_i + 60

      res = call(:get, "/v1.0/token?grant_type=1", "", token: nil)
      check!(res)
      r = res["result"].to_h
      @token = { "access_token" => r["access_token"], "expire_at" => Time.now.to_i + r["expire_time"].to_i }
      @integration.merge_secrets!("openapi_token" => @token)
      @token["access_token"]
    end

    def call(method, path, body, token:)
      t = (Time.now.to_f * 1000).to_i.to_s
      nonce = SecureRandom.uuid
      text = "#{@s['access_id']}#{token}#{t}#{nonce}#{self.class.string_to_sign(method, path, body)}"
      headers = { "client_id" => @s["access_id"].to_s, "sign" => self.class.sign(@s["access_secret"], text), "t" => t, "nonce" => nonce,
                  "sign_method" => "HMAC-SHA256", "Content-Type" => "application/json" }
      headers["access_token"] = token if token
      http(method, "#{self.class.host(@s['region'])}#{path}", headers, body)
    end

    def http(method, url, headers, body)
      uri = URI(url)
      req = (method == :post ? Net::HTTP::Post : Net::HTTP::Get).new(uri, headers)
      req.body = body if method == :post
      res = Transient.with_retry { Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 10, read_timeout: 30) { |h| h.request(req) } }
      code = res.code.to_i
      if Transient::STATUSES.include?(code)
        raise Busy.new(I18n.t("tuya_ir.http", code: code), status: code, retry_after: Transient.parse_retry_after(res["Retry-After"]))
      end
      raise error(I18n.t("tuya_ir.http", code: code), auth: [ 401, 403 ].include?(code)) unless res.is_a?(Net::HTTPSuccess)

      JSON.parse(res.body)
    rescue SystemCallError, SocketError, Timeout::Error, IOError, OpenSSL::SSL::SSLError, JSON::ParserError => e
      raise Error, I18n.t("tuya_ir.offline", error: e.class.name.demodulize)
    end

    def check!(res)
      return if res["success"] == true

      code = res["code"].to_i
      raise error(I18n.t("tuya_ir.refused", msg: res["msg"].presence || code), auth: AUTH_CODES.include?(code))
    end

    def error(message, auth: false)
      e = Error.new(Secrets.sanitize(message, @s["access_id"], @s["access_secret"], @s.dig("openapi_token", "access_token"), @token&.dig("access_token")))
      return e unless auth

      denied!(true)
      Integrations.auth(e)
    end

    def denied!(flag)
      return if self.class.denied?(@integration) == flag

      @integration.merge_settings!("openapi_denied" => flag)
    end
  end
end
