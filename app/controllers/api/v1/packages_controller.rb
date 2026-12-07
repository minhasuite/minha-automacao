module Api
  module V1
    # Loja de pacotes (Pacote 3, Packages). Ver: qualquer papel no local;
    # pré-visualizar, instalar, atualizar e remover: técnico ou dono. Nunca
    # executa nada do pacote: os itens viram registros validados.
    class PackagesController < BaseController
      self.key_actions = { index: "read", show: "read", export: "read" }

      def index
        site = Site.find(params[:site_id])
        authorize_site!(site, :view)
        render_data(site.packages.ordered.map { |p| payload(p) })
      end

      def show = render_data(payload(load_package(:view), full: true))

      # POST /sites/:site_id/packages/preview { url, fields?, ai_suggest? } → manifesto, erros,
      # papéis do kit (de-para com sugestão, opções e `origin`: "ia", "palavras" ou null) e plano
      # (`skip` = fica de fora; `reason` = por quê, quando aponta por `items` para um item que ficou
      # de fora). `ai_suggest: true` pede a escolha à IA da instalação (issues#151); sem IA, limite
      # ou falha, fica a sugestão de antes e `ai_notice` diz por quê.
      def preview
        site = Site.find(params[:site_id])
        authorize_site!(site, :manage)
        manifest, source = Packages.fetch(params.require(:url))
        existing = site.packages.find_by(key: manifest["key"])
        kit = Packages.kit(site, manifest, existing, given_fields)
        notice = nil
        if ActiveModel::Type::Boolean.new.cast(params[:ai_suggest]) && kit.any?
          result = Packages::KitSuggest.call(kit)
          kit.ai = result.picks
          notice = result.notice
        end
        render_data({ "source_url" => source, "manifest" => manifest.slice("key", "name", "version", "description", "author"),
                      "installed_version" => existing&.version, "errors" => Packages.errors(manifest, site, kit),
                      "fields" => kit.payload, "ai_notice" => notice, "plan" => Packages.preview(site, manifest, existing, kit) })
      rescue Packages::Error => e
        render_error(:invalid_package, e.message, status: :unprocessable_content)
      end

      # GET /sites/:site_id/kit/export?types[]=&ids[<tipo>][]= (issues#162) →
      # { kit, added: [{type, key, name}], warnings, fill, fields } (o mesmo
      # manifesto que a web baixa; sem filtro, tudo do local). Técnico ou dono;
      # kit acima dos limites do importador = 422.
      def export
        site = Site.find(params[:site_id])
        authorize_site!(site, :manage)
        ids = params[:ids].respond_to?(:to_unsafe_h) ? params[:ids].to_unsafe_h : nil
        types = params.key?(:types) ? Array(params[:types]) : nil
        result = Packages::KitExport.call(site, types: types, ids: ids)
        return render_error(:invalid_kit, result.error, status: :unprocessable_content) unless result.ok?

        render_data({ "kit" => result.kit, "added" => result.added, "warnings" => result.warnings, "fill" => result.fill, "fields" => result.roles })
      end

      def create
        site = Site.find(params[:site_id])
        authorize_site!(site, :manage)
        manifest, source = Packages.fetch(params.require(:url))
        render_data(payload(Packages.install!(site, manifest, source, fields: given_fields), full: true), status: :created)
      rescue Packages::Error, ActiveRecord::RecordInvalid => e
        render_error(:invalid_package, e.message, status: :unprocessable_content)
      end

      # PATCH /packages/:id { fields? } → busca a fonte de novo e instala a versão
      # de lá, com o de-para guardado (e os papéis novos que vierem em `fields`).
      def update
        package = load_package(:manage)
        manifest, source = Packages.fetch(package.source_url)
        render_data(payload(Packages.install!(package.site, manifest, source, fields: given_fields), full: true))
      rescue Packages::Error, ActiveRecord::RecordInvalid => e
        render_error(:invalid_package, e.message, status: :unprocessable_content)
      end

      def destroy
        Packages.uninstall!(load_package(:manage))
        head :no_content
      end

      private

      # `fields` {papel → id do ponto, lista de ids ou id da área}; sem ele, o comportamento de antes.
      def given_fields
        raw = params[:fields]
        raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : nil
      end

      def load_package(action)
        package = Package.find(params[:id])
        authorize_site!(package.site, action)
        package
      end

      def payload(p, full: false)
        h = { "id" => p.id, "site_id" => p.site_id, "key" => p.key, "name" => p.name, "version" => p.version, "source_url" => p.source_url,
              "description" => p.manifest["description"], "items" => p.installed.size, "updated_at" => p.updated_at.iso8601 }
        full ? h.merge("installed" => p.installed, "manifest" => p.manifest, "field_values" => p.field_values, "warnings" => p.warnings) : h
      end
    end
  end
end
