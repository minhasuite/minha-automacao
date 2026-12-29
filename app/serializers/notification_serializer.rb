class NotificationSerializer < ApplicationSerializer
  attributes :id, :kind, :title, :body, :data, :read_at, :archived_at, :created_at
  # Lote 1 no app (F7): botões ainda respondíveis, resposta dada, link e imagem
  # (caminho relativo = no próprio servidor).
  # Com "Pedir avaliação", Correto e Falso alarme (`ma-ia-*`) vêm primeiro enquanto pendentes.
  # minha-automacao-app#40: cada botão leva confirm/confirm_title (pelo risco do ponto do botão de comando; nulos no
  # resto) e, com params[:user], sai sem os de comando que a pessoa não pode tocar. params[:points]
  # (Notification.action_points da página) e params[:roles] evitam uma consulta por aviso.
  attribute(:actions) do |n|
    n.api_actions(params[:user], points: params[:points], roles: params[:roles] || {})
  end
  # Avaliação (aditivo): nil sem "Pedir avaliação"; senão {pending, result (ok|falso), label, user, at}.
  attribute(:evaluation) do |n|
    next unless n.evaluate?

    ev = n.evaluation || {}
    { pending: n.evaluation_pending?, result: ev["result"], label: n.evaluation_label, user: ev["user"], at: ev["at"] }
  end
  attributes :responded_at
  attribute(:response_title, &:response_title)
  # Quem respondeu (aditivo, minha-automacao-app#40: a TV mostra no 409).
  attribute(:responded_by, &:responded_by)
  attribute(:url, &:open_url)
  attribute(:image_url, &:image_url)
  # Menos ruído: nível, quantos avisos juntos e a origem que dá para silenciar.
  attribute(:level, &:level)
  attribute(:count, &:count)
  attribute(:mute_key, &:mute_key)

  # Os avisos de uma página para a pessoa: os pontos dos botões numa consulta e o papel por local uma vez.
  def self.for(records, user) = new(records, params: { user:, points: Notification.action_points(records), roles: {} })
end
