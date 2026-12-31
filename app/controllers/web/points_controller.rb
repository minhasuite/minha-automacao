module Web
  # Cadastro de pontos, comando pela tela (Turbo Frame: só o cartão do ponto
  # é trocado na resposta) e a página do ponto com gráfico e últimos eventos.
  class PointsController < ApplicationController
    def show
      load_for(:view)
      @range = params[:range].presence_in(Points::History::RANGES.keys) || "24h"
      @history = Points::History.new(@point, from: (Time.current - Points::History::RANGES.fetch(@range)).iso8601)
      @timeline = Points::Timeline.call(@point)
    end

    # "Por que isso aconteceu?" (issues#125): as últimas mudanças e a causa de cada uma, no diálogo
    # da página do ponto (turbo-frame). Qualquer papel que vê o ponto, inclusive o leitor.
    def why
      load_for(:view)
      @why = begin
        Points::Why.call(@point)
      rescue StandardError => e # a falha vira o erro com "Tentar de novo" no diálogo, não uma página quebrada
        Rails.error.report(e, handled: true)
        @why_error = t("point_why.error")
        []
      end
    end

    def new
      @device = Device.find(params[:device_id])
      @site = @device.site
      authorize_site!(@site, :manage)
      @point = @device.points.new(capability: "onoff")
    end

    def create
      @device = Device.find(params[:device_id])
      @site = @device.site
      authorize_site!(@site, :manage)
      @point = @device.points.new(point_params.merge(site: @site))
      return render(:new, status: :unprocessable_content) unless @point.save

      redirect_to @device, notice: t("notices.point_created")
    end

    def edit = load_for(:manage)

    def update
      load_for(:manage)
      return render(:edit, status: :unprocessable_content) unless @point.update(point_params)

      redirect_to @point.device, notice: t("notices.point_updated")
    end

    def destroy
      load_for(:manage)
      @point.destroy!
      redirect_to @point.device, notice: t("notices.point_deleted")
    end

    def command
      @point = Point.find(params[:id])
      @site = @point.site
      authorize_site!(@site, :command, risk: @point.risk)
      command = Points::Command.call(@point, params[:command], params[:value], source: "web")
      @point.reload
      respond(command.error)
    rescue Points::Command::Error => e
      respond(e.message)
    end

    # Ideia 13: liga/desliga o ponto na linha de favoritos do painel da pessoa (qualquer papel que vê).
    def favorite
      load_for(:view)
      # issues#371: o coração manda o valor explícito (favorite "1"/"0", como a API): repetir não inverte. Sem ele, alterna.
      wanted = params.key?(:favorite) ? ActiveModel::Type::Boolean.new.cast(params[:favorite]) : nil
      on = Dashboards::Personal.toggle!(current_user, @point, wanted)
      notice = t(on ? "favorites.added" : "favorites.removed", name: @point.name)
      respond_to do |format|
        # Pedido Turbo: só o aviso. Trocar o botão cortaria a animação do coração (~700 ms).
        format.turbo_stream { render turbo_stream: Ss::ToastStackComponent.append(turbo_stream, message: notice, tone: :good) }
        format.html { redirect_back_or_to point_path(@point), notice: notice, status: :see_other }
      end
    rescue ActiveRecord::RecordInvalid => e
      raise unless request.format.turbo_stream? && @point
      # Recusou: o coração volta ao estado do servidor e o erro fica na pilha de avisos.
      render turbo_stream: [ turbo_stream.replace("point-favorite", partial: "web/points/favorite",
                                                                     locals: { point: @point, favorite: Dashboards::Personal.favorite?(current_user.reload, @point) }),
                             Ss::ToastStackComponent.append(turbo_stream, message: e.record.errors.full_messages.to_sentence, tone: :bad, sticky: true) ],
             status: :unprocessable_content
    end

    # "Redefinir estado": sensor que perdeu o evento (técnico+, vira AuditEvent).
    def reset
      load_for(:manage)
      Points::Reset.call(@point, params[:value], user: current_user)
      redirect_to point_path(@point), notice: t("points.show.reset_done"), status: :see_other
    rescue Points::Reset::Error => e
      redirect_to point_path(@point), alert: e.message, status: :see_other
    end

    private

    # Leitor (viewer) vê o painel e o que ele abre; comando e cadastro barram pelo papel.
    def viewer_allowed? = true

    def respond(error)
      # Acessibilidade (issues#127): o erro do comando vai também no cabeçalho, para o a11y_live anunciar "Não deu
      # certo" (assertive) mesmo com a resposta 200 do quadro; o widget repassa o flash no GET do redirect.
      command_error_header(error) if turbo_frame_request?
      # Widget de dashboard: volta para o próprio quadro (recarrega só ele).
      if params[:dashboard_id].present? && params[:widget_id].present? && turbo_frame_request?
        flash[:alert] = error if error
        return redirect_to(widget_dashboard_path(params[:dashboard_id], widget_id: params[:widget_id]), status: :see_other)
      end
      return render(partial: "web/points/point", locals: { point: @point, error: error }) if turbo_frame_request?

      redirect_back fallback_location: @point.device, **(error ? { alert: error } : {})
    end

    def load_for(action)
      @point = Point.find(params[:id])
      @device = @point.device
      @site = @point.site
      authorize_site!(@site, action)
    end

    def point_params
      params.require(:point).permit(:name, :key, :capability, :unit, :area_id, :min, :max, :step, :options_text, :risk, :confirm,
                                    :device_class, :scale, :offset, :pulse_ms, :max_on_s, :writable, :hidden, :disabled, :label_list, :alias_list, :display_unit, :stale_open_min)
    end
  end
end
