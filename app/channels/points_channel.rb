# Turbo Streams de um ponto (`turbo_stream_from point, channel: PointsChannel`)
# ou dos pontos de um local nos dashboards (`turbo_stream_from site, :points`,
# só com o aviso `point_changed` e o id). Além da assinatura do nome do stream
# (Turbo), só assina quem é da empresa e tem papel no local. A assinatura aberta
# é conferida de novo a cada RECHECK: papel vencido ou tirado, ou pessoa
# desativada, e o stream para (segurança, parte 2: docs/seguranca.md).
# Salto do aparelho (minhasuite/issues#411): `turbo_stream_from aparelho, :jump` (o `jump_stream` da API no app) só com
# o `panel_jump`; vale para quem tem papel no local de um dos painéis do aparelho (o fixo ou os de destino dos saltos).
class PointsChannel < Turbo::StreamsChannel
  RECHECK = 1.minute
  SUFFIXES = { ":points" => "Site", ":jump" => "PanelDevice" }.freeze

  periodically :recheck_access!, every: RECHECK

  def subscribed
    name = verified_stream_name_from_params.to_s
    suffix, model = SUFFIXES.find { |s, _| name.end_with?(s) } || [ "", "Point" ]
    gid = GlobalID.parse(name.delete_suffix(suffix))
    return reject unless gid && gid.model_name == model && allowed?(gid)

    @gid = gid
    super
  end

  # Para os streams se a pessoa perdeu o acesso ao local depois de assinar.
  def recheck_access!
    return if @gid.nil? || allowed?(@gid)

    @gid = nil
    stop_all_streams
  end

  private

  def device_sites(device)
    return [] unless device

    ids = [ device.dashboard_id, *Array(device.jumps).map { _1["dashboard_id"] } ].compact
    Site.where(id: Dashboard.where(id: ids).select(:site_id)).to_a
  end

  def allowed?(gid)
    user = User.find_by(id: current_user.id)
    return false if user.nil? || user.disabled?

    ActsAsTenant.with_tenant(user.tenant) do
      case gid.model_name
      when "PanelDevice" then device_sites(PanelDevice.find_by(id: gid.model_id)).any? { |site| site.role_for(user).present? }
      else
        site = gid.model_name == "Site" ? Site.find_by(id: gid.model_id) : Point.find_by(id: gid.model_id)&.site
        site&.role_for(user).present?
      end
    end
  end
end
