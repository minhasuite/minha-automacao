# Novidades depois de entrar (issues#166, porte do meu-gestor): o modal curto (Ss::NewsDialogComponent) na primeira
# página inteira depois do login, com o que saiu no site desde a última vez (Portal::News). Ligam a marca
# `session[:news_after_login]`: senha, Google, segunda etapa, passkey e a volta pelo cookie ma_remember; não ligam
# criar conta, convite, a ponte do app e a primeira configuração. A primeira página inteira (GET, sem turbo-frame e
# sem prefetch) consome a marca e mostra o modal uma vez, já marcando como visto. Nunca no quiosque nem nas telas
# lidas pelo app (AppScreen); o embed, o convidado e as telas de entrar têm layout próprio e não chegam aqui.
module NewsHelper
  def news_after_login_dialog
    return @news_after_login_dialog if defined?(@news_after_login_dialog)

    @news_after_login_dialog = build_news_after_login_dialog
  end

  # O "?" da barra de cima: Aprenda e Novidades (Novidades some sem novidade publicada; selo das não vistas no web).
  def portal_help
    info = Portal::News.summary_for(current_user, platform: "web")
    render Ss::HelpMenuComponent.new(learn_href: portal_learn_path, news_href: (portal_news_path if info[:news_url]),
                                     unseen_news: info[:unseen_news])
  end

  private

  def build_news_after_login_dialog
    return unless session[:news_after_login] && current_user
    return unless request.get? && !turbo_frame_request? && !news_prefetch?

    session.delete(:news_after_login)
    return if kiosk || request.env.key?(AppScreen::ENV_KEY)

    dialog = Portal::News.dialog_for(current_user, platform: "web")
    return if dialog[:items].empty?

    Portal::News.mark_dialog_seen!(current_user, platform: "web")
    items = dialog[:items].map do |n|
      { id: n.id, title: n.title, text: n.summary.presence, date: n.date, image: n.thumbnail_url, video_url: n.video_url }
    end
    Ss::NewsDialogComponent.new(id: "novidades-apos-entrar", items:, more: dialog[:more], all_url: dialog[:all_url])
  end

  def news_prefetch? = request.headers["X-Sec-Purpose"].to_s.include?("prefetch") || request.headers["Purpose"] == "prefetch"
end
