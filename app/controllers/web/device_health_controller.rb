module Web
  # Saúde dos aparelhos (docs/saude-aparelhos.md): os achados do
  # `Diagnostics` de um local, agrupados por problema ou por área, com filtros,
  # reparos seguros, silenciar por X dias e os ajustes do local (limiares).
  # Ver: técnico para cima (é diagnóstico de cadastro); cada reparo pede o papel dele.
  class DeviceHealthController < ApplicationController
    FILTERS = %i[problema area severidade agrupar silenciados].freeze

    def show
      return redirect_to(sites_path, notice: t("device_health.need_site")) unless pick_site

      load_show
    end

    # Relatório da rotina diária de aparelhos sem sinal (SignalReport): os
    # locais em que a pessoa cadastra (técnico+), agrupado por local. O push das
    # 08:00 leva para cá (web e app pelo AppScreen).
    def report
      manageable_sites
      return redirect_to(sites_path, notice: t("device_health.need_site")) if @sites.empty?

      @report = SignalReport.build(@sites, tenant: current_user.tenant)
    end

    # Um reparo do achado: o achado é refeito agora (o reparo só vale se ainda se aplica).
    def fix
      load_site!
      finding = Diagnostics.run(@site).find { |f| f.ref == params[:ref].to_s } or return back(alert: t("device_health.gone"))
      fix = Diagnostics.fix(params[:fix])
      return back(alert: t("device_health.no_fix")) unless fix && fix.kind != :link && finding.fixes.include?(fix.key)
      raise SiteMembership::Forbidden, t("notices.forbidden") unless fix.allowed?(@site_role)

      back(notice: fix.call(finding, user: current_user, params: params.permit(*fix_fields(fix, finding))))
    rescue Diagnostics::FieldError => e
      # Erro no campo do reparo (nome vazio, comprido, de fábrica): a tela volta com a mensagem no campo e o valor digitado.
      @fix_error = { ref: params[:ref].to_s, fix: params[:fix].to_s, field: e.field, message: e.message, value: e.value }
      pick_site
      load_show
      render :show, status: :unprocessable_content
    rescue Diagnostics::Error, ::Integrations::Error => e
      back(alert: e.message)
    end

    # Silenciar (dias) ou voltar a mostrar (`on=0`) um achado.
    def snooze
      load_site!
      if params[:on] == "0"
        Diagnostics.unsnooze!(@site, params[:ref])
        back(notice: t("device_health.unsnoozed"))
      else
        at = Diagnostics.snooze!(@site, params[:ref], params[:days], user: current_user)
        back(notice: t("device_health.snoozed", date: l(at.to_date)))
      end
    rescue Diagnostics::Error
      back(alert: t("device_health.bad_days"))
    end

    # Ajustes do local (limiar de bateria, aviso, horas sem sinal).
    def update_settings
      load_site!
      Diagnostics.update_settings!(@site, params.fetch(:settings, {}).permit(*Diagnostics.config.fetch("editable").keys).to_h)
      back(notice: t("device_health.settings_saved"))
    end

    private

    def load_show
      @all = Diagnostics.run(@site)
      @findings = filtered(@all)
      @group = params[:agrupar] == "area" ? "area" : "rule"
      @settings = Diagnostics.settings(@site)
      @areas = @site.areas.order(:name).to_a
      @reveal = reveal_sensitive?
    end

    # Parâmetro do campo que o reparo declara (`Fix.field`); o reparo sem campo não recebe nada.
    def fix_fields(fix, finding) = [ fix.field(finding, nil)&.dig(:name) ].compact

    # Só os locais em que a pessoa cadastra (técnico+); o do parâmetro, o do Início ou o primeiro.
    def pick_site
      manageable_sites
      @site = @sites.find { |s| s.id == params[:site_id] } || @sites.find { |s| s.id == current_user.dashboard_prefs["site"] } || @sites.first
      authorize_site!(@site, :manage) if @site
      @site
    end

    def manageable_sites
      @sites = Site.visible_to(current_user).order(:name).select { |s| SiteMembership.allowed?(s.role_for(current_user), :manage) }
    end

    def load_site!
      @site = Site.find(params[:site_id])
      authorize_site!(@site, :manage)
    end

    def back(**flash) = redirect_to(device_health_path(site_id: @site.id, **params.permit(*FILTERS).to_h.symbolize_keys), **flash)

    def filtered(all)
      list = params[:silenciados] == "1" ? all : all.reject(&:snoozed?)
      list = list.select { |f| f.rule.key == params[:problema] } if params[:problema].present?
      list = list.select { |f| f.severity == params[:severidade] } if params[:severidade].present?
      if params[:area].present?
        list = list.select { |f| params[:area] == "none" ? f.area.nil? : f.area&.id == params[:area] }
      end
      list.sort_by { |f| [ -Diagnostics::SEVERITIES.index(f.severity), f.rule.key, f.name.to_s.downcase ] }
    end
  end
end
