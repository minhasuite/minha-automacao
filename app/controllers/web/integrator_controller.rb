module Web
  # Central do integrador (Integrator, só com INTEGRATOR_HUB=1, só o dono): as instalações dos clientes com o
  # semáforo, a página de cada uma (último resumo, gráficos, freio de versão) e o código de registro (issues#142) com
  # o token manual, que aparecem só na resposta da criação ou do "Gerar novo código" (nada de flash/cookie), como as
  # chaves de integração. issues#141: painel de frota (contagem por situação com filtro `?status=`, distribuição por
  # versão) e as ondas Piloto/Todos com a versão liberada de cada uma.
  class IntegratorController < ApplicationController
    ORDER = %w[offline error warn waiting ok].freeze

    before_action :require_owner!
    before_action { raise ActionController::RoutingError, "Not Found" unless Integrator.hub? }
    before_action :set_installation, only: %i[show update destroy code tunnel_create tunnel_rotate tunnel_destroy]

    def index
      @all = Installation.order(:name).to_a.sort_by { |i| [ ORDER.index(i.status) || 9, i.name ] }
      @status = params[:status].presence_in(ORDER)
      @installations = @status ? @all.select { |i| i.status == @status } : @all
      @counts = @all.group_by(&:status).transform_values(&:size)
      @versions = versions(@all)
      @waves = Integrator::Waves::ALL.index_with { |w| wave_info(w) }
      @promotion = Integrator::Promotion.evaluate(@all, days: Integrator::Promotion.days(current_user.tenant))
    end

    # Dias sem falha no beta antes de a beta ficar apta à estável (1 a 30).
    def channels
      if Integrator::Promotion.set_days!(current_user.tenant, params.require(:channels)[:beta_days], user: current_user)
        redirect_to integrator_path, notice: t("integrator.channels_block.saved")
      else
        redirect_to integrator_path, alert: t("integrator.channels_block.invalid", min: Integrator::Promotion::DAYS.min, max: Integrator::Promotion::DAYS.max)
      end
    end

    # Aparelhos homologados (issues#130): só leitura; a fonte é config/homologacao.yml (mudança por PR).
    def devices
      all = Homologacao.entries
      @counts = all.group_by(&:status).transform_values(&:size)
      @status = params[:status].presence_in(Homologacao::STATUSES)
      @q = params[:q].to_s.strip
      @entries = Homologacao.filter(all, status: @status, q: @q)
      @total = all.size
    end

    def show
      @samples = @installation.samples.where(at: 2.days.ago..).order(:at).to_a
      @tunnel = Integrator::Tunnel.situation(@installation)
    end

    def create
      @created, @plain, @code = Installation.create_with_token!(name: params.require(:installation)[:name])
      index
      render :index
    rescue ActiveRecord::RecordInvalid => e
      redirect_to integrator_path, alert: e.record.errors.full_messages.to_sentence
    end

    # Código novo (o anterior deixa de valer). Usado, troca o token: o servidor antigo para de mandar resumo.
    # A resposta é turbo-stream (o ConfirmDialog é o confirm do Turbo; com turbo: false ele não abriria).
    def code
      @code = @installation.generate_code!
      respond_to do |format|
        format.turbo_stream do
          render turbo_stream: [ turbo_stream.update("inst-code-slot", partial: "web/integrator/code", locals: { code: @code, title: t("integrator.code.new_title") }),
                                 turbo_stream.replace("inst-code-card", partial: "web/integrator/code_card", locals: { installation: @installation }) ]
        end
        format.html do
          show
          render :show
        end
      end
    end

    # Nome, observações, o freio de versão, a onda e para quem vão os avisos técnicos.
    def update
      before = @installation.slice(:wave, :technical_alerts_to_integrator)
      @installation.update!(params.require(:installation).permit(:name, :notes, :max_version, :wave, :technical_alerts_to_integrator))
      audit_changes(before)
      redirect_to integrator_installation_path(@installation), notice: t("integrator.flash.saved")
    rescue ActiveRecord::RecordInvalid => e
      redirect_to integrator_installation_path(@installation), alert: e.record.errors.full_messages.to_sentence
    end

    # Versão liberada para a onda (vazio = sem freio da onda).
    def wave
      wave = params[:wave].presence_in(Integrator::Waves::ALL) or raise ActionController::RoutingError, "Not Found"
      version = params.require(:wave_release)[:version]
      if Integrator::Waves.set!(current_user.tenant, wave, version, user: current_user)
        redirect_to integrator_path, notice: t("integrator.waves.saved", wave: t("integrator.waves.names.#{wave}"))
      else
        redirect_to integrator_path, alert: t("integrator.waves.invalid")
      end
    end

    # Apagar a instalação remove antes o túnel e o DNS dela; se a Cloudflare falhar, recusa (sem túnel órfão).
    def destroy
      if @installation.tunnel?
        host = @installation.tunnel_hostname
        Integrator::Tunnel.remove!(@installation)
        audit!("integrator.tunnel.remove", host)
      end
      @installation.destroy!
      redirect_to integrator_path, notice: t("integrator.flash.removed", name: @installation.name)
    rescue Integrator::Tunnel::Error => e
      redirect_to integrator_installation_path(@installation), alert: t("integrator.tunnel.flash.destroy_failed", error: e.message)
    end

    def tunnel_create
      host = Integrator::Tunnel.create!(@installation, params.dig(:tunnel, :name))
      audit!("integrator.tunnel.create")
      redirect_to integrator_installation_path(@installation), notice: t("integrator.tunnel.flash.created", host: host)
    rescue Integrator::Tunnel::Error => e
      redirect_to integrator_installation_path(@installation, tunnel_name: params.dig(:tunnel, :name).to_s.first(40)), alert: e.message
    end

    def tunnel_rotate
      Integrator::Tunnel.rotate!(@installation)
      audit!("integrator.tunnel.rotate")
      redirect_to integrator_installation_path(@installation), notice: t("integrator.tunnel.flash.rotated")
    rescue Integrator::Tunnel::Error => e
      redirect_to integrator_installation_path(@installation), alert: e.message
    end

    def tunnel_destroy
      host = @installation.tunnel_hostname
      Integrator::Tunnel.remove!(@installation)
      audit!("integrator.tunnel.remove", host)
      redirect_to integrator_installation_path(@installation), notice: t("integrator.tunnel.flash.removed")
    rescue Integrator::Tunnel::Error => e
      redirect_to integrator_installation_path(@installation), alert: e.message
    end

    private

    def set_installation = @installation = Installation.find(params[:id])

    # [[versão ou "—", quantas]], da mais nova para a mais velha; sem versão (ou fora do padrão) no fim.
    def versions(list)
      counts = list.group_by { |i| i.version_tag.presence || "—" }.transform_values(&:size)
      known, other = counts.partition { |tag, _| Updates.version(tag) }
      known.sort_by { |tag, _| Updates.version(tag) }.reverse + other.sort_by(&:first)
    end

    # Versão liberada da onda, quantas instalações ela tem, quantas já estão nessa versão e as versões que o Piloto usa.
    def wave_info(wave)
      members = @all.select { |i| i.wave == wave }
      version = Integrator::Waves.version(current_user.tenant, wave)
      { version: version, total: members.size, on: version ? members.count { |i| i.version_tag == version } : 0,
        pilot_tags: @all.select { |i| i.wave == "pilot" }.filter_map { |i| i.version_tag.presence }.uniq }
    end

    def audit_changes(before)
      changed = before.to_h.reject { |k, v| @installation[k] == v }
      return if changed.empty?

      AuditEvent.create!(tenant_id: @installation.tenant_id, user_id: current_user.id, action: "integrador.instalacao", auditable_type: "Installation",
                         auditable_id: @installation.id, details: changed.to_h { |k, v| [ k, { "from" => v, "to" => @installation[k] } ] })
    end

    # Trilha sem o token: só a ação e o endereço.
    def audit!(action, host = @installation.tunnel_hostname)
      AuditEvent.create!(tenant_id: current_user.tenant_id, user_id: current_user.id, action: action, auditable_type: "Installation",
                         auditable_id: @installation.id, details: { "hostname" => host }.compact)
    end
  end
end
