module Integrator
  # Acesso remoto de cada instalação criado pela central (issues#143, opção (a) de docs/remote-access.md): um túnel
  # Cloudflare remotamente gerenciado na conta da MinhaSuite, a regra de entrada hostname → http://web:3000 e o CNAME
  # ma-<nome>.<zona> proxied. O token vai para a instalação na resposta do resumo (`payload`) e o supervisor dela
  # liga o cloudflared (RemoteAccess::IntegratorTunnel). Falha no meio desfaz o que já criou.
  #
  # Regra do subdomínio: <nome> = [a-z0-9] e hífen, 3 a 30, sem hífen no começo, no fim ou duplo; um nível só
  # (cabe no certificado universal); fora da lista RESERVED, de outra instalação e de qualquer registro que já
  # exista na zona. A central só apaga o registro DNS cujo id gravou (tunnel_dns_record_id), nunca por nome.
  module Tunnel
    class Error < StandardError; end

    NAME = /\A[a-z0-9](?:[a-z0-9]|-(?!-))*[a-z0-9]\z/
    LENGTH = (3..30)
    PREFIX = "ma-".freeze
    # <nome> que a central recusa: subdomínios da suíte e palavras de serviço (com ou sem o prefixo, para não
    # parecer oficial: ma-www, ma-api...).
    RESERVED = %w[
      www api app admin central demo casa mail email smtp imap pop ftp ns ns1 ns2 dns vpn ssh status suporte ajuda help docs
      blog loja shop pay pagamento login entrar conta auth sso oauth cdn static assets media img relay tunel tunnel proxy
      teste test staging dev prod root minhasuite suite integrador integrator automacao minhaautomacao minha-automacao
      central-automacao meufinanceiro meupersonal meucultivo meulog analytics minhascompras minhasviagens minhasvendas
      meugestor licencas meutempo videos portal
    ].freeze

    # Situações na tela da central (badge por chave em integrator.tunnel.state.*).
    TONES = { "none" => :muted, "waiting" => :warn, "connected" => :success, "manual" => :info, "other" => :info, "error" => :danger }.freeze

    module_function

    def configured? = CloudflareApi.configured?
    def hostname(name) = "#{PREFIX}#{name}.#{CloudflareApi.zone_name}"

    # Sugestão para o campo: o nome da instalação parametrizado, já no formato.
    def suggest(installation)
      installation.name.to_s.parameterize.gsub(/-+/, "-").first(LENGTH.max).gsub(/\A-+|-+\z/, "")
    end

    # Confere o nome contra o formato, os reservados e as outras instalações (sem rede). → o nome normalizado.
    def check_name!(installation, name)
      name = name.to_s.strip.downcase.delete_prefix(PREFIX)
      raise Error, I18n.t("integrator.tunnel.errors.format") unless LENGTH.cover?(name.size) && name.match?(NAME)
      raise Error, I18n.t("integrator.tunnel.errors.reserved", name: name) if RESERVED.include?(name)

      taken = ActsAsTenant.without_tenant { Installation.where(tunnel_hostname: hostname(name)).where.not(id: installation.id).exists? }
      raise Error, I18n.t("integrator.tunnel.errors.taken", host: hostname(name)) if taken

      name
    end

    # Cria túnel, entrada, DNS e busca o token. Qualquer erro desfaz o criado e vira Error com texto legível.
    def create!(installation, name)
      raise Error, I18n.t("integrator.tunnel.errors.not_configured") unless configured?
      raise Error, I18n.t("integrator.tunnel.errors.exists") if installation.tunnel?

      name = check_name!(installation, name)
      host = hostname(name)
      raise Error, I18n.t("integrator.tunnel.errors.dns_exists", host: host) if CloudflareApi.dns_records(host).any?

      created = {}
      created[:tunnel] = CloudflareApi.create_tunnel("#{PREFIX}#{name}").fetch("id")
      CloudflareApi.configure_tunnel(created[:tunnel], host)
      created[:dns] = CloudflareApi.create_cname(host, created[:tunnel]).fetch("id")
      token = CloudflareApi.tunnel_token(created[:tunnel])
      raise CloudflareApi::Error, I18n.t("integrator.tunnel.errors.no_token") if token.blank?

      installation.update!(tunnel_id: created[:tunnel], tunnel_hostname: host, tunnel_dns_record_id: created[:dns], tunnel_token: token,
                           tunnel_state: nil, tunnel_error: nil, tunnel_checked_at: nil)
      host
    rescue CloudflareApi::Error, KeyError, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
      undo!(created) if created
      raise Error, e.is_a?(KeyError) ? I18n.t("integrator.tunnel.errors.unexpected") : e.message
    end

    # Desfaz na ordem inversa; um erro aqui não esconde o erro original (vai para o log, sem token).
    # Cada passo tenta sozinho: falhar no DNS não deixa o túnel órfão.
    def undo!(created)
      undo_step(created) { CloudflareApi.delete_dns(created[:dns]) } if created[:dns]
      undo_step(created) { CloudflareApi.delete_tunnel(created[:tunnel]) } if created[:tunnel]
    end

    def undo_step(created)
      yield
    rescue CloudflareApi::Error => e
      Rails.logger.warn("[integrador] não deu para desfazer o túnel #{created[:tunnel]}: #{e.message}")
    end

    # Gira o segredo e guarda o token novo; a instalação recebe no próximo resumo.
    def rotate!(installation)
      raise Error, I18n.t("integrator.tunnel.errors.not_configured") unless configured?
      raise Error, I18n.t("integrator.tunnel.errors.none") unless installation.tunnel?

      CloudflareApi.rotate_secret(installation.tunnel_id)
      token = CloudflareApi.tunnel_token(installation.tunnel_id)
      raise Error, I18n.t("integrator.tunnel.errors.no_token") if token.blank?

      installation.update!(tunnel_token: token, tunnel_state: nil, tunnel_error: nil)
    rescue CloudflareApi::Error => e
      raise Error, e.message
    end

    # Apaga o DNS (pelo id gravado) e o túnel; o que já não existe na Cloudflare (404) conta como removido.
    def remove!(installation)
      return unless installation.tunnel?
      raise Error, I18n.t("integrator.tunnel.errors.not_configured") unless configured?

      ignore_missing { CloudflareApi.delete_dns(installation.tunnel_dns_record_id) } if installation.tunnel_dns_record_id.present?
      ignore_missing { CloudflareApi.delete_tunnel(installation.tunnel_id) }
      installation.update!(tunnel_id: nil, tunnel_hostname: nil, tunnel_dns_record_id: nil, tunnel_token: nil, tunnel_state: nil,
                           tunnel_error: nil, tunnel_checked_at: nil)
    rescue CloudflareApi::Error => e
      raise Error, e.message
    end

    def ignore_missing
      yield
    rescue CloudflareApi::Error => e
      raise unless e.not_found?
    end

    # Situação para a página da instalação: as conexões ao vivo na Cloudflare e, se a API falhar, o que a instalação
    # contou no último resumo (stale: true). → {"key", "stale"}
    def situation(installation)
      reported = installation.tunnel_situation
      return { "key" => reported, "stale" => false } unless installation.tunnel? && configured?
      return { "key" => reported, "stale" => false } if %w[manual other].include?(reported)

      n = CloudflareApi.connections(installation.tunnel_id)
      installation.update_columns(tunnel_checked_at: Time.current) # rubocop:disable Rails/SkipsModelValidations
      key = if n.positive? then "connected"
      elsif reported == "error" then "error"
      else "waiting"
      end
      { "key" => key, "stale" => false }
    rescue CloudflareApi::Error
      { "key" => reported, "stale" => true }
    end
  end
end
