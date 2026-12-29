module Web
  # Configurações da instalação (F8d): Painéis, Pessoas, Chaves de integração
  # (controllers próprios) e Sistema (plano, exportar, zerar, backup e acesso
  # externo); mais "Minha conta". Sem dados de empresa na tela: o tenant
  # continua por dentro (acts_as_tenant).
  class SettingsController < ApplicationController
    include TableSort

    before_action :require_owner!, only: %i[wipe update_system update_server update_updates link_integrator unlink_integrator]
    # Leitor só tem a própria conta (e os aparelhos de push).
    before_action :deny_reader!, except: %i[show account update_account destroy_account]

    def show = redirect_to(current_user.client_mode? ? settings_account_path : sites_path) # a primeira do quadro: Locais

    # Todos os painéis dos locais que a pessoa vê, com a coluna Local.
    def dashboards
      @sites = Site.visible_to(current_user).order(:name).to_a
      @roles = @sites.to_h { |s| [ s.id, s.role_for(current_user) ] }
      @sites.each { |s| Dashboard.ensure_for(s) }
      order = table_sort({ "name" => "dashboards.name", "site" => "(SELECT name FROM sites WHERE sites.id = dashboards.site_id)" }, default: "name")
      @dashboards = Dashboard.where(site_id: @sites.map(&:id)).includes(:site).order(order).to_a
                             .select { |d| d.visible_to?(@roles[d.site_id], current_user) }
    end

    def system
      @release = Updates.latest(force: params[:verificar].present?)
      @update = Updates.status
    end

    # Produto: atualiza o servidor para a versão publicada (supervisor + bin/ma-update).
    def update_server
      Updates.start!(params[:tag])
      redirect_to settings_system_path, notice: t("updates.started")
    rescue Updates::Error => e
      # issues#391: erro com 422 na mesma tela, para o botão-barra terminar em ✗ (redirect conta como sucesso).
      flash.now[:alert] = e.message
      system
      render :system, status: :unprocessable_content
    end

    # Distribuição: canal (estável/beta), atualizar sozinho e a janela de horário.
    def update_updates
      Updates.configure!(channel: params[:channel], auto: params[:auto], window_start: params[:window_start])
      redirect_to settings_system_path, notice: t("updates.saved")
    rescue Updates::Error => e
      redirect_to settings_system_path, alert: e.message
    end

    # Central do integrador (issues#142): liga por código (o mesmo serviço da primeira configuração). Erro fica na
    # tela com o que foi digitado.
    def link_integrator
      raise ActiveRecord::RecordNotFound unless Integrator.manageable_by?(current_user)

      name = Integrator.register!(params[:url], params[:code], user: current_user)
      redirect_to settings_system_path(anchor: "central-t"), notice: t("settings.system.integrator.linked", name: name)
    rescue Integrator::Error => e
      @integrator_code, @integrator_url = params[:code].to_s.strip, params[:url].to_s.strip
      flash.now[:alert] = e.message
      system
      render :system, status: :unprocessable_content
    end

    # Desliga só o que o registro gravou (a ligação do .env é do servidor).
    def unlink_integrator
      raise ActiveRecord::RecordNotFound unless Integrator.manageable_by?(current_user)

      Integrator.unlink!(user: current_user)
      redirect_to settings_system_path(anchor: "central-t"), notice: t("settings.system.integrator.unlinked")
    end

    # Saída HTTP (ação "Chamar HTTP", agenda ICS): endereços internos liberados.
    def update_system
      tenant = current_user.tenant
      if params.key?(:shadow) # F10: sombra da instalação inteira
        on = ActiveModel::Type::Boolean.new.cast(params[:shadow])
        tenant.update!(settings: tenant.settings.merge("shadow" => on))
        return redirect_to(settings_system_path, notice: on ? "Instalação em sombra: nada comanda aparelho." : "Sombra da instalação desligada.")
      end

      tenant.update!(http_allow_text: params[:http_allow])
      redirect_to settings_system_path, notice: t("notices.allowed_saved")
    end

    # issues#416: Tuya na rede local (levar sozinho e ligar o ouvinte ao levar). Só administrador ou dono.
    def update_tuya
      return redirect_to(settings_system_path, alert: t("settings.system.tuya.admin_only")) unless current_user.admin?

      Tuya::GoLocal.configure!(current_user.tenant, params.permit(*Tuya::GoLocal::SETTINGS).to_h)
      redirect_to settings_system_path(anchor: "tuya-t"), notice: t("settings.system.tuya.saved")
    end

    def account; end

    def update_account
      attrs = params.require(:account).permit(:name, :email)
      if params.dig(:account, :password).present?
        unless current_user.password_digest.blank? || current_user.authenticate(params.dig(:account, :current_password).to_s)
          return redirect_to(settings_account_path, alert: t("flash.wrong_password"))
        end

        attrs[:password] = params.dig(:account, :password)
      end
      current_user.update!(attrs)
      if attrs[:password]
        current_user.revoke_app_tokens!
        sign_in!(current_user, watch: false) # já estava dentro: não é entrada nova
      end
      redirect_to settings_account_path, notice: t("flash.account_saved")
    end

    def export
      send_data JSON.pretty_generate(Accounts::ExportData.call(current_user.tenant, current_user)),
                filename: "minha-automacao-#{Date.current}.json", type: "application/json"
    end

    def wipe
      return redirect_to(settings_system_path, alert: t("notices.type_reset")) unless params[:confirm] == "ZERAR"

      Accounts::WipeData.call(current_user.tenant)
      start_web_session!(current_user) # as sessões web saem junto: quem zerou segue logado
      redirect_to settings_system_path, notice: t("notices.data_wiped")
    end

    def destroy_account
      return redirect_to(settings_account_path, alert: t("notices.type_delete")) unless params[:confirm] == "EXCLUIR"

      tenant = current_user.tenant
      if tenant.users.where.not(id: current_user.id).exists?
        current_user.destroy!
      else
        Accounts::DestroyCompany.call(tenant)
      end
      sign_out!
      redirect_to login_path, notice: t("notices.account_deleted")
    end

    private

    def deny_reader!
      raise ActiveRecord::RecordNotFound if current_user.client_mode?
    end
  end
end
