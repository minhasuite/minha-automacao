# Salto do aparelho para um painel (minhasuite/issues#411): o ponto escolhido em "Pontos que chamam um painel" acendeu e
# os aparelhos que o têm na lista recebem `panel_jump` no stream só deles ([aparelho, :jump], PointsChannel), com o
# painel, a visão e os segundos. Quem decide é o servidor, aqui, com o valor novo do `Automations.on_change`: liga,
# movimento e porta ao passar a verdadeiro; `event` (campainha, botão) a cada aviso, repetido também. Desligar não
# salta e o valor que volta com a conexão (`fresh` falso) nem chega aqui. Não comanda nada (na sombra sai igual): o
# cliente abre o painel com o papel de quem está logado e volta sozinho depois dos segundos. Linha com ponto ou painel
# apagado é ignorada.
module PanelJumps
  module_function

  def fires?(point, value_was)
    case point.capability
    when "event" then !point.value.nil?
    when "onoff", "motion", "contact" then point.value == true && value_was != true
    else false
    end
  end

  def fire(point, value_was)
    return unless fires?(point, value_was)

    ActsAsTenant.with_tenant(point.tenant) do
      PanelDevice.where("jumps @> ?", [ { point_id: point.id } ].to_json).find_each do |device|
        jump = target(device, point) or next
        Turbo::StreamsChannel.broadcast_action_to(device, :jump, action: :panel_jump, target: device.id, attributes: jump)
      end
    end
  end

  # A primeira linha do ponto no aparelho com o painel ainda no local do ponto.
  def target(device, point)
    lines = Array(device.jumps).select { _1["point_id"] == point.id }
    dashboards = Dashboard.where(id: lines.filter_map { _1["dashboard_id"] }, site_id: point.site_id).index_by(&:id)
    lines.each do |line|
      dash = dashboards[line["dashboard_id"]] or next
      sec = line["seconds"]
      next unless sec.is_a?(Integer) && PanelDevice::JUMP_SECONDS.cover?(sec)

      return { "dashboard-id" => dash.id, "site-id" => dash.site_id, "view" => line["view"].to_s, "seconds" => sec }
    end
    nil
  end
end
