module Notifications
  # Avaliação dos alertas (docs/push.md, "Avaliar alertas"; docs/dados.md, "IA
  # retornos"): cada "Correto" / "Falso alarme" vira uma linha no conjunto de
  # dados `ia_retornos` do local do aviso, para a IA poder aprender com os
  # erros ("Consultar dados" + Liquid). O conjunto nasce sozinho com campos
  # tipados; se já existe tipado (ex.: veio do importador do HA), só ganha os
  # campos que faltam; se é livre, grava como está. Só o título e o corpo do
  # aviso: nada do prompt nem da resposta crua da IA. Falha aqui não desfaz a
  # avaliação (fica no próprio aviso).
  module Evaluation
    KEY = "ia_retornos".freeze
    FIELDS = { "automation_id" => "text", "automation" => "text", "notification_id" => "text", "title" => "text", "body" => "text",
               "result" => "text", "user" => "text", "alerted_at" => "time", "answered_at" => "time" }.freeze
    RESULTS = { "ok" => "correto", "falso" => "falso_alarme" }.freeze

    module_function

    # → DatasetRecord ou nil (aviso sem local, sem avaliação ou erro registrado).
    def record(notification)
      ev = notification.evaluation or return
      site = Site.find_by(id: notification.data["site_id"]) or return
      dataset = dataset_for(site)
      values = values_for(notification, ev)
      values = values.slice(*dataset.field_names) unless dataset.free?
      run = AutomationRun.find_by(id: notification.data["run_id"]) if notification.data["run_id"].present?
      dataset.record!(values, run: run)
    rescue ActiveRecord::ActiveRecordError, ArgumentError => e
      Rails.error.report(e, handled: true, context: { notification_id: notification.id, dataset: KEY })
      nil
    end

    # O conjunto do local: cria (nome no idioma da instalação) ou completa os campos que faltam.
    # Duas avaliações ao mesmo tempo no primeiro uso do local: quem perde a corrida
    # do índice único (site_id, key) usa o conjunto que a outra criou.
    def dataset_for(site)
      ds = Dataset.find_by(site_id: site.id, key: KEY) || create_dataset(site)
      return ds if ds.free?

      missing = FIELDS.except(*ds.field_names).first([ Dataset::MAX_FIELDS - ds.fields.size, 0 ].max)
      ds.update!(fields: ds.fields + missing.map { |n, t| { "name" => n, "type" => t } }) if missing.any?
      ds
    end

    def create_dataset(site)
      name = I18n.t("notifications.evaluation.dataset", locale: I18n.default_locale)
      Dataset.create!(site: site, key: KEY, name: name, fields: FIELDS.map { |n, t| { "name" => n, "type" => t } })
    rescue ActiveRecord::RecordNotUnique
      Dataset.find_by!(site_id: site.id, key: KEY)
    end

    def values_for(notification, ev)
      automation_id = notification.data["automation_id"]
      automation = Automation.find_by(id: automation_id)&.name if automation_id.present?
      { "automation_id" => automation_id.to_s.presence, "automation" => automation, "notification_id" => notification.id.to_s,
        "title" => notification.title, "body" => notification.body.presence, "result" => RESULTS.fetch(ev["result"], ev["result"]),
        "user" => ev["user"], "alerted_at" => notification.created_at, "answered_at" => ev["at"] }.compact
    end
  end
end
