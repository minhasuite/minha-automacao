module Apps
  # Cliente do supervisor dos aplicativos (supervisor/server.rb, F8g). O Rails
  # nunca fala com o Docker: só com esta API interna, com o token do `.env`.
  # Sem SUPERVISOR_URL (VPS) a tela mostra só o catálogo.
  module Supervisor
    # `status` = código HTTP da resposta do supervisor (nil = fora do ar/sem resposta), para a API repassar o 409.
    # `code`: o motivo que o supervisor mandou (ex.: "arch_unavailable" na atualização, issues#164).
    class Error < StandardError
      attr_reader :status, :code

      def initialize(message = nil, status: nil, code: nil)
        super(message)
        @status = status
        @code = code
      end
    end

    module_function

    def configured? = ENV["SUPERVISOR_URL"].present? && ENV["SUPERVISOR_TOKEN"].present?

    # {chave → status} de todos os apps do catálogo.
    def statuses = request(:get, "/apps").fetch("data").index_by { |s| s["key"] }
    def status(key) = request(:get, "/apps/#{key}").fetch("data")
    def logs(key, lines = 200) = request(:get, "/apps/#{key}/logs?lines=#{lines.to_i}").dig("data", "lines").to_s
    # resto (7.13): app de terceiro leva o manifesto (o supervisor valida de novo).
    def install(key, options:, boot:, watchdog:, manifest: nil) = request(:post, "/apps/#{key}/install", { options:, boot:, watchdog:, manifest: }.compact)
    def configure(key, **body) = request(:put, "/apps/#{key}/config", body)
    def upgrade(key, manifest: nil) = request(:post, "/apps/#{key}/update", ({ manifest: } if manifest))
    def act(key, action) = request(:post, "/apps/#{key}/#{action}")
    def uninstall(key, keep_data:) = request(:delete, "/apps/#{key}?keep_data=#{keep_data ? 1 : 0}")

    def request(method, path, body = nil, timeout: 20)
      raise Error, "Os aplicativos rodam no servidor local." unless configured?

      uri = URI.join(ENV.fetch("SUPERVISOR_URL"), path)
      req = Net::HTTP.const_get(method.to_s.capitalize).new(uri, "Authorization" => "Bearer #{ENV.fetch('SUPERVISOR_TOKEN')}",
                                                                 "Content-Type" => "application/json")
      req.body = body.to_json if body
      res = Net::HTTP.start(uri.host, uri.port, open_timeout: 3, read_timeout: timeout) { |h| h.request(req) }
      data = JSON.parse(res.body.presence || "{}")
      return data if res.is_a?(Net::HTTPSuccess)

      raise Error.new([ data["error"], data["errors"]&.map { |k, v| "#{k}: #{v}" }&.join(", ") ].compact.join(" ").presence || "Supervisor respondeu #{res.code}.",
                      status: res.code.to_i, code: data["code"].presence)
    rescue SystemCallError, Net::OpenTimeout, Net::ReadTimeout, SocketError, JSON::ParserError, IOError
      raise Error, "Supervisor dos aplicativos fora do ar."
    end
  end
end
