module Web
  # Assistente de aprender o ar IR botão a botão (issues#415): "Meu modelo não
  # está na lista" no cadastro do ar IR (página do aparelho). Passo 1 = o que o
  # controle tem; passo 2 = um código por vez (Desligar primeiro), pela fila do
  # transporte, com a tela recarregando (ss-reload) enquanto o código não chega;
  # Concluir só com o Desligar. Técnico ou dono; regra toda no IrClimate::Learn.
  class DeviceIrLearnsController < ApplicationController
    before_action :load_device

    def show
      @transports = IrClimate::Learn.transports(@site)
      @choice = IrClimate::Learn.choice(@device)
      @keys = IrClimate::Learn.keys(@device)
      @counts = IrClimate::Learn.counts(@device)
      @transport = IrClimate::Learn.transport(@device)
      @step = wizard_step
      @key = params[:passo].presence_in(@keys) || IrClimate::Learn.next_key(@device) || @keys.first if @step == 1
      @state = IrClimate::Learn.step_state(@device, @key) if @key
      @pending = IrClimate::Learn.pending(@device)
    end

    def update
      IrClimate::Learn.save_choice!(@device, modes: params[:modes], fans: params[:fans], temp_min: params[:temp_min],
                                             temp_max: params[:temp_max], transport_id: params[:transport_id])
      redirect_to ir_learn_device_path(@device), notice: t("ir_learn.choice_saved", count: IrClimate::Learn.total(@device)), status: :see_other
    rescue IrClimate::Error => e
      redirect_to ir_learn_device_path(@device, escolha: 1), alert: e.message, status: :see_other
    end

    def learn
      IrClimate::Learn.learn!(@device, params[:key].to_s, user: current_user)
      redirect_to ir_learn_device_path(@device, passo: params[:key]), status: :see_other
    rescue IrClimate::Error, Points::Command::Error => e
      redirect_to ir_learn_device_path(@device, passo: params[:key].presence), alert: e.message, status: :see_other
    end

    def skip
      key = params[:key].to_s
      IrClimate::Learn.skip!(@device, key)
      redirect_to ir_learn_device_path(@device, passo: IrClimate::Learn.next_key(@device, after: key)), status: :see_other
    rescue IrClimate::Error => e
      redirect_to ir_learn_device_path(@device), alert: e.message, status: :see_other
    end

    def check
      IrClimate::Learn.test!(@device, params[:key].to_s, user: current_user)
      redirect_to ir_learn_device_path(@device, passo: params[:key]), notice: t("ir_learn.tested"), status: :see_other
    rescue IrClimate::Error, Points::Command::Error, IrCodes::Error => e
      redirect_to ir_learn_device_path(@device, passo: params[:key].presence), alert: e.message, status: :see_other
    end

    def finish
      IrClimate::Learn.finish!(@device)
      redirect_to device_path(@device, anchor: "ar-ir"), notice: t("ir_learn.finished", count: IrClimate::Learn.counts(@device)["learned"]), status: :see_other
    rescue IrClimate::Error => e
      redirect_to ir_learn_device_path(@device), alert: e.message, status: :see_other
    end

    private

    def load_device
      @device = Device.find(params[:id])
      @site = @device.site
      authorize_site!(@site, :manage)
      raise ActiveRecord::RecordNotFound unless IrClimate.eligible?(@device)
    end

    # 0 = o que o controle tem, 1 = aprender, 2 = concluir (nada faltando).
    def wizard_step
      return 0 if params[:escolha].present? || !IrClimate::Learn.started?(@device)
      return 2 if params[:passo].blank? && IrClimate::Learn.next_key(@device).nil?

      1
    end
  end
end
