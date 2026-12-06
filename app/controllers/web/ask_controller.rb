module Web
  # "Perguntar à casa" (Lote 2, o `conversation.process` do HA): pergunta
  # livre sobre o estado atual e o histórico do local (Ai::Ask: os pontos e o
  # resumo das últimas horas como contexto e, com saída estruturada, o
  # Diário até 30 dias, a conexão dos pontos e a energia por ferramentas).
  # Só leitura: a IA não executa comando. Qualquer papel no local; o papel
  # decide que fontes do Diário a IA vê (nunca as Entradas). A tela
  # própria (/perguntar) saiu em shell-sino: fica o card do painel (aqui) e o
  # "Falar com a casa" (Assist, que cai no Ai::Ask quando nenhuma intenção casa).
  class AskController < ApplicationController
    # Card "Perguntar à casa" do painel (Dashboards::Widgets::AskWidget): responde só o frame do card.
    def widget
      site = Site.find(params[:site_id])
      authorize_site!(site, :view)
      @frame = params[:frame].to_s[/\Aask_[\w-]{1,40}\z/] or return head(:bad_request)
      @question = params[:question].to_s.strip.truncate(1_000)
      @placeholder = params[:placeholder].to_s.truncate(120).presence
      @site_id = site.id
      @response = Ai::Ask.response(site: site, question: @question, role: site.role_for(current_user)) if @question.present?
      render partial: "web/ask/widget_answer"
    rescue Ai::Client::Error => e
      @error = e.message
      render partial: "web/ask/widget_answer", status: :unprocessable_content
    end
  end
end
