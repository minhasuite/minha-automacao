require "net/http"

module Portal
  # "Aprenda" e "Novidades" do portal de aulas (www.minhasuite.com/<SITE>/aprenda e /novidades, gerado pelo
  # bin/aprenda do repo minhasuite-site). O manifesto público (<SITE>/videos.json, uns 300 KB) é a fonte única das
  # novidades: publicou no site (com vídeo), aparece aqui. Daqui só sai o resumo de cada novidade publicada, guardado
  # no cache (Solid Cache em produção) por 30 min, para a moldura não chamar o site a cada página. Site fora do ar ou
  # manifesto quebrado: lista vazia por 5 min, e nada aparece (nunca quebra o login nem a tela).
  #
  # Porte do Portal::News do meu-gestor (issues#166). Filtro: a novidade vale para a plataforma dela (`plataforma`:
  # web ou app; ausente ou "todas" = todas) e para os papéis dela (`papeis`: os códigos do User::ROLES: owner, admin,
  # member; ausente ou vazio = todos), comparados com o papel da conta (aqui não há Membership; o papel por local,
  # SiteMembership, não serve, porque a novidade é da conta).
  #
  # Servidor da casa sem internet: MA_OFFLINE=1 não busca nada (lista vazia); sem isso, os timeouts curtos (2 s + 3 s)
  # e o cache de 5 min da falha garantem que o login nunca espera pelo site.
  #
  # O "visto" é da CONTA (users): a novidade é do produto e aparece uma vez para a pessoa. Linha de base = users.news_seen_on (nula = o dia em que a conta
  # nasceu: conta nova não ganha o histórico); depois dela, os slugs vistos em users.news_seen_ids. Não vista = data
  # depois da base e fora dos vistos. Guardar o slug (e não só a data) é o que deixa uma novidade publicada mais tarde
  # no mesmo dia aparecer, e a que o papel escondeu numa empresa aparecer na outra.
  module News
    SITE = "automacao"
    TTL = 30.minutes
    TTL_FAIL = 5.minutes
    DIALOG_MAX = 3
    PLATFORMS = %w[web app].freeze
    ALL_PLATFORMS = [ nil, "", "todas", "all" ].freeze

    Item = Data.define(:id, :title, :summary, :date, :platform, :roles, :video_url, :thumbnail_url, :page_url) do
      def as_json(*) = { id:, title:, summary:, date: date.iso8601, platform:, video_url:, thumbnail_url:, page_url: }

      def for_platform?(name) = ALL_PLATFORMS.include?(platform) || platform == name.to_s

      def for_role?(role)
        return true if roles.empty?

        role.present? && roles.include?(role.to_s)
      end
    end

    module_function

    def base = ENV.fetch("PORTAL_URL", "https://www.minhasuite.com").chomp("/")
    def learn_url = "#{base}/#{SITE}/aprenda/"
    def news_url = "#{base}/#{SITE}/novidades/"
    def manifest_url = "#{base}/#{SITE}/videos.json"
    def cache_key = "portal/news/#{SITE}/v2"

    # Novidades publicadas (com vídeo), da mais nova para a mais antiga (no mesmo dia, na ordem do manifesto).
    def items
      return [] if offline?

      cached = Rails.cache.read(cache_key)
      return cached.map { build(_1) } if cached

      fresh = fetch
      Rails.cache.write(cache_key, fresh || [], expires_in: fresh ? TTL : TTL_FAIL)
      (fresh || []).map { build(_1) }
    end

    # Modo offline da instalação (o mesmo MA_OFFLINE da voz offline): não sai para a internet.
    def offline? = ENV["MA_OFFLINE"].to_s == "1"

    def dates = items.map(&:date)
    def any? = items.any?

    def platform(name) = PLATFORMS.include?(name.to_s) ? name.to_s : "app"

    def relevant(list, platform:, role:)
      list.select { _1.for_platform?(platform) && _1.for_role?(role) }
    end

    def baseline(user) = user.news_seen_on || user.created_at&.to_date || Date.current

    # As não vistas da pessoa na plataforma, filtradas pelo papel da conta, mais novas primeiro.
    def unseen(user, platform:, list: items)
      return [] if user.nil?

      seen = Array(user.news_seen_ids)
      since = baseline(user)
      relevant(list, platform:, role: user.role).select { _1.date > since && !seen.include?(_1.id) }
    end

    def unseen_for(user, platform: "web", list: items) = unseen(user, platform:, list:).size

    # O modal depois de entrar: até 3 (as mais novas), quantas a mais e a página de todas.
    def dialog_for(user, platform:)
      list = unseen(user, platform:)
      shown = list.first(DIALOG_MAX)
      { items: shown, more: list.size - shown.size, total: list.size, all_url: news_url }
    end

    # Fechou o modal: as que ele mostrou (ou, sem ids, todas as não vistas daquela plataforma) ficam vistas.
    def mark_dialog_seen!(user, platform:, ids: nil)
      ids = Array(ids).map(&:to_s).presence || unseen(user, platform:).map(&:id)
      remember!(user, ids)
    end

    # Abriu a página "Novidades" (ela mostra todas): todas as publicadas ficam vistas, de qualquer plataforma.
    def mark_seen!(user)
      remember!(user, items.select { _1.date > baseline(user) }.map(&:id))
    end

    # Guarda os slugs vistos. Só os que o manifesto ainda tem ficam (a lista não cresce para sempre); com o site fora
    # do ar, nada é podado.
    def remember!(user, ids)
      return if user.nil? || ids.empty?

      published = items.map(&:id)
      seen = (Array(user.news_seen_ids) | ids)
      seen &= published if published.any?
      user.update_column(:news_seen_ids, seen) if seen.sort != Array(user.news_seen_ids).sort # rubocop:disable Rails/SkipsModelValidations
    end

    # O que o app (e a moldura) precisam: as duas páginas, se há novidade publicada e quantas a pessoa não viu.
    def summary_for(user, platform: "web")
      list = items
      { learn_url: learn_url, news_url: (news_url if list.any?), latest_news_on: list.first&.date&.iso8601,
        unseen_news: unseen_for(user, platform:, list:) }
    end

    def build(h)
      Item.new(id: h["id"], title: h["title"], summary: h["summary"], date: Date.iso8601(h["date"]), platform: h["platform"],
               roles: Array(h["roles"]), video_url: h["video_url"], thumbnail_url: h["thumbnail_url"], page_url: h["page_url"])
    end

    # O manifesto enxuto (hashes simples, para o cache): só as publicadas com vídeo e data válida.
    def fetch
      uri = URI(manifest_url)
      res = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 2, read_timeout: 3) do |h|
        h.request(Net::HTTP::Get.new(uri, "Accept" => "application/json"))
      end
      unless res.is_a?(Net::HTTPSuccess)
        Rails.logger.warn("[portal] manifesto indisponível (#{manifest_url}): HTTP #{res.code}")
        return nil
      end

      list = Array(JSON.parse(res.body)["novidades"]).each_with_index.filter_map do |n, i|
        next unless n.is_a?(Hash) && n["video"].present? && n["slug"].present?

        date = Date.iso8601(n["data"].to_s) rescue nil # rubocop:disable Style/RescueModifier
        next unless date

        [ i, { "id" => n["slug"].to_s, "title" => n["titulo"].to_s, "summary" => n["resumo"].to_s, "date" => date.iso8601,
               "platform" => n["plataforma"].presence, "roles" => Array(n["papeis"]).map(&:to_s),
               "video_url" => n["video"], "thumbnail_url" => n["miniatura"].presence, "page_url" => n["pagina"].presence } ]
      end
      list.sort_by { |i, h| [ -Date.iso8601(h["date"]).jd, i ] }.map(&:last)
    rescue StandardError => e
      Rails.logger.warn("[portal] manifesto indisponível (#{manifest_url}): #{e.class}: #{e.message}")
      nil
    end
  end
end
