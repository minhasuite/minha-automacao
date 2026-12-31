# O formulário de "Pontos que chamam um painel" na tela Aparelhos (minhasuite/issues#411): dá ao f.ss_* um método por
# campo (line_<i>_point_id, line_<i>_target, line_<i>_seconds) e os erros do PanelDevice nesses nomes, para cada erro
# sair embaixo do campo dele. Linha com ponto ou painel que sumiu ganha o erro ao abrir a tela.
class PanelDevice::JumpsForm
  include ActiveModel::Model

  FIELD = /\Aline_(\d+)_(point_id|target|seconds)\z/

  attr_reader :device

  # [known]: {points:, dashboards:} os ids que ainda existem (a tela lê de todos os aparelhos numa consulta).
  def initialize(device, known: nil)
    @device = device
    super()
    device.errors.each do |e|
      key = e.attribute.to_s
      if key == "jumps" then errors.add(:base, e.message)
      elsif (m = key.match(/\Ajump_(\d+)_(point|target|seconds)\z/))
        errors.add(:"line_#{m[1]}_#{m[2] == "point" ? "point_id" : m[2]}", e.message)
      end
    end
    stale(known) if known
  end

  def lines = Array(device.jumps)

  def target(index)
    l = lines[index] or return
    [ l["dashboard_id"], l["view"] ].compact.join("|")
  end

  def stale(known)
    lines.each_with_index do |l, i|
      if l["point_id"] && !known[:points].include?(l["point_id"]) && errors[:"line_#{i}_point_id"].none?
        errors.add(:"line_#{i}_point_id", I18n.t("panel_devices.jumps.errors.gone_point"))
      end
      if l["dashboard_id"] && !known[:dashboards].include?(l["dashboard_id"]) && errors[:"line_#{i}_target"].none?
        errors.add(:"line_#{i}_target", I18n.t("panel_devices.jumps.errors.gone_dashboard"))
      end
    end
  end

  def method_missing(name, *args)
    m = FIELD.match(name.to_s) or return super
    i = m[1].to_i
    case m[2]
    when "target" then target(i)
    when "point_id" then lines.dig(i, "point_id")
    else lines.dig(i, "seconds")
    end
  end

  def respond_to_missing?(name, include_private = false) = FIELD.match?(name.to_s) || super
end
