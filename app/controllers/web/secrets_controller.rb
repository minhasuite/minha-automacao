module Web
  # Configurações → Segredos (issues#146; docs/segredos.md): inventário dos segredos da instalação com idade e
  # situação, prazo, "troquei" das variáveis do servidor, a troca automática pelo supervisor (issues#160) e a troca guiada (3 passos, teste só de leitura antes de
  # gravar). Só o dono, numa instalação só (a mesma resposta da Fila). Nenhum valor volta para a tela, flash ou log.
  class SecretsController < ApplicationController
    before_action :require_visible!

    def show
      @now = Time.current
      @tenant = current_user.tenant
      Secrets::ServerRotation.sync_pending!(@tenant)
      @entries = Secrets.inventory(@tenant, now: @now)
      @server, @others = @entries.partition { |e| e.source == "server" }
      @max_age = Secrets.max_age_days(@tenant)
      @auto = Secrets::ServerRotation.last(@tenant)
    end

    def update
      Secrets.save_max_age!(current_user.tenant, params.dig(:secrets, :max_age_days))
      redirect_to settings_secrets_path(anchor: "prazo"), notice: t("secrets.flash.max_age")
    rescue ArgumentError => e
      redirect_to settings_secrets_path(anchor: "prazo"), alert: e.message
    end

    def mark
      Secrets.mark_server!(current_user.tenant, params[:name], params.dig(:secret, :changed_on).presence || Time.zone.today.iso8601, user: current_user)
      redirect_to settings_secrets_path(anchor: "servidor"), notice: t("secrets.flash.marked", name: params[:name])
    rescue ArgumentError => e
      redirect_to settings_secrets_path(anchor: "servidor"), alert: e.message
    end

    # "Trocar agora" (issues#160): o supervisor gera o valor, regrava o .env, reinicia e volta atrás se falhar.
    # Nenhum valor passa por aqui (a chave de serviço nova vai direto ao supervisor).
    def rotate_server
      Secrets::ServerRotation.start!(current_user.tenant, params[:name], user: current_user)
      redirect_to settings_secrets_path(anchor: "servidor"), notice: t("secrets.auto.flash.started", name: params[:name])
    rescue Secrets::ServerRotation::Error => e
      redirect_to settings_secrets_path(anchor: "servidor"), alert: e.message
    end

    def rotation
      @target = Secrets::Rotation.target(params[:key]) or raise ActiveRecord::RecordNotFound
    end

    # Passo 3: testa (uma vez) com o valor novo e só então grava. Falhou: o antigo fica e a tela mostra o erro saneado.
    def rotate
      @target = Secrets::Rotation.target(params[:key]) or raise ActiveRecord::RecordNotFound
      Secrets::Rotation.rotate!(current_user.tenant, @target, params.dig(:secret, :value), user: current_user)
      redirect_to settings_secrets_path, notice: t("secrets.flash.rotated", name: @target.label)
    rescue Secrets::Rotation::Failed => e
      @error = e.message
      render :rotation, status: :unprocessable_content
    end

    private

    def require_visible!
      raise ActiveRecord::RecordNotFound unless Secrets.visible_to?(current_user)
    end
  end
end
