module Web
  class DashboardController < ApplicationController
    # Início: o painel padrão da pessoa no local dela (o escolhido em "Abrir no
    # Início", senão o padrão do local, senão o automático); sem local, o
    # convite para criar o primeiro.
    def show
      return redirect_to(onboarding_path) if Onboarding.pending?(current_user)

      @sites = Site.visible_to(current_user).order(:name).to_a
      device = panel_device
      load_kiosk
      load_jump(device)
      step = jump_step || rotation_step(device)
      @site = (step.site if step) || @sites.find { |s| s.id == params[:local] } || (@sites.find { |s| s.id == device.dashboard.site_id } if device&.dashboard) ||
              @sites.find { |s| s.id == current_user.dashboard_prefs["site"] } || @sites.first
      return render(:welcome) unless @site

      authorize_site!(@site, :view)
      @dashboard = step&.dashboard || Dashboard.default_for(@site, current_user, @site_role, device: device) or return render(:welcome)
      @dashboards = @site.dashboards.ordered.select { |d| d.visible_to?(@site_role, current_user) }
      # A visão do aparelho (ideia 10) vale quando a URL não pede outra; depois o contexto (`open_if`). No rodízio, a
      # visão do passo vence o `open_if` (sem visão no passo, vale a que abre).
      slug = step ? step.view : params[:view].presence || (device.view.presence if device&.dashboard_id == @dashboard.id)
      # Só a visão aberta é resolvida (as abas são links: cada uma resolve a sua ao abrir).
      @resolved = Dashboards::Hero.apply!(Dashboards::Resolver.cached(@dashboard, role: @site_role, view: slug, lazy: true).deep_dup, site: @site, user: current_user)
      Dashboards::Personal.apply!(@resolved, site: @site, user: current_user, role: @site_role)
      Dashboards::CameraMode.apply!(@resolved, device: device) # app#29: modo leve de câmeras do aparelho
      @view = Dashboards.pick_view(@resolved, slug)
      @home = true
      render "web/dashboards/show"
    end

    private

    # Ideia 10: o aparelho deste pedido (cookie da web ou cabeçalho do app), marcado como visto.
    def panel_device
      PanelDevice.current(request, cookies)&.tap { |d| d.seen!(request.user_agent) }
    end

    # Salto (minhasuite/issues#411): o quiosque do aparelho com "Pontos que chamam um painel" assina o stream dele
    # (`panel_jump`) e o kiosk_controller troca o painel; sem rodízio, o conteúdo também vai no Ss::SwapComponent.
    def load_jump(device)
      return unless kiosk && device&.jumps?

      @jump_device = device
      @jump = { "url" => root_path, "effect" => device.rotation_effect, "resume_s" => device.rotation_resume_s }
      @swap = { "effect" => device.rotation_effect }
    end

    # O painel de um salto (`?salto=<painel>&visao=<visão>`), com o papel de quem está logado: painel que a pessoa não
    # vê é 404 e o quiosque ignora o salto. Vira um "passo" para o resto do Início (local, painel e visão).
    def jump_step
      return unless @jump && params[:salto].present?

      dash = Dashboard.find_by(id: params[:salto])
      site = dash && @sites.find { |s| s.id == dash.site_id }
      raise ActiveRecord::RecordNotFound unless site && dash.visible_to?(site.role_for(current_user), current_user)

      view = params[:visao].to_s[PanelDevice::VIEW_FORMAT]
      Dashboards::Rotation::Step.new(dashboard: dash, site: site, view: view, seconds: nil)
    end

    # Rodízio do aparelho (minhasuite/issues#409): só no quiosque, no aparelho do cookie com passos válidos para a
    # pessoa, e quando a URL não pede visão nem local (a escolha da pessoa vence até recarregar). `?rodizio=<n>` é a
    # navegação do próprio rodízio (n = posição na lista válida; passa do fim, volta ao começo); sem ele, o 1º passo.
    def rotation_step(device)
      return unless kiosk && device && params[:view].blank? && params[:local].blank?

      rotation = Dashboards::Rotation.for(device, current_user)
      return unless rotation.any?

      index = params[:rodizio].to_i % rotation.steps.size
      @rotation = { "index" => index, "effect" => rotation.effect, "resume_s" => rotation.resume_s,
                    "steps" => rotation.steps.each_with_index.map { |st, i| { "url" => root_path(rodizio: i), "seconds" => st.seconds } } }
      rotation.at(index)
    end

    # Leitor (viewer) vê o painel e o que ele abre; comando e cadastro barram pelo papel.
    def viewer_allowed? = true
  end
end
