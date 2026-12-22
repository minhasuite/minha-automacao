module Api
  module V1
    # Etiquetas e-ink do OpenEPaperLink (issues#333), com a mesma regra da tela Etiquetas (`EPaperTags`):
    #   GET   /e_paper_tags[?site_id=&q=&situacao=&integration_id=&page=]  lista (dos locais que a pessoa/chave vê)
    #   GET   /e_paper_tags/:id                                             uma etiqueta
    #   PATCH /e_paper_tags/:id {price, old_price, promo}                    um comando por campo alterado, um envio só
    #   POST  /e_paper_tags/:id/refresh                                      reenviar (tag_cmd refresh)
    #   GET   /e_paper_tags/:id/preview.png                                  a prévia (PNG desenhado aqui)
    # Pessoa: papel no local (404 fora); editar e reenviar pelo papel x risco de cada ponto. Chave: read lista,
    # command edita e reenvia, só nos locais dela. MAC só para técnico/dono. docs/api-integracoes.md.
    class EPaperTagsController < BaseController
      self.key_actions = { index: "read", show: "read", preview: "read", update: "command", refresh: "command" }

      def index
        sites = visible_sites
        sites = sites.where(id: params[:site_id]) if params[:site_id].present?
        roles = sites.to_a.to_h { |s| [ s.id, s.role_for(current_user) ] }
        rows = EPaperTags.rows(EPaperTags.scope(roles.keys))
        reveal = ->(r) { Sensitive.reveal?(roles[r.site.id]) }
        rows = EPaperTags.filter(rows, q: params[:q], situation: params[:situacao].presence_in(EPaperTags::SITUATIONS),
                                       integration_id: params[:integration_id].presence, reveal: reveal)
        pagy, page = pagy_array(rows)
        render_data(page.map { |r| serialize(r, roles[r.site.id]) },
                    meta: { page: pagy.page, per_page: pagy.limit, count: pagy.count, pages: pagy.pages, next: pagy.next, prev: pagy.prev })
      end

      def show
        load_row
        render_data(serialize(@row, @site_role))
      end

      def update
        load_row
        commands = EPaperTags.update!(@row, params.permit(:price, :old_price, :promo).to_h, source: "api", user: current_user, authorize: method(:authorize_point!))
        reply(commands)
      rescue EPaperTags::Invalid => e
        render_error(:validation_failed, e.message, status: :unprocessable_content, details: e.errors)
      end

      def refresh
        load_row
        reply([ EPaperTags.refresh!(@row, source: "api", user: current_user, authorize: method(:authorize_point!)) ])
      end

      def preview
        load_row
        png = Rails.cache.fetch([ "e_paper_tags/preview", @row.id, @row.preview_key ], expires_in: 1.day) { Drivers::OpenEpaperLink.picture(@row.device).png }
        send_data png, type: "image/png", disposition: "inline"
      end

      private

      def load_row
        device = Device.find_by!(id: params[:id], driver: EPaperTags::DRIVER, removed_at: nil)
        authorize_site!(device.site, :view)
        @row = EPaperTags.rows([ device ]).first
      end

      def authorize_point!(point) = authorize_site!(point.site, :command, risk: point.risk)

      # 202 com os comandos criados; a etiqueta volta já "aguardando".
      def reply(commands)
        row = EPaperTags.rows([ @row.device.reload ]).first
        render_data(serialize(row, @row.site.role_for(current_user)).merge(commands: commands.map { |c| CommandSerializer.new(c).to_h }), status: :accepted)
      end

      def serialize(row, role)
        reveal = Sensitive.reveal?(role)
        { id: row.id, site_id: row.site.id, integration_id: row.device.integration_id, access_point: row.integration&.name,
          name: row.unnamed? && !reveal ? nil : row.device.name, mac: (row.mac if reveal),
          price: row.price.presence, old_price: row.old_price.presence, promo: row.promo?,
          situation: row.situation, battery_v: row.battery, low_battery: row.low_battery? || false,
          confirmed_at: row.confirmed_at&.iso8601, sent_at: row.sent_at&.iso8601, last_seen_at: row.device.last_seen_at&.iso8601,
          redraw_pending: row.redraw_pending?, error: row.error,
          preview_url: "/api/v1/e_paper_tags/#{row.id}/preview.png?v=#{row.preview_key}",
          width: row.device.address["width"], height: row.device.address["height"],
          point_ids: row.points.slice(*EPaperTags::EDITABLE, "refresh", "applied", "battery").transform_values(&:id) }
      end
    end
  end
end
