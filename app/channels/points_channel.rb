# Turbo Streams de um ponto (`turbo_stream_from point, channel: PointsChannel`)
# ou dos pontos de um local nos dashboards (`turbo_stream_from site, :points`,
# só com o aviso `point_changed` e o id). Além da assinatura do nome do stream
# (Turbo), só assina quem é da empresa e tem papel no local. A assinatura aberta
# é conferida de novo a cada RECHECK: papel vencido ou tirado, ou pessoa
# desativada, e o stream para (segurança, parte 2: docs/seguranca.md).
class PointsChannel < Turbo::StreamsChannel
  RECHECK = 1.minute

  periodically :recheck_access!, every: RECHECK

  def subscribed
    name = verified_stream_name_from_params.to_s
    gid = GlobalID.parse(name.delete_suffix(":points"))
    return reject unless gid && gid.model_name == (name.end_with?(":points") ? "Site" : "Point") && allowed?(gid)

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

  def allowed?(gid)
    user = User.find_by(id: current_user.id)
    return false if user.nil? || user.disabled?

    ActsAsTenant.with_tenant(user.tenant) do
      site = gid.model_name == "Site" ? Site.find_by(id: gid.model_id) : Point.find_by(id: gid.model_id)&.site
      site&.role_for(user).present?
    end
  end
end
