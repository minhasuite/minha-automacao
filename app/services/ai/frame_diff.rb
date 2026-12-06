module Ai
  # "Pular se o quadro for quase igual ao último enviado" da ação "Pedir à IA" (issues#134). Compara o JPEG que o
  # `Ai::Images.collect` já buscou (nenhuma busca a mais ao go2rtc) com a miniatura do último quadro que foi de fato
  # para a IA, por automação + câmera. Miniatura WIDTH×HEIGHT em cinza; mudou = fração dos pixels cuja diferença
  # passa de CUT (não a média do quadro: uma pessoa pequena na calçada some na média). Pula só se TODAS as câmeras
  # ficarem abaixo do limiar; câmera sem quadro ou sem referência = não pula. A referência mora no Rails.cache
  # (Solid Cache) por TTL e só é trocada quando a IA é chamada (`store!`), para uma mudança lenta não ser pulada
  # para sempre. Roda só quando a ação executa: nada fica em laço, timer ou thread (o HP da casa superaquece).
  class FrameDiff
    WIDTH = 64
    HEIGHT = 36
    CUT = 25 # diferença (0..255) a partir da qual o pixel conta como mudado
    TTL = 24.hours
    DEFAULT_THRESHOLD = 1.0 # % de pixels mudados
    THRESHOLD_RANGE = (0.1..50).freeze

    # Miniatura em cinza do JPEG (WIDTH*HEIGHT bytes, um por pixel).
    def self.thumb(jpeg)
      img = Vips::Image.thumbnail_buffer(jpeg, WIDTH, height: HEIGHT, size: :force)
      img = img.flatten if img.has_alpha?
      img.colourspace(:b_w).extract_band(0).cast(:uchar).write_to_memory
    end

    # Fração (0..1) dos pixels que mudaram entre duas miniaturas; tamanhos diferentes = tudo mudou.
    def self.changed(a, b)
      return 1.0 if a.nil? || b.nil? || a.bytesize != b.bytesize || a.empty?

      x = a.unpack("C*")
      y = b.unpack("C*")
      x.each_index.count { |i| (x[i] - y[i]).abs > CUT }.fdiv(x.size)
    end

    # frames: {id do ponto da câmera → JPEG}; cameras: os ids pedidos na ação.
    def initialize(tenant:, automation:, cameras:, frames:, threshold: nil)
      @scope = "ai-skip:#{tenant.id}:#{automation&.id || 'sem-automacao'}"
      @cameras = Array(cameras).map(&:to_s)
      @frames = frames.transform_keys(&:to_s)
      @threshold = (threshold.presence || DEFAULT_THRESHOLD).to_f
      @thumbs = {}
    end

    # Maior % de pixels mudados entre as câmeras (nil = não dá para pular: falta quadro ou referência).
    def change_pct
      return @change_pct if defined?(@change_pct)

      @change_pct = if @cameras.empty? || @cameras.any? { |id| @frames[id].blank? }
        nil
      else
        refs = @cameras.map { |id| Rails.cache.read(key(id)) }
        refs.any?(&:nil?) ? nil : @cameras.zip(refs).map { |id, ref| self.class.changed(thumb(id), ref) * 100 }.max
      end
    rescue Vips::Error => e
      Rails.logger.warn("[ai] comparação de quadro: #{e.message.truncate(120)}")
      @change_pct = nil
    end

    def same? = !change_pct.nil? && change_pct < @threshold

    # A IA foi chamada: os quadros enviados viram a referência.
    def store!
      @cameras.each { |id| @frames[id].presence && Rails.cache.write(key(id), thumb(id), expires_in: TTL) }
    rescue Vips::Error => e
      Rails.logger.warn("[ai] comparação de quadro: #{e.message.truncate(120)}")
    end

    private

    def key(id) = "#{@scope}:#{id}"
    def thumb(id) = @thumbs[id] ||= self.class.thumb(@frames[id])
  end
end
