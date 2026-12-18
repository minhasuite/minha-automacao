module Web
  # Grupos da Alexa (issues#305; Alexa::GroupsSync): página da integração
  # Alexa do local. Prévia (só lê a conta), "Sincronizar agora" a partir da
  # prévia (job, com o digest do que a pessoa viu) e a chave da automática.
  # Tudo só para o dono do local (:admin); o app abre a mesma tela pelo AppScreen.
  class AlexaGroupsController < ApplicationController
    RUNNING_TTL = 10.minutes

    before_action :load_integration

    def show
      @auto = Alexa::GroupsSync.auto?(@integration)
      @last = @integration.settings["groups_sync"]
      @running = running?
      @matter_on = Alexa::GroupsSync.matter_on?(@integration.tenant)
      @session_ok = session_ok?
      return unless @session_ok && params[:previa].present? && !@running

      @plan = Alexa::GroupsSync.new(@integration).plan
    rescue Alexa::Client::Error, Integrations::Error, Drivers::Alexa::Error => e
      @error = e.message
    end

    # Aplicar: só a partir da prévia (o digest dela vai junto).
    def create
      digest = params.require(:digest).to_s
      @integration.merge_settings!("groups_running" => Time.current.iso8601)
      AlexaGroupsSyncJob.perform_later(@integration.id, digest, current_user.id)
      redirect_to alexa_groups_integration_path(@integration), notice: t("alexa_groups.flash.started")
    end

    def update
      on = params[:auto] == "1"
      @integration.merge_settings!("groups_auto" => on)
      redirect_to alexa_groups_integration_path(@integration), notice: t(on ? "alexa_groups.flash.auto_on" : "alexa_groups.flash.auto_off")
    end

    private

    def load_integration
      @integration = Integration.find(params[:id])
      raise ActiveRecord::RecordNotFound unless @integration.driver == "alexa"

      @site = @integration.site
      authorize_site!(@site, :admin)
    end

    def session_ok? = !@integration.auth_error? && Alexa::Auth.cookies(@integration).present?

    def running?
      at = @integration.settings["groups_running"].presence
      at.present? && Time.zone.parse(at) > RUNNING_TTL.ago
    end
  end
end
