module Web
  # Pontes de exposição do local (integ): o que cada ponte (Matter…) mostra,
  # com o nome, o pareamento (QR e código que o serviço manda) e a chave do
  # serviço. Mesmo padrão do "Expor para a Alexa". Ver: qualquer papel;
  # mudar e gerar chave: dono do local. Ligar/desligar a ponte no servidor
  # (`@bridge.runner`, ex.: Bridges::MatterService): só o dono da instalação,
  # como em Aplicativos; vira AuditEvent `<ponte>_bridge.on/off`. A chave que
  # isso emite nunca volta para a tela, o flash ou a trilha.
  class BridgesController < ApplicationController
    before_action :load
    before_action :require_owner!, only: %i[service_on service_off]

    def show
      authorize_site!(@site, :view)
      prepare
    end

    def update
      authorize_site!(@site, :admin)
      by_id = Bridges.candidates(@bridge, @site).to_h { |p, _| [ p.id, p ] }
      exposed = exposures
      errors = params.fetch(:items, {}).to_unsafe_h.filter_map do |id, f|
        point = by_id[id] or next
        e = exposed[id]
        next e&.destroy && nil unless f[:exposed] == "1"

        e ||= BridgeExposure.new(site: @site, point: point, bridge: @bridge.key)
        e.assign_attributes(name: f[:name], risk_confirmed: f[:confirm] == "1")
        next if (e.persisted? && !e.changed?) || e.save

        e.errors.full_messages.to_sentence
      end
      redirect_to site_bridge_path(@site, @bridge.key), **(errors.any? ? { alert: errors.first(3).to_sentence } : { notice: t("bridges.flash.saved") })
    end

    # Chave de integração do serviço (ler e comandar só este local). Aparece uma vez.
    def service_key
      authorize_site!(@site, :admin)
      _, @key = ServiceApiKey.issue(current_user, name: "#{t("bridges.title", name: @bridge.title)} (#{@site.name})", scopes: %w[read command], site_ids: [ @site.id ])
      flash.now[:notice] = t("bridges.flash.key_generated")
      prepare
      render :show
    end

    def service_on = run_service("on") { |runner| runner.enable!(current_user.tenant, current_user) }
    def service_off = run_service("off") { |runner| runner.disable!(current_user.tenant) }

    private

    def run_service(action)
      runner = @bridge.runner or raise ActiveRecord::RecordNotFound
      begin
        yield runner
      rescue runner::Error => e
        return redirect_to(site_bridge_path(@site, @bridge.key), alert: e.message)
      end
      AuditEvent.create!(tenant_id: current_user.tenant_id, user_id: current_user.id, action: "#{@bridge.key}_bridge.#{action}",
                         auditable_type: "Bridge", details: { bridge: @bridge.key, site_id: @site.id })
      redirect_to site_bridge_path(@site, @bridge.key), notice: t("matter_bridge.flash.#{action}")
    end

    def load
      @site = Site.find(params[:site_id])
      @bridge = Bridges[params[:key]] or raise ActiveRecord::RecordNotFound
    end

    def exposures = BridgeExposure.where(site: @site, bridge: @bridge.key).index_by(&:point_id)

    def prepare
      @items = Bridges.candidates(@bridge, @site)
      @exposed = exposures
      @status = Bridges.status(@bridge, current_user.tenant)
      @runner_state = @bridge.runner&.state(current_user.tenant, @status)
    end
  end
end
