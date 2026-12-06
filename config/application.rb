require_relative "boot"

require "rails"
require "ipaddr"
require_relative "../lib/middleware/trusted_proxy_headers"
# Pick the frameworks you want:
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
require "active_storage/engine"
require "action_controller/railtie"
require "action_mailer/railtie"
# require "action_mailbox/engine"
# require "action_text/engine"
require "action_view/railtie"
require "action_cable/engine"
# require "rails/test_unit/railtie"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module MinhaAutomacao
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets tasks middleware])

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # Padrão da suíte: pt-BR e America/Sao_Paulo ("hoje" e "vence em 3 dias"
    # são datas do Brasil, não do servidor em UTC). O banco grava em UTC.
    config.time_zone = "America/Sao_Paulo"
    config.i18n.default_locale = :"pt-BR"
    # Produto: telas em pt-BR, en e es (config/locales/web.*.yml; a pessoa
    # escolhe, o padrão é o idioma do navegador). Chave nova = nos três.
    config.i18n.available_locales = [ :"pt-BR", :en, :es ]
    config.i18n.fallbacks = [ :en ]

    # UUID em toda tabela (inclusive as do Active Storage).
    config.generators.orm :active_record, primary_key_type: :uuid

    # db/structure.sql (não schema.rb): `readings` é particionada por mês e o
    # schema.rb não sabe descrever partição.
    config.active_record.schema_format = :sql

    # IP real do cliente (docs/remote-access.md, docs/seguranca.md parte 4): só os proxies desta lista podem
    # dizer o IP pelo X-Forwarded-For. Padrão: loopback + 172.16.0.0/12 (rede do Docker, por onde chegam o túnel
    # SSH pela porta publicada, o cloudflared e o Caddy da VPS). 10/8 e 192.168/16 (LAN) não são proxy: quem
    # acessa direto pela rede da casa não troca de "IP" no rate_limit nem no Rack::Attack.
    config.action_dispatch.trusted_proxies =
      ENV.fetch("TRUSTED_PROXIES", "127.0.0.0/8,::1,172.16.0.0/12").split(/[\s,]+/).compact_blank.map { |cidr| IPAddr.new(cidr) }
    # O RemoteIp do Rails aceita o cabeçalho mesmo de quem não é proxy: sem proxy confiável, ele sai antes.
    config.middleware.insert_before ActionDispatch::RemoteIp, TrustedProxyHeaders, config.action_dispatch.trusted_proxies

    # Monolito: web (Hotwire, sessão em cookie) e API /api/v1 (ApiToken, sem
    # cookie) no mesmo processo. Api::V1::BaseController herda de
    # ActionController::API.
  end
end
