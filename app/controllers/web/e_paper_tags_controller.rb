module Web
  # Etiquetas (issues#333): as etiquetas e-ink OpenEPaperLink do local numa lista, com prévia desenhada aqui (o
  # navegador nunca fala com o AP), situação, bateria e preço/preço antigo/promoção editáveis na linha (`EPaperTags`).
  # Cada linha é um turbo-frame que se recarrega quando um ponto da etiqueta muda (stream do local, como os painéis);
  # no app (AppScreen) a tela recarrega sozinha enquanto houver etiqueta aguardando.
  class EPaperTagsController < ApplicationController
    include SitePick

    before_action :load_row, except: :index

    def index
      return redirect_to(sites_path) unless pick_site

      load_list
    end

    # Uma linha (o turbo-frame da linha se recarrega por aqui).
    def show = render_row

    def update
      EPaperTags.update!(@row, tag_params, source: "web", user: current_user, authorize: method(:authorize_point!))
      done(t("e_paper_tags.saved"))
    rescue EPaperTags::Invalid => e
      failed(e.errors)
    rescue Points::Command::Error => e
      failed({ "base" => e.message })
    end

    def refresh
      EPaperTags.refresh!(@row, source: "web", user: current_user, authorize: method(:authorize_point!))
      done(t("e_paper_tags.resent"))
    rescue Points::Command::Error => e
      failed({ "base" => e.message })
    end

    # PNG com os valores atuais (o mesmo desenho que vai para a etiqueta). A URL leva a chave dos valores (`v`).
    def preview
      png = Rails.cache.fetch([ "e_paper_tags/preview", @row.id, @row.preview_key ], expires_in: 1.day) { Drivers::OpenEpaperLink.picture(@row.device).png }
      expires_in 10.minutes, public: false
      send_data png, type: "image/png", disposition: "inline"
    end

    private

    def viewer_allowed? = true

    def load_row
      device = Device.find_by!(id: params[:id], driver: EPaperTags::DRIVER, removed_at: nil)
      authorize_site!(device.site, :view)
      @site = device.site
      @row = EPaperTags.rows([ device ]).first
    end

    def load_list
      @reveal = reveal_sensitive?
      @access_points = EPaperTags.access_points(@site)
      @filters = params.permit(:q, :situacao, :integration_id).to_h.compact_blank
      all = EPaperTags.rows(EPaperTags.scope(@site))
      @total = all.size
      rows = EPaperTags.filter(all, q: @filters["q"], situation: @filters["situacao"].presence_in(EPaperTags::SITUATIONS),
                                    integration_id: @filters["integration_id"], reveal: ->(_r) { @reveal })
      @pagy, @rows = pagy_array(rows, limit: 20)
    end

    def authorize_point!(point) = authorize_site!(point.site, :command, risk: point.risk)

    def tag_params = params.fetch(:etiqueta, {}).permit(:price, :old_price, :promo)

    def done(notice)
      @row = EPaperTags.rows([ @row.device.reload ]).first
      return render_row(notice: notice) if turbo_frame_request?

      redirect_to e_paper_tags_path(back_filters), notice: notice, status: :see_other
    end

    def failed(errors)
      return render_row(errors: errors, values: tag_params, status: :unprocessable_content) if turbo_frame_request?

      @errors = { @row.id => errors }
      @values = { @row.id => tag_params }
      params[:site_id] = @site.id
      pick_site
      params.merge!(back_filters)
      load_list
      render :index, status: :unprocessable_content
    end

    def back_filters = params.fetch(:voltar, {}).permit(:q, :situacao, :integration_id, :page, :site_id).to_h.compact_blank

    def render_row(notice: nil, errors: nil, values: nil, status: :ok)
      render partial: "web/e_paper_tags/row", layout: false, status: status,
             locals: { row: @row, reveal: reveal_sensitive?, notice: notice, errors: errors || {}, values: values || {}, role: @site_role, back: back_filters }
    end
  end
end
