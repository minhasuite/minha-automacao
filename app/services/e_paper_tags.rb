# Tela Etiquetas (issues#333): as etiquetas e-ink do OpenEPaperLink (issues#317) numa lista só, com prévia, situação,
# bateria e preço/preço antigo/promoção editáveis na linha. Não há cadastro próprio: cada etiqueta é um aparelho do
# driver `open_epaper_link` e os valores são os pontos dele. Web (`Web::EPaperTagsController`), API
# (`Api::V1::EPaperTagsController`) e o app (a mesma tela pelo AppScreen) usam este módulo.
#
# Editar = um `Points::Command` por ponto alterado (papel x risco de cada ponto checado antes, pelo chamador); o
# debounce do driver (`schedule_redraw`) junta os comandos num desenho e num envio só. Reenviar = "press" no ponto
# Reenviar (`/tag_cmd` refresh).
module EPaperTags
  DRIVER = "open_epaper_link".freeze
  SITUATIONS = %w[applied waiting offline].freeze
  EDITABLE = %w[price old_price promo].freeze
  # Comando que ficou na fila (o job ainda não rodou) conta como "aguardando" por este tempo.
  PENDING_WINDOW = 5.minutes
  # Falha do último comando aparece na linha por este tempo.
  ERROR_WINDOW = 15.minutes

  class Invalid < StandardError
    attr_reader :errors

    def initialize(errors)
      @errors = errors
      super(errors.values.join(" "))
    end
  end

  # Uma etiqueta como a tela mostra.
  Row = Struct.new(:device, :points, :situation, :battery, :confirmed_at, :sent_at, :error, keyword_init: true) do
    def id = device.id
    def site = device.site
    def integration = device.integration
    def mac = Drivers::OpenEpaperLink.mac(device)
    # Sem alias o driver usa o MAC como nome: quem não vê o MAC vê "Etiqueta sem nome".
    def unnamed? = device.name.to_s.casecmp?(mac.to_s)
    def value(field) = points[field]&.value
    def price = value("price").to_s
    def old_price = value("old_price").to_s
    def promo? = value("promo") == true
    def low_battery? = battery && battery < Drivers::OpenEpaperLink::LOW_BATTERY_V
    # Reenviar só fica desligado com um redesenho já agendado (sai em segundos).
    def redraw_pending? = device.address["redraw_at"].present?
    def waiting? = situation == "waiting"
    def point_ids = points.values.map(&:id)

    # Chave da prévia: muda com os valores, o tamanho, a cor e o dia (a data vai no rodapé do desenho).
    def preview_key
      a = device.address
      Digest::SHA256.hexdigest([ Drivers::OpenEpaperLink.values(device).sort, a["width"], a["height"], a["accent"], Date.current.iso8601 ].to_json)[0, 16]
    end
  end

  # Formulário da linha (só para o `ss_form_with`: valores e o erro embaixo do campo).
  class Form
    include ActiveModel::Model
    include ActiveModel::Attributes

    attribute :price, :string
    attribute :old_price, :string
    attribute :promo, :boolean

    def self.for(row, values = {}, errors = {})
      values = values.to_h.stringify_keys
      new(price: values.fetch("price", row.price), old_price: values.fetch("old_price", row.old_price),
          promo: values.key?("promo") ? values["promo"] : row.promo?).tap do |f|
        errors.each { |k, msg| f.errors.add(k.to_sym, msg) unless k.to_s == "base" }
      end
    end

    def persisted? = true
  end

  module_function

  def scope(sites)
    Device.where(site_id: sites, driver: DRIVER, removed_at: nil, disabled: false).includes(:points, :integration, :site).order(:name)
  end

  # Há um access point OpenEPaperLink num local que a pessoa vê (entrada do menu)?
  def any_ap?(user) = Integration.where(site_id: Site.visible_to(user).select(:id), driver: DRIVER).exists?

  def access_points(sites) = Integration.where(site_id: sites, driver: DRIVER).order(:name)

  def rows(devices)
    devices = devices.to_a
    by_device = devices.to_h { |d| [ d.id, d.points.reject(&:disabled).index_by { |p| p.address["field"] } ] }
    ids = by_device.values.flat_map { |h| h.values_at(*Drivers::OpenEpaperLink::FIELDS, "refresh").compact.map(&:id) }
    recent = Command.where(point_id: ids).where(created_at: ERROR_WINDOW.ago..).order(created_at: :desc).select(:point_id, :status, :error, :created_at).to_a
    devices.map do |d|
      pts = by_device[d.id]
      mine = recent.select { |c| pts.values.any? { |p| p.id == c.point_id } }
      row(d, pts, mine)
    end
  end

  def row(device, points, commands)
    applied = points["applied"]
    pending = commands.any? { |c| c.status.in?(%w[pending sent]) && c.created_at > PENDING_WINDOW.ago }
    situation =
      if device.status == "offline" || applied&.quality == "unavailable" then "offline"
      elsif applied&.value != true || pending || device.address["redraw_at"].present? then "waiting"
      else "applied"
      end
    last = commands.first
    sent = device.address["sent_at"].to_i
    Row.new(device: device, points: points, situation: situation,
            battery: points["battery"]&.value&.to_f,
            confirmed_at: (applied.changed_at if applied&.value == true),
            sent_at: (Time.zone.at(sent) if sent.positive?),
            # Falha (ou nova tentativa depois de uma falha) do último comando: AP sem resposta aparece na linha.
            error: (last.error.presence if last&.status.in?(%w[failed pending])))
  end

  # Filtros no servidor (q, situacao, integration_id), combinados. Busca por MAC só para quem vê o MAC (`reveal`:
  # ->(row) { true/false }).
  def filter(rows, q: nil, situation: nil, integration_id: nil, reveal: ->(_r) { false })
    q = q.to_s.strip.downcase
    rows.select do |r|
      next false if situation.present? && r.situation != situation
      next false if integration_id.present? && r.device.integration_id != integration_id
      next true if q.empty?

      (r.device.name.to_s.downcase.include?(q) && (!r.unnamed? || reveal.call(r))) ||
        (reveal.call(r) && r.mac.to_s.downcase.delete(":-").include?(q.delete(":-")))
    end
  end

  # Preço digitado → texto que o desenho reconhece (`Picture::MONEY`, "12,90"); vazio = vazio; nil = inválido.
  # Aceita "12,90", "12.90", "R$ 12,90", "1.234,56", "1234" e "1.234".
  def money(text)
    s = text.to_s.gsub(/\s+/, "").sub(/\AR\$/i, "")
    return "" if s.empty?

    number =
      if s.match?(/\A\d{1,3}(\.\d{3})+,\d{1,2}\z/) || s.match?(/\A\d+,\d{1,2}\z/) then s.delete(".").tr(",", ".")
      elsif s.match?(/\A\d+\.\d{1,2}\z/) || s.match?(/\A\d+\z/) then s
      elsif s.match?(/\A\d{1,3}(\.\d{3})+\z/) then s.delete(".")
      end
    return nil unless number

    int, dec = format("%.2f", BigDecimal(number)).split(".")
    "#{int.reverse.scan(/\d{1,3}/).join('.').reverse},#{dec}"
  end

  # Valores novos: só o que mudou, já normalizado. Erro de valor → Invalid com {campo => mensagem}.
  def changes(row, attrs)
    attrs = attrs.to_h.stringify_keys.slice(*EDITABLE)
    errors = {}
    out = {}
    %w[price old_price].each do |f|
      next unless attrs.key?(f)

      v = money(attrs[f])
      next errors[f] = I18n.t("e_paper_tags.invalid_money", example: "12,90") if v.nil?

      out[f] = v if v != row.value(f).to_s
    end
    if attrs.key?("promo")
      on = ActiveModel::Type::Boolean.new.cast(attrs["promo"]) || false
      out["promo"] = on if on != row.promo?
    end
    raise Invalid, errors if errors.any?

    out.select { |f, _| row.points[f] }
  end

  # Cria um comando por ponto alterado. `authorize` recebe o ponto e levanta se o papel não alcança o risco
  # (todos conferidos antes do primeiro comando). Devolve os comandos.
  def update!(row, attrs, source:, user:, authorize:)
    diff = changes(row, attrs)
    diff.each_key { |f| authorize.call(row.points[f]) }
    diff.map do |f, v|
      point = row.points[f]
      point.capability == "onoff" ? Points::Command.call(point, v ? "on" : "off", nil, source: source, user: user) : Points::Command.call(point, "set", v, source: source, user: user)
    end
  end

  def refresh!(row, source:, user:, authorize:)
    point = row.points["refresh"] or raise Points::Command::Error.new(:not_writable, I18n.t("e_paper_tags.no_refresh"))
    authorize.call(point)
    Points::Command.call(point, "press", nil, source: source, user: user)
  end
end
