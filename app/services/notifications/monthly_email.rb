module Notifications
  # Os campos do e-mail mensal da casa em Notificações → Preferências e na API (issues#152): ligado, hora e de 1 a 5
  # destinatários (quem recebe não precisa ser usuário). Valida antes de qualquer gravação: e-mail inválido, repetido
  # (sem diferenciar maiúsculas), mais de 5 ou ligado sem ninguém = nada é salvo. Os erros ficam em
  # `monthly_email_to`, o nome do campo, para a tela mostrar embaixo dele e a API devolver por campo.
  class MonthlyEmail
    include ActiveModel::Model

    MAX = 5
    EMAIL = URI::MailTo::EMAIL_REGEXP

    attr_accessor :monthly_email_enabled, :monthly_email_at, :monthly_email_to

    validate :recipients

    # O que está salvo nas preferências da casa (a tela abre com isto).
    def self.from_house(house)
      email = house["monthly_email"].to_h
      new(monthly_email_enabled: email["enabled"] == true, monthly_email_at: email["at"], monthly_email_to: Array(email["to"]))
    end

    # O pedido sobre o que está salvo: hora fora do formato fica a salva; sem `monthly_email_to`, a lista salva.
    def self.from_params(house, params)
      current = from_house(house)
      new(monthly_email_enabled: Settings.bool(params["monthly_email_enabled"]),
          monthly_email_at: Settings.time(params["monthly_email_at"], current.monthly_email_at),
          monthly_email_to: params.key?("monthly_email_to") ? parse(params["monthly_email_to"]) : current.monthly_email_to)
    end

    # Texto ("a@x.com, b@y.com", um por linha também vale) ou lista (a da API, ou ["a@x.com,b@y.com"] de um campo
    # `multiple` que o navegador manda como array).
    def self.parse(value) = Array(value).flat_map { |v| v.to_s.split(/[\s,;]+/) }.compact_blank

    # Mescla nas preferências da casa, sem perder a marca do mês enviado (`sent`).
    def to_house(email) = email.to_h.merge("enabled" => monthly_email_enabled, "at" => monthly_email_at, "to" => monthly_email_to)

    private

    def recipients
      list = Array(monthly_email_to)
      bad = list.grep_v(EMAIL)
      errors.add(:monthly_email_to, I18n.t("notifications.monthly_email.errors.invalid", emails: bad.join(", "))) if bad.any?
      errors.add(:monthly_email_to, I18n.t("notifications.monthly_email.errors.repeated")) if list.map(&:downcase).uniq.size < list.size
      errors.add(:monthly_email_to, I18n.t("notifications.monthly_email.errors.too_many", count: MAX)) if list.size > MAX
      errors.add(:monthly_email_to, I18n.t("notifications.monthly_email.errors.blank")) if monthly_email_enabled && list.empty?
    end
  end
end
