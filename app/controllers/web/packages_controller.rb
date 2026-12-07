module Web
  # Loja de pacotes do local (Pacote 3, Packages): instalar por URL com
  # pré-visualização, ver o que entrou, procurar versão nova e remover.
  # Ver: qualquer papel; instalar, atualizar e remover: técnico ou dono.
  class PackagesController < ApplicationController
    def index
      @site = Site.find(params[:site_id])
      authorize_site!(@site, :view)
      @packages = @site.packages.ordered
      @tab = params[:tab] == "explorar" ? "explore" : "installed"
      return unless @tab == "explore"

      # Aba "Explorar": o catálogo (Packages::Catalog); instalar segue pela prévia de sempre.
      @catalog = Packages::Catalog.call
      @tags = @catalog.entries.flat_map(&:tags).tally.sort_by { |t, n| [ -n, t ] }.first(12).map(&:first)
      @entries = Packages::Catalog.search(@catalog.entries, q: params[:q], tag: params[:tag])
      @installed = @packages.to_h { |pk| [ pk.key, pk ] }
    end

    def show
      load_package(:view)
    end

    # URL → manifesto validado e o plano (o que entra), sem gravar nada. O
    # botão Instalar da prévia volta aqui com `install` (o app, pela tela do
    # servidor, envia o formulário sempre para o `action`).
    def preview
      return install if params[:install].present?

      @site = Site.find(params[:site_id])
      authorize_site!(@site, :manage)
      @url = params[:url].to_s.strip
      @manifest, @source = Packages.fetch(@url)
      @existing = @site.packages.find_by(key: @manifest["key"])
      plan!(@existing)
      render :preview
    rescue Packages::Error => e
      redirect_to site_packages_path(@site, url: @url), alert: e.message
    end

    def install
      @site = Site.find(params[:site_id])
      authorize_site!(@site, :manage)
      manifest, source = Packages.fetch(params[:url])
      package = Packages.install!(@site, manifest, source, fields: given_fields)
      redirect_to package_path(package), notice: [ t("packages.flash.installed", name: package.name, version: package.version), *package.warnings ].join(" ")
    rescue Packages::Error, ActiveRecord::RecordInvalid => e
      redirect_to site_packages_path(@site, url: params[:url]), alert: e.message.truncate(300)
    end

    # Procura versão nova e mostra o plano da atualização.
    def check
      load_package(:manage)
      @manifest, @source, @newer = Packages.check(@package)
      plan!(@package)
      @existing = @package
      @url = @package.source_url
      render :preview
    rescue Packages::Error => e
      redirect_to package_path(@package), alert: e.message
    end

    # issues#162: o local como kit (Packages::KitExport). Sem escolha = tudo;
    # a página mostra o que vai junto, os papéis, o que preencher e os avisos.
    def export
      @site = Site.find(params[:site_id])
      authorize_site!(@site, :manage)
      @choices = Packages::KitExport.choices(@site)
      @result = kit_result
    end

    def download
      @site = Site.find(params[:site_id])
      authorize_site!(@site, :manage)
      @result = kit_result
      return send_data(@result.json, filename: @result.filename, type: :json) if @result.ok?

      @choices = Packages::KitExport.choices(@site)
      flash.now[:alert] = @result.error
      render :export, status: :unprocessable_content
    end

    def destroy
      load_package(:manage)
      Packages.uninstall!(@package)
      redirect_to site_packages_path(@site), notice: t("packages.flash.removed", name: @package.name)
    end

    private

    # Kits (issues#129): o de-para, os erros e o plano, sem gravar nada.
    # Trocar um papel volta aqui pela prévia com os valores (`fields_sent`);
    # "Sugerir com IA" volta aqui com `ai_suggest` (issues#151).
    def plan!(package)
      @kit = Packages.kit(@site, @manifest, package, given_fields)
      @ai_available = @kit.any? && Packages::KitSuggest.available?(@site)
      suggest_with_ai! if params[:ai_suggest].present? && @kit.any?
      @ai_marked = ai_marked
      @errors = Packages.errors(@manifest, @site, @kit)
      @plan = Packages.preview(@site, @manifest, package, @kit)
    end

    # "Sugerir com IA" (issues#151): a IA escolhe entre as opções de cada papel; nada é gravado.
    def suggest_with_ai!
      result = Packages::KitSuggest.call(@kit)
      @kit.ai = result.picks
      @ai_notice = result.notice
      @ai_count = result.picks.size if result.ok?
    end

    # Papéis com o selo "Sugerido pela IA": os desta volta e os de uma volta anterior que a pessoa não trocou
    # (`ai_marks` vem do formulário, {papel → ids separados por vírgula}). Ids ordenados: em `points` a IA pode
    # devolver numa ordem e os checkboxes voltarem em outra.
    def ai_marked
      marks = params[:ai_marks].respond_to?(:to_unsafe_h) ? params[:ai_marks].to_unsafe_h : {}
      @kit.roles.filter_map do |r|
        now = helpers.ai_mark(@kit.values[r.key])
        r.key if now.present? && (@kit.origin(r) == "ia" || helpers.ai_mark(marks[r.key].to_s.split(",")) == now)
      end
    end

    # nil = a tela ainda não mostrou o de-para (valem o guardado e as sugestões).
    def given_fields
      return nil if params[:fields_sent].blank?

      raw = params[:fields]
      raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : {}
    end

    # Escolha da tela: `types[]` (tipos marcados) e `ids[<tipo>][]` (registros); `sent` = veio da tela.
    def kit_result
      return Packages::KitExport.call(@site) if params[:sent].blank?

      ids = params[:ids].respond_to?(:to_unsafe_h) ? params[:ids].to_unsafe_h : {}
      Packages::KitExport.call(@site, types: Array(params[:types]), ids: ids)
    end

    def load_package(action)
      @package = Package.find(params[:id])
      @site = @package.site
      authorize_site!(@site, action)
    end
  end
end
