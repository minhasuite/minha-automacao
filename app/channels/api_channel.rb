# API WebSocket (ondaA2 A17): comandos do `WsApi` pelo /cable (mesma
# conexão da web e do app: cookie ou `?access_token=`). Cada local tem no
# máximo duas escutas por conexão (pontos e eventos de automação); as
# assinaturas da pessoa (`subscribe_events`) só filtram o que chega. As escutas
# abertas são conferidas de novo a cada RECHECK: local em que a pessoa perdeu o
# papel (vencido ou tirado), ou pessoa desativada, e a escuta para.
class ApiChannel < ActionCable::Channel::Base
  RECHECK = 1.minute

  periodically :recheck_access!, every: RECHECK

  def subscribed
    @subs = {}
    @streams = Set.new
    @stream_names = {}
  end

  # data: {"action" => "command", "id" => 1, "type" => "ping", ...}
  # A pessoa é relida a cada comando: desativada (ou removida) depois de conectar
  # não comanda nem lê mais nada; papel de empresa rebaixado vale na hora.
  def command(data)
    user = User.find_by(id: current_user.id)
    return transmit(WsApi.refused(data["id"])) if user.nil? || user.disabled?

    transmit(WsApi.handle(WsApi::Ctx.new(user: user, channel: self), data.except("action")))
  end

  def subscribe_events(id, site, type)
    raise WsApi::Error.new(:invalid, "id required") if id.nil?
    raise WsApi::Error.new(:invalid, "id already in use") if @subs.key?(id)

    @subs[id] = { site_id: site.id, type: type.to_s }
    listen(site)
  end

  def unsubscribe_events(id) = @subs.delete(id)

  # Para a escuta (e as assinaturas) dos locais em que a pessoa não tem mais papel.
  def recheck_access!
    return if @streams.empty?

    user = User.find_by(id: current_user.id)
    lost = @streams.reject do |site_id|
      user && !user.disabled? && ActsAsTenant.with_tenant(user.tenant) { Site.find_by(id: site_id)&.role_for(user) }
    end
    lost.each { |site_id| forget(site_id) }
  end

  private

  def forget(site_id)
    @subs.delete_if { |_id, s| s[:site_id] == site_id }
    @streams.delete(site_id)
    @stream_names.delete(site_id).to_a.each { |name| stop_stream_from(name) }
  end

  def listen(site)
    return unless @streams.add?(site.id)

    # Pontos: o mesmo aviso dos painéis (Turbo, só o id); sem escrita a mais no Solid Cable.
    points, events = @stream_names[site.id] = [ "#{site.to_gid_param}:points", WsApi.events_stream(site.id) ]
    stream_from(points, ->(msg) { point_changed(site.id, msg) })
    stream_from(events, ->(ev) { deliver(site.id, ev["event_type"], ev) }, coder: ActiveSupport::JSON)
  end

  def point_changed(site_id, msg)
    id = msg.to_s[/target=\\?"([0-9a-f-]{36})\\?"/, 1] or return
    state = ActsAsTenant.with_tenant(current_user.tenant) { Point.find_by(id: id)&.then { |p| WsApi.state(p) } } or return
    deliver(site_id, "state_changed", WsApi.event("state_changed", state, site_id))
  end

  def deliver(site_id, type, event)
    @subs.each do |id, s|
      next unless s[:site_id] == site_id && (s[:type] == "*" || s[:type] == type)

      transmit({ "id" => id, "type" => "event", "event" => event })
    end
  end
end
