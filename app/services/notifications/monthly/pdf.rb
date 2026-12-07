module Notifications
  module Monthly
    # PDF do relatório do mês para o anexo do e-mail da casa (issues#152): as mesmas partes da tela
    # (`Monthly.build_for_house`, todos os locais), gerado no servidor em Ruby puro (Prawn), sem navegador.
    # Fonte Manrope embutida (vendor/fonts, a mesma da Lista Clara): as fontes padrão do PDF não cobrem
    # todos os acentos do pt/es. Sem ícones nem emoji. Só chamado no job do e-mail, nunca no tick.
    module Pdf
      FONTS = Rails.root.join("vendor/fonts")
      INK = "1F2937"
      MUTED = "6B7280"
      LINE = "E5E7EB"

      module_function

      def filename(month) = "relatorio-#{month.strftime('%Y-%m')}.pdf"

      def render(tenant, month, now = Time.current)
        parts = Monthly.build_for_house(tenant, month, now)
        title = I18n.t("notifications.monthly.print_title", month: Monthly.month_name(month), installation: Monthly.installation_name(tenant))
        doc = Prawn::Document.new(page_size: "A4", margin: 48, info: { Title: title, Producer: "Minha Automação" })
        font(doc)
        header(doc, tenant, title, now)
        parts.any? ? parts.each { |part| section(doc, part) } : doc.text(I18n.t("notifications.monthly.empty"), color: MUTED)
        doc.render
      end

      def font(doc)
        doc.font_families.update("Manrope" => { normal: FONTS.join("Manrope-Regular.ttf").to_s, bold: FONTS.join("Manrope-Bold.ttf").to_s })
        doc.font("Manrope", size: 10)
        doc.fill_color(INK)
      end

      def header(doc, tenant, title, now)
        doc.text I18n.t("notifications.monthly.print_kicker"), size: 9, color: MUTED
        doc.text title, size: 18, style: :bold, leading: 2
        date = I18n.l(now.in_time_zone(Monthly.zone(tenant)).to_date)
        doc.text I18n.t("notifications.monthly.printed_at", date: date), size: 9, color: MUTED
        doc.move_down 10
        doc.stroke_color(LINE)
        doc.stroke_horizontal_rule
        doc.move_down 14
      end

      def section(doc, part)
        doc.text part["label"], size: 12, style: :bold
        doc.move_down 4
        part["lines"].each { |line| doc.indent(10) { doc.text line.to_s, leading: 2 } }
        doc.move_down 14
      end
    end
  end
end
