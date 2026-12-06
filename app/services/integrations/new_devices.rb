module Integrations
  # Aviso de aparelho novo achado na varredura (issues#122): o próprio aviso
  # adota ("Adicionar em <cômodo>") ou ignora, sem abrir a tela.
  #
  # - Até MAX_EACH novos: um aviso por aparelho (dedup por aparelho); acima
  #   disso, um só com "Adicionar todos" e "Ignorar todos".
  # - O botão leva o que fazer no próprio action (`adopt`: {integration_id,
  #   entry_ids, picks: {id → área}}, `ignore`: {integration_id, entry_ids});
  #   `Notification#respond!` chama `respond` (gancho irmão do comando).
  # - Crítico (`Integrations.critical?`) nunca tem "Adicionar": o toque no
  #   corpo abre os encontrados. O toque reconfere tudo pelo inventário.
  # - Adotar só cria o aparelho e lê o estado (`Integrations.adopt!`): nenhum
  #   comando sai para o aparelho.
  module NewDevices
    MAX_EACH = 3

    module_function

    def notify(integration, fresh)
      site = integration.site
      areas = site.areas.to_a
      last = last_area_id(integration)
      I18n.with_locale(I18n.default_locale) do
        if fresh.size <= MAX_EACH
          fresh.each { |e| notify_one(integration, e, suggest(site, e, areas, last), areas) }
        else
          notify_many(integration, fresh, areas, last)
        end
      end
    end

    # Cômodo sugerido: 1) cômodo da nuvem; 2) palavra(s) do nome igual ao nome
    # de uma área do local; 3) área do último aparelho adotado desta
    # integração; 4) sem área (""). → "" | uuid | "new:Nome".
    def suggest(site, e, areas = site.areas.to_a, last = nil)
      return Integrations.suggest_area(site, e["room"], areas) if e["room"].present?

      name = " #{words(e['name'])} "
      by_name = areas.select { |a| words(a.name).present? && name.include?(" #{words(a.name)} ") }.max_by { |a| a.name.length }
      return by_name.id if by_name

      last.to_s
    end

    def words(text) = I18n.transliterate(text.to_s).downcase.gsub(/[^a-z0-9]+/, " ").squish

    def last_area_id(integration)
      Device.where(integration_id: integration.id).where.not(area_id: nil).order(Arel.sql("discovered_at DESC NULLS LAST"), created_at: :desc).pick(:area_id)
    end

    def area_label(ref, areas)
      return ref.delete_prefix("new:") if ref.to_s.start_with?("new:")

      areas.find { |a| a.id == ref }&.name if ref.present?
    end

    def notify_one(integration, e, ref, areas)
      label = area_label(ref, areas)
      actions = []
      unless Integrations.critical?(e)
        actions << { "id" => "adotar", "title" => label ? I18n.t("new_devices.add_in", area: label) : I18n.t("new_devices.add_no_area"),
                     "adopt" => { "integration_id" => integration.id, "entry_ids" => [ e["id"] ], "picks" => { e["id"] => ref } } }
      end
      actions << { "id" => "ignorar", "title" => I18n.t("new_devices.ignore"), "ignore" => { "integration_id" => integration.id, "entry_ids" => [ e["id"] ] } }
      deliver(integration, I18n.t("new_devices.title_one"), I18n.t("new_devices.body_one", integration: integration.name, name: e["name"]),
              actions, "integracao:#{integration.id}:#{e['id']}")
    end

    def notify_many(integration, fresh, areas, last)
      ids = fresh.map { |e| e["id"] }
      picks = fresh.reject { |e| Integrations.critical?(e) }.to_h { |e| [ e["id"], suggest(integration.site, e, areas, last) ] }
      names = I18n.t("new_devices.and_more", names: fresh.first(MAX_EACH).map { |e| e["name"] }.join(", "), count: fresh.size - MAX_EACH)
      actions = []
      if picks.any?
        actions << { "id" => "adotar", "title" => I18n.t("new_devices.add_all"),
                     "adopt" => { "integration_id" => integration.id, "entry_ids" => ids, "picks" => picks } }
      end
      actions << { "id" => "ignorar", "title" => I18n.t("new_devices.ignore_all"), "ignore" => { "integration_id" => integration.id, "entry_ids" => ids } }
      deliver(integration, I18n.t("new_devices.title_many", count: fresh.size), I18n.t("new_devices.body_many", integration: integration.name, names: names),
              actions, "integracao:#{integration.id}:#{Digest::SHA1.hexdigest(ids.sort.join(','))}")
    end

    def deliver(integration, title, body, actions, dedup_key)
      url = Rails.application.routes.url_helpers.found_integration_path(integration)
      Notifier.notify!(kind: "integracao", title: title, body: body, dedup_key: dedup_key,
                       data: { "integration_id" => integration.id, "site_id" => integration.site_id, "url" => url, "actions" => actions })
    end

    # Botão tocado (Notification#respond!). Sem papel de gerenciar o local,
    # integração sumida ou botão sem `adopt`/`ignore`: nada acontece.
    def respond(action, user)
      spec = action["adopt"] || action["ignore"]
      return unless spec.is_a?(Hash)

      integration = Integration.find_by(id: spec["integration_id"]) or return
      return unless SiteMembership.allowed?(integration.site.role_for(user), :manage)

      action["adopt"] ? adopt(integration, spec, user) : integration.ignore!(spec["entry_ids"])
    end

    def adopt(integration, spec, user)
      by_id = integration.found.index_by { |e| e["id"] }
      ids = Array(spec["entry_ids"]).map(&:to_s)
      # Crítico nunca entra pelo aviso (nem com action forjada): só pela tela.
      picks = spec["picks"].to_h.transform_keys(&:to_s).select { |id, _| ids.include?(id) && by_id[id] && !Integrations.critical?(by_id[id]) }
      known = Integrations.matched_ids(integration)
      count = Integrations.adopt!(integration, picks)
      review = ids.count { |id| by_id[id] && !known.include?(id) && Integrations.critical?(by_id[id]) }
      I18n.with_locale(locale_of(user)) { confirm(integration, ids, by_id, picks, count, review, user) }
    end

    def confirm(integration, ids, by_id, picks, count, review, user)
      title = if ids.one? && count == 1
        device = integration.site.devices.where(integration_id: integration.id, external_id: ids.first).includes(:area).first
        area = device&.area&.name
        area ? I18n.t("new_devices.added_in", name: device.name, area: area) : I18n.t("new_devices.added_no_area", name: by_id[ids.first]["name"])
      elsif ids.one? && review.zero?
        I18n.t("new_devices.already", name: by_id[ids.first]&.dig("name") || ids.first) if picks.any?
      else
        I18n.t("new_devices.added_many", count: count)
      end
      return unless title

      body = I18n.t("new_devices.to_review", count: review) if review.positive?
      Notifier.notify!(kind: "integracao", user: user, title: title, body: body,
                       data: { "integration_id" => integration.id, "site_id" => integration.site_id,
                               "url" => Rails.application.routes.url_helpers.found_integration_path(integration) })
    end

    def locale_of(user) = user.dashboard_prefs.to_h["locale"].presence_in(I18n.available_locales.map(&:to_s)) || I18n.default_locale
  end
end
