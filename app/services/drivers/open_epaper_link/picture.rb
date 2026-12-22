module Drivers
  class OpenEpaperLink
    # Imagem da etiqueta de gôndola desenhada no servidor (issues#317, teste com hardware de 21/12/2026): as fontes do
    # AP não têm "R", "$", vírgula nem acento, então o desenho por JSON escrevia o preço errado. Aqui o texto sai em
    # DejaVu Sans Bold (fonts-dejavu-core, já na imagem de produção) pelo libvips (ruby-vips, já no Gemfile), na
    # resolução exata da etiqueta e com cada pixel em branco, preto ou na cor de destaque da etiqueta (vermelho ou
    # amarelo, pela `colortable` do tipo): cada elemento é uma máscara suavizada cortada em 50%, pintada por cima da
    # anterior. Sem cinza e sem pontilhado; o AP recebe com `dither=0`.
    #
    # Layout fixo: nome no topo; preço em destaque no meio ("R$" menor ao lado do valor grande, na cor de destaque);
    # linha; rodapé com o selo "Promoção" e o preço antigo riscado (com Promoção ligada) e a data da atualização à
    # direita. Margem de baixo de pelo menos 8 px (em 128 px de altura o rodapé cortava).
    class Picture
      FONT = "DejaVu Sans Bold".freeze
      FONT_FILE = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf".freeze
      WHITE = [ 255, 255, 255 ].freeze
      BLACK = [ 0, 0, 0 ].freeze
      BOTTOM = 8
      MONEY = /\A(?:R\$\s*)?(\d[\d.]*(?:,\d{1,2})?)\z/

      # Texto desenhado: o que foi para o vips (conferido nos specs) e onde.
      Text = Struct.new(:text, :color, :x, :y, :width, :height, :size)

      attr_reader :width, :height, :accent, :texts, :boxes, :lines

      # values: {"name", "price", "old_price", "promo"}; accent: [r, g, b] da cor de destaque ou nil (só preto e branco).
      def initialize(width, height, values, accent: nil, date: Date.current)
        @width = width.to_i.positive? ? width.to_i : DEFAULT_SIZE[0]
        @height = height.to_i.positive? ? height.to_i : DEFAULT_SIZE[1]
        @values = values
        @accent = accent.presence
        @date = date
        @texts = []
        @boxes = []
        @lines = []
      end

      # Cores possíveis da imagem (branco, preto e o destaque, se a etiqueta tem).
      def palette = [ WHITE, BLACK, @accent ].compact

      # "12,90" ou "R$ 12,90" → ["R$", "12,90"]; outro texto ("Consulte") vai sem moeda.
      def self.money(value)
        s = value.to_s.squish
        return [ nil, nil ] if s.empty?

        (m = s.match(MONEY)) ? [ "R$", m[1] ] : [ nil, s ]
      end

      # Imagem RGB (Vips::Image) só com as cores da paleta.
      def image
        @label = Vips::Image.black(@width, @height).cast(:uchar)
        layout
        hot = @accent || BLACK
        (@label == 2).ifthenelse(hot, (@label == 1).ifthenelse(BLACK, WHITE)).cast(:uchar).copy(interpretation: :srgb)
      end

      # JPEG para o /imgupload: qualidade 100 e sem subamostragem de cor (borda sem mistura de cor).
      def jpeg = image.jpegsave_buffer(Q: 100, subsample_mode: :off)

      def png = image.pngsave_buffer

      private

      def layout
        pad = (@height * 0.06).round.clamp(4, 16)
        bottom = [ BOTTOM, pad ].max
        name_size = [ @height * 0.15, @width * 0.075 ].min.round.clamp(12, 40)
        foot_size = (name_size * 0.8).round.clamp(10, 32)
        foot_h = foot_size + 6
        foot_y = @height - bottom - foot_h
        rule = [ 1, @height / 100 ].max

        top = pad
        name = @values["name"].to_s.squish
        if name.present?
          t = fit_text(name, name_size, @width - 2 * pad, min: (name_size * 0.75).round)
          put(t, pad, pad, 1)
          top = pad + t[:mask].height
        end
        price(top + 2, foot_y - rule - 4, pad)
        box(0, foot_y - rule - 2, @width, rule, 1)
        footer(foot_y, foot_h, foot_size, pad)
      end

      # Preço no meio: "R$" menor colado ao valor grande, os dois na cor de destaque, centrados na área.
      def price(top, bottom, pad)
        cur, num = self.class.money(@values["price"])
        return if num.nil?

        area_h = bottom - top
        color = @accent ? 2 : 1
        size = (area_h * 1.3).round
        total = gap = 0
        loop do
          @num = text(num, size)
          @cur = text(cur, (size * 0.42).round) if cur
          gap = cur ? (size * 0.06).round + 2 : 0
          total = @num[:mask].width + (cur ? @cur[:mask].width + gap : 0)
          break if (@num[:mask].height <= area_h && total <= @width - 2 * pad) || size <= 10

          size = (size * 0.92).floor
        end
        x = (@width - total) / 2
        y = top + (area_h - @num[:mask].height) / 2
        if cur
          put(@cur, x, y + (@num[:mask].height * 0.08).round, color)
          x += @cur[:mask].width + gap
        end
        put(@num, x, y, color)
      end

      # Rodapé: selo "Promoção" (fundo no destaque, letra branca) e o preço antigo riscado; data à direita.
      def footer(y, h, size, pad)
        date = text(I18n.l(@date, format: "%d/%m"), (size * 0.8).round)
        date_x = @width - pad - date[:mask].width
        put(date, date_x, y + (h - date[:mask].height) / 2, 1)
        return unless @values["promo"] == true

        seal = text("Promoção", size)
        seal_w = seal[:mask].width + 2 * pad
        box(0, y, seal_w, h, @accent ? 2 : 1)
        put(seal, pad, y + (h - seal[:mask].height) / 2, 0)
        cur, num = self.class.money(@values["old_price"])
        return if num.nil?

        x = seal_w + pad
        room = date_x - pad - x
        return if room < size

        # Até a data: em etiqueta estreita ou com preço antigo longo, diminui (e no limite corta) para não sobrepor.
        old = fit_text([ cur, num ].compact.join(" "), size, room, min: (size * 0.7).round)
        oy = y + (h - old[:mask].height) / 2
        put(old, x, oy, 1)
        thick = [ 2, size / 8 ].max
        box(x - 1, oy + old[:mask].height / 2 - thick / 2, old[:mask].width + 2, thick, 1)
        @lines << [ x - 1, oy + old[:mask].height / 2, x + old[:mask].width + 1 ]
      end

      # Máscara do texto (0..255, já suavizada pelo Pango). O texto vai escapado: o vips lê marcação do Pango.
      def text(str, size)
        opts = { font: "#{FONT} #{size}", dpi: 72 }
        opts[:fontfile] = FONT_FILE if File.exist?(FONT_FILE)
        { text: str, size: size, mask: Vips::Image.text(CGI.escapeHTML(str), **opts) }
      end

      # Diminui até caber; no tamanho mínimo, corta com reticências.
      def fit_text(str, size, max_w, min:)
        t = text(str, size)
        while t[:mask].width > max_w && size > min
          size -= 1
          t = text(str, size)
        end
        cut = str
        while t[:mask].width > max_w && cut.length > 1
          cut = cut[0..-2].rstrip
          t = text("#{cut}…", size)
        end
        t
      end

      # Pinta a máscara cortada em 50% com a cor (0 branco, 1 preto, 2 destaque), por cima do que já está.
      def put(t, x, y, color)
        mask = t[:mask].embed(x, y, @width, @height)
        @label = (mask > 127).ifthenelse(color, @label)
        @texts << Text.new(t[:text], color, x, y, t[:mask].width, t[:mask].height, t[:size])
      end

      def box(x, y, w, h, color)
        return if w <= 0 || h <= 0

        mask = (Vips::Image.black(w, h) + 255).cast(:uchar).embed(x, y, @width, @height)
        @label = (mask > 127).ifthenelse(color, @label)
        @boxes << [ x, y, w, h, color ]
      end
    end
  end
end
