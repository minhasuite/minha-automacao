module Notifications
  # Grava as preferências (Configurações → Notificações e a API): as da pessoa
  # sempre; as da casa (silêncio dos canais da casa e janela de juntar) só
  # para administradores. Valores fora do formato voltam ao padrão.
  # O e-mail mensal da casa (`MonthlyEmail`) é validado antes de tudo: inválido levanta `Invalid` e nada é salvo.
  module Settings
    # Pedido recusado; `errors` por campo (ActiveModel::Errors).
    class Invalid < StandardError
      attr_reader :errors

      def initialize(errors)
        @errors = errors
        super(errors.full_messages.to_sentence)
      end
    end

    module_function

    def update(user, params)
      params = params.to_h.stringify_keys
      email = monthly_email(user, params)
      raise Invalid, email.errors if email&.invalid?

      prefs = Notifications.user_prefs(user)
      prefs["quiet"] = window(params, "quiet", prefs["quiet"])
      prefs["digest"] = { "enabled" => bool(params["digest_enabled"]), "at" => time(params["digest_at"], prefs.dig("digest", "at")) }
      # Relatório mensal: só quem manda o campo (app antigo não apaga a escolha feita na web).
      if params.key?("monthly_enabled")
        prefs["monthly"] = { "enabled" => bool(params["monthly_enabled"]), "at" => time(params["monthly_at"], prefs.dig("monthly", "at")) }
      end
      prefs["mute_hours"] = params["mute_hours"].to_i.presence_in(MUTE_HOURS) || prefs["mute_hours"]
      Notifications.save_user!(user, prefs)
      house_quiet = user.admin? && params.key?("house_quiet_enabled")
      return unless house_quiet || email

      house = Notifications.house_prefs(user.tenant)
      if house_quiet
        house["quiet"] = window(params, "house_quiet", house["quiet"])
        house["merge_s"] = params["merge_s"].to_i.presence_in(MERGE_CHOICES) || 0 if params.key?("merge_s")
      end
      house["monthly_email"] = email.to_house(house["monthly_email"]) if email
      Notifications.save_house!(user.tenant, house)
    end

    # Só administrador e só quando o pedido traz `monthly_email_enabled` (app antigo e PATCH parcial não apagam).
    def monthly_email(user, params)
      return nil unless user.admin? && params.key?("monthly_email_enabled")

      MonthlyEmail.from_params(Notifications.house_prefs(user.tenant), params)
    end

    def window(params, prefix, current)
      { "enabled" => bool(params["#{prefix}_enabled"]), "from" => time(params["#{prefix}_from"], current["from"]),
        "to" => time(params["#{prefix}_to"], current["to"]) }
    end

    def bool(v) = ActiveModel::Type::Boolean.new.cast(v) == true
    def time(v, fallback) = TIME.match?(v.to_s[0, 5]) ? v.to_s[0, 5] : fallback

    # O que a tela e a API mostram.
    def show(user)
      prefs = Notifications.user_prefs(user)
      out = { "quiet" => prefs["quiet"], "digest" => prefs["digest"], "monthly" => prefs["monthly"], "mute_hours" => prefs["mute_hours"].to_i,
              "mutes" => Notifications.mute_list(user).map { |m| m.merge("until" => m["until"].iso8601) } }
      out["house"] = house(user.tenant) if user.admin?
      out
    end

    def house(tenant)
      prefs = Notifications.house_prefs(tenant)
      email = prefs["monthly_email"]
      prefs.slice("quiet", "merge_s").merge("monthly_email" => { "enabled" => email["enabled"] == true, "at" => email["at"],
                                                                "to" => Array(email["to"]), "deliverable" => ApplicationMailer.deliverable? })
    end
  end
end
