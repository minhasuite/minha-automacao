# Alerta in-app. Com `user` vai só para a pessoa (push nos aparelhos dela);
# sem `user` vai para os administradores da empresa. O push sai pelo Notifier
# (Push::TRANSPORTS). `dedup_key` impede repetir o mesmo alerta.
#
# Lote 1: o aviso pode ter botões (`data["actions"]`, até 3 {id, title}; com
# `point_id` + `command` (+ `value`) o botão também comanda o ponto; com
# `adopt`/`ignore` adota ou ignora aparelho novo da integração),
# imagem (anexo `image`, com validade de IMAGE_TTL, ou `data["image_url"]`),
# link ao tocar (`data["url"]`) e opções de push (`priority`, `tag`, `ttl`,
# `sticky`, `group`). A resposta vale uma vez (`responded_at`/`response`) e
# vira o evento `notification_action` das automações.
class Notification < ApplicationRecord
  acts_as_tenant :tenant
  belongs_to :user, optional: true
  has_one_attached :image

  KINDS = %w[convite resumo_diario resumo_mensal sistema aviso alerta automacao integracao].freeze
  MAX_ACTIONS = 3
  IMAGE_TTL = 7.days
  TOKEN_TTL = 7.days

  validates :kind, inclusion: { in: KINDS }
  validates :title, presence: true

  # Arquivada sai da lista e do sino (não conta como não lida) e volta pelo desfazer.
  scope :active, -> { where(archived_at: nil) }
  scope :archived, -> { where.not(archived_at: nil) }
  scope :unread, -> { active.where(read_at: nil) }
  # O que esta pessoa vê no sino: o que é dela e, se for admin, o da empresa.
  scope :for_user, ->(u) { u.admin? ? where(user_id: [ u.id, nil ]) : where(user_id: u.id) }
  scope :tagged, ->(tag) { where("notifications.data->>'tag' = ?", tag) }

  # Botão do sistema no push (docs/push.md, "Menos ruído"): silencia a
  # automação/ponto deste aviso para quem tocou, sem responder ao aviso.
  MUTE_ACTION = "ma-mute".freeze
  # Toque no corpo do push crítico (issues#120): só marca como lido (para a repetição); não é resposta.
  READ_ACTION = "ma-read".freeze
  # Botões do sistema da avaliação (docs/push.md, "Avaliar alertas"): a ação
  # "Avisar" com "Pedir avaliação" põe `data["evaluate"] = true`; a avaliação
  # fica em `data["evaluation"]`, vale uma vez e não depende da resposta dos
  # botões próprios (`responded_at`). Id próprio não começa com `ma-`.
  EVAL_OK = "ma-ia-ok".freeze
  EVAL_FALSE = "ma-ia-falso".freeze
  EVALUATIONS = { EVAL_OK => "ok", EVAL_FALSE => "falso" }.freeze
  RESERVED_PREFIX = "ma-".freeze
  # Avisos com avaliação pedida e ainda sem avaliação (filtro "A avaliar" e o resumo).
  scope :evaluation_pending, -> { where("notifications.data->>'evaluate' = 'true' AND notifications.data->'evaluation' IS NULL") }
  scope :evaluation_requested, -> { where("notifications.data->>'evaluate' = 'true'") }

  # Caixa da Minha Eva (issues#328, EvaInbox): aviso com botões pendentes vira item; respondido, avaliado sem botão
  # restante ou arquivado sai; desarquivado volta; agrupado (Notifications::Merge) manda o título novo. Só marcar lido
  # (tag, ma-read) não muda nada, igual à lista do produto. respond!/evaluate! gravam com update_all e chamam à mão.
  EVA_INBOX_FIELDS = %w[archived_at title data created_at responded_at].freeze
  after_create_commit { EvaInbox.enqueue(self) if EvaInbox.candidate?(self) && EvaInbox.open?(self) }
  after_update_commit do
    next unless EvaInbox.candidate?(self) && saved_changes.keys.intersect?(EVA_INBOX_FIELDS)

    EvaInbox.enqueue(self, reopen: saved_change_to_archived_at? && archived_at.nil?)
  end
  after_destroy_commit { EvaInbox.enqueue(self) if EvaInbox.candidate?(self) }

  # Lido em qualquer aparelho (minha-automacao-app#30): o cartão some da TV de quem recebeu (Push::Tv.read).
  # respond!/evaluate! e o "marcar todas" gravam com update_all e chamam à mão.
  after_update_commit { Push::Tv.read(self) if saved_change_to_read_at? && read_at && read_at_before_last_save.nil? }

  def archive! = archived_at.present? || update!(archived_at: Time.current)

  # Visto pelo push (`ma-read`): só `read_at`, uma vez; não conta como resposta nem dispara automação.
  def mark_read! = read_at.present? || update!(read_at: Time.current)

  def unarchive! = archived_at.nil? || update!(archived_at: nil)

  # Nível do aviso: normal, high (importante) ou critical (fura o silêncio).
  def level = Notifications.level(self)
  def critical? = level == "critical"
  # Quantos avisos estão juntos aqui (Notifications::Merge).
  def count = [ Array(data["entries"]).size, 1 ].max

  # O que dá para silenciar por X horas: a automação que avisou ou o ponto.
  def mute_key
    return "automation:#{data['automation_id']}" if data["automation_id"].present?

    "point:#{data['point_id']}" if data["point_id"].present?
  end

  def mute_label
    if data["automation_id"].present?
      Automation.unscoped.where(tenant_id: tenant_id).find_by(id: data["automation_id"])&.name
    elsif data["point_id"].present?
      Point.unscoped.where(tenant_id: tenant_id).find_by(id: data["point_id"])&.name
    end || title
  end

  # Silencia a origem do aviso para a pessoa por `hours`. → Time ou nil (nada a silenciar).
  def mute!(user, hours = nil)
    return unless mute_key

    Notifications.mute!(user, mute_key, hours || Notifications.user_prefs(user)["mute_hours"], label: mute_label)
  end

  def actions = Array(data["actions"]).select { |a| a.is_a?(Hash) && a["id"].present? }.first(MAX_ACTIONS)
  def actionable? = actions.any? && responded_at.nil?
  def evaluate? = data["evaluate"] == true
  def evaluation = (data["evaluation"] if data["evaluation"].is_a?(Hash))
  def evaluation_pending? = evaluate? && evaluation.nil?

  # Correto e Falso alarme enquanto a avaliação estiver pendente (títulos no idioma atual).
  def evaluation_actions = evaluation_pending? ? evaluation_buttons : []
  def evaluation_buttons = EVALUATIONS.map { |id, result| { "id" => id, "title" => I18n.t("notifications.evaluation.buttons.#{result}") } }

  # "Falso alarme" / "Correto" da avaliação feita.
  def evaluation_label = evaluation && I18n.t("notifications.evaluation.buttons.#{evaluation['result']}", default: evaluation["result"].to_s)

  # O que ainda dá para tocar: a avaliação pendente (primeiro: o Chrome mostra só 2) e os botões próprios não respondidos.
  def pending_actions = evaluation_actions + (actionable? ? actions : [])

  def response_title = response && actions.find { |a| a["id"] == response["action"] }&.dig("title") || response&.dig("action")

  # Quem respondeu (o nome gravado na resposta).
  def responded_by = response&.dig("user")

  # Botão que comanda um ponto (`point_id` + `command`, o mesmo do run_command). Sem isso (só dispara automação) e a
  # avaliação (`ma-ia-*`) não pedem confirmação nem são filtrados (minha-automacao-app#40).
  def self.command_action?(action) = action["point_id"].present? && action["command"].present?

  # Os pontos dos botões de comando de uma página de avisos, numa consulta só: { "id" => Point }.
  def self.action_points(notifications)
    ids = Array(notifications).flat_map { |n| n.actions.filter_map { |a| a["point_id"].to_s if command_action?(a) } }.uniq
    return {} if ids.empty?

    Point.where(id: ids).includes(:site).index_by { |p| p.id.to_s }
  end

  # A pessoa pode tocar o botão? O de comando só com o papel que comanda o ponto pelo risco (a regra do run_command);
  # o resto vale para todos. Ponto apagado: o botão fica (o run_command só não manda nada). `points:` (de
  # .action_points) e `roles:` (papel por local, preenchido aqui) evitam uma consulta por aviso.
  def action_allowed?(action, user, points: nil, roles: {})
    return true unless self.class.command_action?(action)

    point = action_point(action, points) or return true
    role = roles.key?(point.site_id) ? roles[point.site_id] : (roles[point.site_id] = point.site.role_for(user))
    role.present? && SiteMembership.allowed?(role, :command, risk: point.risk)
  end

  # Confirmação do botão de comando, pelo risco do ponto (a mesma regra do dw_confirm e do point_confirm_data):
  # { confirm:, confirm_title: }, nulos no botão sem ponto, no ponto normal sem texto próprio e na avaliação.
  def action_confirm(action, points: nil)
    point = (action_point(action, points) if self.class.command_action?(action))
    return { confirm: nil, confirm_title: nil } if point.nil? || (point.confirm.blank? && point.risk == "normal")

    { confirm: point.confirm.presence || I18n.t("points.confirm", name: point.name),
      confirm_title: Point::RISKS.fetch(point.risk, I18n.t("shared.confirm.ok")).to_s }
  end

  # Os botões ainda tocáveis para a API e a TV: {id, title, confirm, confirm_title}. Com `user`, sem os de comando que
  # a pessoa não pode tocar; sem `user`, todos (como antes). `evaluation: false` deixa de fora o Correto/Falso alarme.
  def api_actions(user = nil, points: nil, roles: {}, evaluation: true)
    list = evaluation ? pending_actions : (actionable? ? actions : [])
    list = list.select { |a| action_allowed?(a, user, points:, roles:) } if user
    list.map { |a| { id: a["id"], title: a["title"] }.merge(action_confirm(a, points:)) }
  end

  # Só caminho interno ("/paineis/...") ou http(s).
  def open_url
    url = data["url"].to_s.strip
    url if url.match?(%r{\A/(?![/\\])}) || url.match?(%r{\Ahttps?://}i)
  end

  # Imagem do aviso: anexo (quadro de câmera) por URL assinada que expira, ou a URL dada.
  def image_url
    return Rails.application.routes.url_helpers.push_image_path(t: signed_id(purpose: :push_image, expires_in: IMAGE_TTL)) if image.attached?

    url = data["image_url"].to_s.strip
    url if url.match?(%r{\Ahttps://}i) || url.match?(%r{\A/(?![/\\])})
  end

  # Token da resposta pelo service worker: assinado com a notificação e a
  # pessoa (não dá para responder pela outra) e de uso único (responded_at).
  def action_token(user) = self.class.action_verifier.generate([ id, user.id ], expires_in: TOKEN_TTL)

  def self.action_verifier = Rails.application.message_verifier(:notification_action)

  # [notificação, pessoa] do token, ou nil (inválido, vencido ou pessoa desativada).
  def self.from_action_token(token)
    id, user_id = action_verifier.verified(token.to_s)
    return unless id

    ActsAsTenant.without_tenant do
      n = find_by(id: id)
      user = User.find_by(id: user_id, disabled_at: nil)
      [ n, user ] if n && user && user.tenant_id == n.tenant_id && (n.user_id.nil? ? user.admin? : n.user_id == user.id)
    end
  end

  # Grava a resposta (uma vez só) e avisa as automações. => true | false (já respondida).
  def respond!(action_id, user)
    return evaluate!(action_id, user) if EVALUATIONS.key?(action_id.to_s)

    action = actions.find { |a| a["id"] == action_id.to_s } or raise ArgumentError, I18n.t("automations.notifications.unknown_action")
    # Botão de comando sem o papel do ponto: não grava, não dispara o evento e o aviso segue aberto para os outros
    # (403 na API, minha-automacao-app#40).
    raise SiteMembership::Forbidden, I18n.t("notices.forbidden") unless action_allowed?(action, user)

    now = Time.current
    resp = { "action" => action["id"], "user_id" => user.id, "user" => user.name, "at" => now.iso8601 }
    unread = read_at.nil?
    taken = self.class.where(id: id, responded_at: nil).update_all(responded_at: now, read_at: read_at || now, response: resp, updated_at: now) # rubocop:disable Rails/SkipsModelValidations
    return false unless taken == 1

    reload
    EvaInbox.enqueue(self)
    Push::Tv.read(self) if unread
    run_command(action, user)
    run_integration(action, user)
    site_id = data["site_id"]
    Automations::Triggers.event(site_id, "notification_action", event_payload(action, user)) if site_id
    true
  end

  # Avaliação (Correto/Falso alarme): grava em `data["evaluation"]` uma vez só
  # (atômico no jsonb), marca como lido, vira um registro no conjunto "IA
  # retornos" do local e o evento `notification_action`. Não mexe em
  # `responded_at`: os botões próprios seguem valendo. => true | false (já avaliado).
  def evaluate!(action_id, user)
    result = EVALUATIONS[action_id.to_s]
    raise ArgumentError, I18n.t("automations.notifications.unknown_action") unless result && evaluate?

    now = Time.current
    value = { "result" => result, "user_id" => user.id, "user" => user.name, "at" => now.iso8601 }
    unread = read_at.nil?
    taken = self.class.where(id: id).where("notifications.data->'evaluation' IS NULL")
                .update_all([ "data = jsonb_set(data, '{evaluation}', ?::jsonb), read_at = COALESCE(read_at, ?), updated_at = ?", value.to_json, now, now ]) # rubocop:disable Rails/SkipsModelValidations
    return false unless taken == 1

    reload
    EvaInbox.enqueue(self)
    Push::Tv.read(self) if unread
    Notifications::Evaluation.record(self)
    site_id = data["site_id"]
    action = evaluation_buttons.find { |a| a["id"] == action_id.to_s }
    Automations::Triggers.event(site_id, "notification_action", event_payload(action, user)) if site_id
    true
  end

  # Botão com comando (`point_id`, `command`, `value`): manda o comando como a
  # pessoa que tocou, com a mesma regra de papel x risco da API. Tocar no
  # botão é a confirmação; sem permissão ou com erro, só não manda (a
  # resposta e o evento seguem valendo).
  # O ponto do botão: do mapa já carregado (uma página) ou uma consulta (um aviso).
  def action_point(action, points)
    points ? points[action["point_id"].to_s] : Point.find_by(id: action["point_id"])
  end

  def run_command(action, user)
    return if action["point_id"].blank? || action["command"].blank?

    point = Point.find_by(id: action["point_id"]) or return
    role = point.site.role_for(user)
    return unless role && SiteMembership.allowed?(role, :command, risk: point.risk)

    Points::Command.call(point, action["command"], action["value"], source: "push", user: user)
  rescue Points::Command::Error => e # inclui o modo sombra (Shadow::Blocked)
    Rails.logger.info("[aviso] botão #{action['id']}: #{e.message}")
  end

  # Botão do aviso de aparelho novo (`adopt`/`ignore`, issues#122): adota ou
  # ignora pela `Integrations::NewDevices`, com o papel de quem tocou. Erro
  # não desfaz a resposta.
  def run_integration(action, user)
    return unless action["adopt"].is_a?(Hash) || action["ignore"].is_a?(Hash)

    ActsAsTenant.with_tenant(tenant) { Integrations::NewDevices.respond(action, user) }
  rescue StandardError => e
    Rails.error.report(e, handled: true, context: { notification_id: id, action: action["id"] })
  end

  def event_payload(action, user)
    { "action" => action["id"], "title" => action["title"], "user_id" => user.id, "user" => user.name, "notification_id" => id,
      "run_id" => data["run_id"], "automation_id" => data["automation_id"], "data" => data.except("actions") }.compact
  end

  # Quadros de câmera vencidos (ReadingsMaintenanceJob, todo dia).
  def self.purge_old_images!(now = Time.current)
    ActsAsTenant.without_tenant do
      where(created_at: ...(now - IMAGE_TTL)).joins(:image_attachment).find_each { |n| n.image.purge }
    end
  end
end
