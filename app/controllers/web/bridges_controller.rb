module Web
  # Pontes de exposição do local (integ): o que cada ponte (Matter…) mostra,
  # com o nome, o pareamento (QR e código que o serviço manda) e a chave do
  # serviço. Mesmo padrão do "Expor para a Alexa". Ver: qualquer papel;
  # mudar e gerar chave: dono do local. Ligar/desligar a ponte no servidor
  # (`@bridge.runner`, ex.: Bridges::MatterService): só o dono da instalação,
  # como em Aplicativos; vira AuditEvent `<ponte>_bridge.on/off`. A chave que
  # isso emite nunca volta para a tela, o flash ou a trilha.
  # Sugestões (issues#118, `Bridges::Suggest`): ?sugerir=1 desenha o formulário
  # com os sugeridos marcados (sem gravar), o nome vem com o nome falado e
  # "Copiar da skill da Alexa" expõe o que a skill já mostra (AuditEvent
  # `bridge.copy_from_alexa`). Tudo no servidor: o app desenha esta tela.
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

    # Copia para a ponte os pontos da skill da Alexa, com o nome que ela já ouve. Crítico e nome
    # repetido ficam de fora, contados na mensagem. Não mexe na skill.
    def copy_alexa
      authorize_site!(@site, :admin)
      exposed = exposures
      plan = Bridges::Suggest.alexa(Bridges.candidates(@bridge, @site), exposed)
      copied = 0
      duplicate = plan[:duplicate].map(&:last)
      # Quem já está na ponte troca de nome primeiro (libera o nome antigo para os novos).
      plan[:copy].sort_by { |p, _| exposed[p.id] ? 0 : 1 }.each do |point, name|
        e = exposed[point.id] || BridgeExposure.new(site: @site, point: point, bridge: @bridge.key)
        e.name = name
        (e.persisted? && !e.changed?) || e.save ? copied += 1 : duplicate << name
      end
      critical = plan[:critical].map(&:name)
      AuditEvent.create!(tenant_id: current_user.tenant_id, user_id: current_user.id, action: "bridge.copy_from_alexa", auditable_type: "Bridge",
                         details: { bridge: @bridge.key, site_id: @site.id, copied: copied, critical: critical.size, duplicate: duplicate.size })
      redirect_to site_bridge_path(@site, @bridge.key), notice: copy_message(copied, critical, duplicate)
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

    def copy_message(copied, critical, duplicate)
      left = []
      left << t("bridges.copy.left_critical", count: critical.size, names: critical.first(3).to_sentence) if critical.any?
      left << t("bridges.copy.left_duplicate", count: duplicate.size, names: duplicate.first(3).to_sentence) if duplicate.any?
      [ t("bridges.copy.done", count: copied), (t("bridges.copy.left", list: left.to_sentence) if left.any?) ].compact.join(" ")
    end

    def load
      @site = Site.find(params[:site_id])
      @bridge = Bridges[params[:key]] or raise ActiveRecord::RecordNotFound
    end

    def exposures = BridgeExposure.where(site: @site, bridge: @bridge.key).includes(:point).index_by(&:point_id)

    def prepare
      @items = Bridges.candidates(@bridge, @site)
      @exposed = exposures
      @status = Bridges.status(@bridge, current_user.tenant)
      @runner_state = @bridge.runner&.state(current_user.tenant, @status)
      @names = Bridges::Suggest.names(@items, @exposed)
      @suggested = params[:sugerir] == "1" && can?(:admin) ? Bridges::Suggest.points(@items) : Set.new
      @alexa_plan = Bridges::Suggest.alexa(@items, @exposed)
    end
  end
end
