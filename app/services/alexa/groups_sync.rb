module Alexa
  # Áreas do MA → grupos de casa inteligente da conta Alexa (issues#305;
  # docs/integracoes.md, "Grupos da Alexa"). Cada área do local com ponto
  # exposto na ponte Matter ou Echo da integração vira um grupo com o mesmo
  # nome, e cada um desses aparelhos entra no grupo da sua área.
  #
  # Regras duras:
  # - `plan` só lê a conta (a prévia); só `apply!` escreve.
  # - Só sai de um grupo o que é do MA: endpoint da ponte (serial = id de um
  #   ponto deste local) ou Echo desta integração. Membro manual fica.
  # - Grupo que o MA não criou nunca é apagado; o que ele criou e ficou sem
  #   nenhum membro (nem manual) é apagado e sai do vínculo.
  # - Vínculo área ↔ grupo em `integration.settings["groups"]`
  #   ({area_id => {id, name, created_by_ma}}); última vez em `groups_sync`;
  #   a automática em `groups_auto` (padrão falso).
  class GroupsSync
    BRIDGE = "matter".freeze
    DEBOUNCE = 60 # segundos: várias mudanças seguidas = uma sincronização
    # matter-bridge/index.js: serialNumber/uniqueId = String(point.id).slice(0, 32).
    SERIAL_MAX = 32
    SERIAL_KEYS = %w[serialnumber uniqueid matteruniqueid].freeze
    Stale = Class.new(StandardError)

    # kind: "point" | "echo"; appliance_id nil = não achado na conta.
    Member = Data.define(:kind, :id, :name, :area_id, :appliance_id)

    Plan = Data.define(:creates, :updates, :deletes, :unlinks, :conflicts, :no_area, :not_found, :links, :appliance_names) do
      def changes? = [ creates, updates, deletes, unlinks ].any?(&:any?)
      def renames = updates.select { |u| u[:rename] }
      def adds = creates.flat_map { |c| c[:members].map { |m| [ m.name, c[:name] ] } } + updates.flat_map { |u| u[:add].map { |m| [ m.name, u[:rename] || u[:group]["name"] ] } }
      def removals = updates.flat_map { |u| u[:remove].map { |id| [ appliance_names.fetch(id, id), u[:group]["name"] ] } }

      def counts
        { created: creates.size, renamed: renames.size, deleted: deletes.size, unlinked: unlinks.size, added: adds.size,
          removed: removals.size, conflicts: conflicts.size, not_found: not_found.size, no_area: no_area.size }
      end

      # O que a prévia mostrou: aplicar confere que nada mudou na conta nem no MA desde então.
      def digest
        ops = [ creates.map { |c| [ c[:area_id], c[:name], c[:members].map(&:appliance_id).sort ] },
                updates.map { |u| [ u[:group]["groupId"], u[:rename], u[:after].sort ] },
                deletes.map { |d| d[:group]["groupId"] }, unlinks.map { |d| d[:group]["groupId"] } ]
        Digest::SHA256.hexdigest(ops.to_json)[0, 16]
      end
    end

    @due = Concurrent::Map.new

    class << self
      def key(name) = BridgeExposure.name_key(name)

      # Id do ponto que a ponte publicou neste aparelho da Alexa (serial/uniqueId), ou nil.
      def bridge_serial(appliance)
        details = appliance["additionalApplianceDetails"].to_h
        details = details["additionalApplianceDetails"].to_h.merge(details.except("additionalApplianceDetails"))
        found = appliance.merge(details).find { |k, v| SERIAL_KEYS.include?(k.to_s.downcase) && v.present? }
        found&.last&.to_s
      end

      def echo_serials(appliance) = Array(appliance["alexaDeviceIdentifierList"]).filter_map { |i| i["dmsDeviceSerialNumber"].presence }

      def matter_on?(tenant) = Bridges::MatterService.enabled?(tenant) || Bridges.status(Bridges::MatterBridge, tenant).present?
      def auto?(integration) = integration.settings["groups_auto"] == true

      # A automática roda? Ligada, conta sem erro de credencial e ponte Matter ligada.
      def auto_ready?(integration) = auto?(integration) && !integration.auth_error? && matter_on?(integration.tenant)

      # Algo que mexe nos grupos mudou no local (área, área do ponto/aparelho,
      # exposição na ponte, varredura das Echo): enfileira uma sincronização
      # (debounce por local), só se a automática estiver ligada. Nunca atrapalha quem gravou.
      def touch(site_id)
        return unless site_id

        integration = ActsAsTenant.without_tenant do
          Integration.where(site_id: site_id, driver: "alexa").where("settings @> ?", { groups_auto: true }.to_json).first
        end or return
        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        last = @due[site_id]
        return if last && now - last < DEBOUNCE

        @due[site_id] = now
        AlexaGroupsSyncJob.set(wait: DEBOUNCE.seconds).perform_later(integration.id)
      rescue StandardError => e
        Rails.logger.warn("[alexa] grupos: #{e.message.truncate(160)}")
      end

      def reset! = @due.clear
    end

    attr_reader :integration, :site

    def initialize(integration, client: nil)
      @integration = integration
      @site = integration.site
      @client = client
    end

    def client = @client ||= Drivers::Alexa.client_for(integration)

    # Prévia: só lê a conta.
    def plan = @plan ||= build_plan

    # Aplica a prévia. `expected` = digest que a pessoa viu (nil na automática).
    def apply!(user: nil, source: "manual", expected: nil)
      current = plan
      raise Stale, I18n.t("alexa_groups.flash.stale") if expected && expected != current.digest

      Shadow.for_site(site) { Shadow.block!("Grupos da Alexa (#{site.name})") }
      created = {}
      original = links
      current.creates.each do |c|
        id = client.create_group(c[:name], c[:members].map(&:appliance_id))
        created[c[:area_id].to_s] = { "id" => id, "name" => c[:name], "created_by_ma" => true }
        integration.merge_settings!("groups" => original.merge(created)) # grupo criado nunca fica sem vínculo
      end
      current.updates.each { |u| client.update_group(u[:group], name: u[:rename] || u[:group]["name"], appliance_ids: u[:after]) }
      current.deletes.each { |d| client.delete_group(d[:group]["groupId"]) }
      counts = current.counts
      integration.merge_settings!("groups" => current.links.merge(created),
                                  "groups_sync" => { "at" => Time.current.iso8601, "ok" => true, "source" => source, "counts" => counts })
      integration.ok!
      audit!(user, source, counts)
      counts
    rescue Client::Error => e
      integration.error!(e) unless Transient.retryable?(e)
      integration.merge_settings!("groups_sync" => { "at" => Time.current.iso8601, "ok" => false, "source" => source, "error" => e.message.truncate(200) })
      raise
    end

    private

    def links = integration.settings["groups"].to_h.deep_dup

    def audit!(user, source, counts)
      AuditEvent.create!(tenant_id: integration.tenant_id, user_id: user&.id, action: "alexa.groups_sync", auditable_type: "Integration",
                         auditable_id: integration.id, details: counts.merge(site_id: site.id, source: source))
    rescue StandardError => e
      Rails.logger.warn("[audit] #{e.class}: #{e.message}")
    end

    # Pontos expostos na ponte Matter (o que ela publica: ponto ligado e de tipo que ela entende) → [ponto, nome].
    def exposed
      bridge = Bridges[BRIDGE]
      BridgeExposure.where(bridge: BRIDGE, site_id: site.id).includes(point: :device).filter_map do |e|
        p = e.point
        [ p, e.label ] if p && !p.disabled && bridge.type_for(p)
      end
    end

    # Echo desta integração (as que falam: famílias de Alexa::Import::SPEAKERS ganham o ponto `speaker`).
    def echos
      site.devices.where(driver: "alexa", integration_id: integration.id, removed_at: nil)
          .where(id: Point.where(capability: "speaker").select(:device_id)).order(:name).to_a
    end

    def build_plan
      appliances = client.appliances
      groups = client.groups
      point_ids = site.points.pluck(:id).index_by { |id| id.to_s[0, SERIAL_MAX] }
      echo_list = echos
      echo_by_serial = echo_list.index_by(&:external_id)
      point_app = {}
      echo_app = {}
      appliances.each do |a|
        serial = self.class.bridge_serial(a)
        point_app[point_ids[serial[0, SERIAL_MAX]]] = a["applianceId"] if serial && point_ids[serial[0, SERIAL_MAX]]
        self.class.echo_serials(a).each { |s| echo_app[s] = a["applianceId"] if echo_by_serial[s] }
      end
      ours = (point_app.values + echo_app.values).to_set
      members = exposed.map { |p, label| Member.new("point", p.id, label, p.effective_area_id, point_app[p.id]) } +
                echo_list.map { |d| Member.new("echo", d.id, d.name, d.area_id, echo_app[d.external_id]) }
      areas = site.areas.index_by(&:id)
      no_area = members.select { |m| m.area_id.nil? || !areas.key?(m.area_id) }
      not_found = (members - no_area).select { |m| m.appliance_id.nil? }
      wanted = (members - no_area - not_found).group_by(&:area_id)
      compute(areas, groups, wanted, ours, appliances, no_area, not_found)
    end

    def compute(areas, groups, wanted, ours, appliances, no_area, not_found)
      key = self.class.method(:key)
      by_id = groups.index_by { |g| g["groupId"] }
      current_links = links.select { |_area, l| by_id.key?(l["id"]) } # grupo apagado no app Alexa: vínculo velho cai
      linked_ids = current_links.values.map { |l| l["id"] }.to_set
      final = {}
      creates, updates, deletes, unlinks, conflicts = [], [], [], [], []
      handled = Set.new

      wanted.each do |area_id, ms|
        area = areas[area_id]
        link = current_links[area_id.to_s]
        group = link && by_id[link["id"]]
        created = link ? link["created_by_ma"] == true : false
        group ||= groups.find { |g| key.(g["name"]) == key.(area.name) && !linked_ids.include?(g["groupId"]) && !handled.include?(g["groupId"]) }
        next creates << { area_id: area_id, name: area.name, members: ms } unless group

        handled << group["groupId"]
        final[area_id.to_s] = { "id" => group["groupId"], "name" => area.name, "created_by_ma" => created }
        rename = nil
        if key.(group["name"]) != key.(area.name)
          if groups.any? { |g| g["groupId"] != group["groupId"] && key.(g["name"]) == key.(area.name) }
            conflicts << { area: area.name, group: group["name"] }
          else
            rename = area.name
          end
        end
        current = Array(group["applianceIds"])
        ids = ms.map(&:appliance_id)
        add = ms.reject { |m| current.include?(m.appliance_id) }
        remove = current.select { |id| ours.include?(id) && !ids.include?(id) }
        next unless rename || add.any? || remove.any?

        updates << { group: group, rename: rename, add: add, remove: remove, after: (current - remove) | ids }
      end

      current_links.each do |area_id, link|
        next if handled.include?(link["id"])

        group = by_id[link["id"]]
        current = Array(group["applianceIds"])
        remove = current.select { |id| ours.include?(id) }
        rest = current - remove
        if rest.empty?
          (link["created_by_ma"] == true ? deletes : unlinks) << { area_id: area_id, group: group }
          next
        end
        updates << { group: group, rename: nil, add: [], remove: remove, after: rest } if remove.any?
        final[area_id] = link if areas.key?(area_id) # área apagada: o grupo (com membro manual) fica, sem vínculo
      end

      Plan.new(creates: creates, updates: updates, deletes: deletes, unlinks: unlinks, conflicts: conflicts, no_area: no_area,
               not_found: not_found, links: final, appliance_names: appliances.to_h { |a| [ a["applianceId"], a["friendlyName"].presence || a["applianceId"] ] })
    end
  end
end
