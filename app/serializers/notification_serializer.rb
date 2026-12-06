class NotificationSerializer < ApplicationSerializer
  attributes :id, :kind, :title, :body, :data, :read_at, :archived_at, :created_at
  # Lote 1 no app (F7): botões ainda respondíveis, resposta dada, link e imagem
  # (caminho relativo = no próprio servidor).
  # Com "Pedir avaliação", Correto e Falso alarme (`ma-ia-*`) vêm primeiro enquanto pendentes.
  attribute(:actions) { |n| n.pending_actions.map { |a| { id: a["id"], title: a["title"] } } }
  # Avaliação (aditivo): nil sem "Pedir avaliação"; senão {pending, result (ok|falso), label, user, at}.
  attribute(:evaluation) do |n|
    next unless n.evaluate?

    ev = n.evaluation || {}
    { pending: n.evaluation_pending?, result: ev["result"], label: n.evaluation_label, user: ev["user"], at: ev["at"] }
  end
  attributes :responded_at
  attribute(:response_title, &:response_title)
  attribute(:url, &:open_url)
  attribute(:image_url, &:image_url)
  # Menos ruído: nível, quantos avisos juntos e a origem que dá para silenciar.
  attribute(:level, &:level)
  attribute(:count, &:count)
  attribute(:mute_key, &:mute_key)
end
