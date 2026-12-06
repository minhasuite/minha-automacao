module Web
  # Automações da DSL (F6) e scripts (F8f, `kind: "script"`, mesmas telas).
  # Lista e execuções: qualquer papel no local. Criar, editar (editor de
  # blocos ou JSON avançado), publicar, voltar versão, simular, ligar/desligar,
  # campos do script, ações em massa e excluir: técnico ou dono. Publicar ou
  # executar o que comanda ponto sensível/crítico exige o papel do risco
  # (SiteMembership) e, no crítico, a confirmação da tela.
  class AutomationsController < ApplicationController
    STATES = { "ativas" => true, "desativadas" => false }.freeze

    def index
      @site = Site.find(params[:site_id])
      authorize_site!(@site, :view)
      @total = @site.automations.count
      @automations = filtered(@site.automations.includes(:area, :tags).ordered).to_a
      @labels = Automation.labels_in(@site.automations)
      @categories = helpers.category_options(@site.automations)
    end

    def new
      @site = Site.find(params[:site_id])
      authorize_site!(@site, :manage)
      @automation = @site.automations.new
    end

    def create
      @site = Site.find(params[:site_id])
      authorize_site!(@site, :manage)
      @automation = @site.automations.new(automation_params.except(:enabled))
      return render(:new, status: :unprocessable_content) unless @automation.save

      redirect_to edit_automation_path(@automation), notice: t("automations.flash.created")
    end

    # "Descreva a automação" (lista e Nova): a IA da instalação monta o rascunho
    # de uma automação nova e desligada; nada é publicado (Automations::Compose).
    def compose
      @site = Site.find(params[:site_id])
      authorize_site!(@site, :manage)
      automation, result = Automations::Compose.create!(@site, params[:text], user: current_user)
      notice = t("automations.compose.flash.created")
      notice = "#{notice} #{t('automations.compose.flash.dropped', names: result.dropped.first(5).to_sentence)}" if result.dropped.any?
      redirect_to edit_automation_path(automation), notice: notice
    rescue Automations::Compose::Error => e
      flash[:compose_text] = params[:text].to_s.first(Automations::Compose::MAX_TEXT)
      flash[:compose_no_ai] = true if e.reason == :no_ai
      redirect_to compose_back, alert: e.message
    end

    def edit
      load_automation(:manage)
      @draft = @automation.working_draft
      @errors = @automation.errors_in(@draft)
      @focus = params[:b]
      @sun = Automations::SunSuggestion.for_automation(@automation, @draft).index_by(&:path)
    end

    # Nome, modo, rótulos e ligar/desligar (a lista manda só `enabled`).
    def update
      load_automation(:manage)
      return redirect_to(back, alert: @automation.errors.full_messages.to_sentence) unless @automation.update(automation_params)

      notice = automation_params.keys == [ "enabled" ] ? t(@automation.enabled ? "automations.flash.turned_on" : "automations.flash.turned_off", name: @automation.name) : t("automations.flash.kind_saved", kind: @automation.kind_label)
      redirect_to back, notice: notice
    end

    def destroy
      load_automation(:manage)
      @automation.destroy!
      redirect_to list_path, notice: t("automations.flash.kind_deleted", kind: @automation.kind_label)
    end

    # Ações em massa da lista: ligar, desligar ou excluir as marcadas.
    def bulk
      @site = Site.find(params[:site_id])
      authorize_site!(@site, :manage)
      list = Automation.where(site_id: @site.id, id: Array(params[:ids]).compact_blank).to_a
      back = url_from(params[:back].presence) || site_automations_path(@site)
      return redirect_to(back, alert: t("automations.flash.pick_one")) if list.empty?

      redirect_to back, notice: bulk_apply(list)
    end

    # Operação do editor no rascunho (Automations::Editor).
    def draft
      load_automation(:manage)
      editor = Automations::Editor.new(@automation.working_draft, @site)
      focus = apply(editor)
      @automation.update!(draft: editor.definition)
      redirect_to edit_automation_path(@automation, b: focus, anchor: focus && "b-#{focus.tr('.', '-')}"),
                  notice: t(params[:op] == "sunset" ? "automations.sun_suggestion.switched" : "automations.flash.draft_saved")
    rescue KeyError => e
      redirect_to edit_automation_path(@automation), alert: t(e.message == "sol" ? "automations.sun_suggestion.unavailable" : "automations.flash.block_gone")
    end

    def publish
      load_automation(:manage)
      definition = @automation.working_draft
      errors = @automation.errors_in(definition)
      return redirect_to(edit_automation_path(@automation), alert: t("automations.flash.fix_first", errors: errors.first(3).to_sentence)) if errors.any?

      confirm_risk!(@automation.max_risk(definition))
      @automation.publish!(definition)
      key = @automation.script? || @automation.enabled ? "published" : "published_off"
      redirect_to edit_automation_path(@automation), notice: t("automations.flash.#{key}", version: @automation.version)
    end

    def discard
      load_automation(:manage)
      @automation.update!(draft: nil)
      redirect_to edit_automation_path(@automation), notice: t("automations.flash.draft_discarded")
    end

    def revert
      load_automation(:manage)
      old = @automation.versions.find_by!(version: params[:version].to_i)
      confirm_risk!(@automation.max_risk(old.definition))
      @automation.revert!(old.version)
      redirect_to edit_automation_path(@automation), notice: t("automations.flash.republished", old: old.version, version: @automation.version)
    end

    # O blueprint mudou: refaz o rascunho com as mesmas entradas.
    def rebuild
      load_automation(:manage)
      errors = @automation.blueprint ? @automation.blueprint.rebuild_draft!(@automation) : [ t("automations.flash.no_blueprint") ]
      return redirect_to(edit_automation_path(@automation), alert: errors.to_sentence) if errors.any?

      redirect_to edit_automation_path(@automation), notice: t("automations.flash.rebuilt", version: @automation.blueprint.version)
    end

    # Campos do script: adicionar, alterar ou remover (na hora, fora do rascunho).
    def fields
      load_automation(:manage)
      list = @automation.fields.deep_dup
      i = params[:index].to_i
      case params[:op]
      when "add" then list << field_params
      when "update" then list[i] = field_params if list[i]
      when "remove" then list.delete_at(i)
      end
      list = with_defaults(list)
      saved = @automation.update(fields: list)
      redirect_to edit_automation_path(@automation, anchor: "campos"), **(saved ? { notice: t("automations.flash.fields_saved") } : { alert: @automation.errors.full_messages.to_sentence })
    rescue ArgumentError => e
      redirect_to edit_automation_path(@automation, anchor: "campos"), alert: t("automations.flash.bad_default", error: e.message)
    end

    # ondaA1 (A8): o mesmo editor em YAML (`formato=yaml`), que também aceita
    # o YAML de automação ou script do HA colado (Automations::Yaml).
    def json
      load_automation(:manage)
      @yaml = params[:formato] == "yaml"
      @text = @yaml ? Automations::Yaml.dump(@automation.working_draft, @site) : JSON.pretty_generate(Automations::Dsl.with_keys(@automation.working_draft, @site))
    end

    def update_json
      load_automation(:manage)
      @yaml = params[:formato] == "yaml"
      @text = params[:definition].to_s
      raw, notes = @yaml ? Automations::Yaml.load(@text, @site, script: @automation.script?) : [ JSON.parse(@text), [] ]
      parsed = Automations::Dsl.normalize(raw, @site)
      @errors = @automation.errors_in(parsed)
      return render(:json, status: :unprocessable_content) if @errors.any?

      @automation.update!(draft: parsed)
      redirect_to edit_automation_path(@automation), notice: [ t("automations.flash.json_saved"), (t("automations.json.converted", list: notes.first(5).join("; ")) if notes.any?) ].compact.join(" ")
    rescue JSON::ParserError, Automations::Yaml::Error => e
      @errors = [ e.is_a?(JSON::ParserError) ? t("automations.flash.bad_json", error: e.message.truncate(160)) : e.message ]
      render :json, status: :unprocessable_content
    end

    # Formulário da simulação: valores hipotéticos dos pontos citados e a hora.
    def simulate
      load_automation(:manage)
      definition = params[:publicada] == "1" && @automation.published? ? @automation.definition : @automation.working_draft
      @points = @site.points.where(id: Automations::Dsl.point_ids(definition)).includes(:device).ordered.to_a
    end

    def run_simulation
      load_automation(:manage)
      published = params[:publicada] == "1" && @automation.published?
      definition = published ? @automation.definition : @automation.working_draft
      values = params.fetch(:points, {}).permit(*@site.points.pluck(:key)).to_h.compact_blank
      at = params[:at].presence && Time.zone.parse(params[:at].to_s)
      run = @automation.simulate!(points: values, at: at, definition: definition, skip_conditions: params[:skip_conditions] == "1",
                                  trigger: { "title" => "Simulação do #{published ? "versão #{@automation.version}" : 'rascunho'}" })
      redirect_to automation_run_path(run)
    end

    # Script com campos: formulário antes de executar.
    def run_form
      load_automation(:view)
      redirect_to edit_automation_path(@automation) unless @automation.script?
    end

    # Executar agora: a versão publicada, sem as condições (como no HA); no
    # script, com os campos do formulário.
    def run
      load_automation(:view)
      return redirect_to(back, alert: t("automations.flash.publish_first")) unless @automation.published?
      return run_script if @automation.script?

      confirm_risk!(@automation.max_risk(@automation.definition))
      run = @automation.fire!({ "type" => "manual", "title" => "Executar agora (#{current_user.name})", "user_id" => current_user.id }, skip_conditions: true)
      return redirect_to(back, alert: t("automations.flash.already_running", mode: @automation.mode_label.downcase)) unless run

      redirect_to automation_run_path(run)
    end

    # Gera (ou troca) o token do webhook; o endereço aparece só agora.
    def webhook
      load_automation(:manage)
      @automation.regenerate_webhook_token!
      flash[:webhook_url] = api_v1_automation_hook_url(token: @automation.webhook_token)
      redirect_to edit_automation_path(@automation, anchor: "webhook")
    end

    private

    def filtered(scope)
      scope = scope.where("automations.name ILIKE ?", "%#{Automation.sanitize_sql_like(params[:q].to_s.strip)}%") if params[:q].present?
      scope = scope.where(enabled: STATES[params[:estado]]) if STATES.key?(params[:estado])
      scope = scope.where(area_id: params[:area]) if params[:area].present?
      scope = scope.labeled(params[:rotulo]) if params[:rotulo].present?
      scope = scope.where(category: params[:categoria]) if params[:categoria].present?
      scope
    end

    def bulk_apply(list)
      case params[:op]
      when "enable"
        ok = list.select { |a| a.published? && !a.script? }
        ok.each { |a| a.update!(enabled: true) }
        t("automations.bulk.enabled", count: ok.size) + (ok.size < list.size ? t("automations.bulk.only_published") : "") + "."
      when "disable"
        list.each { |a| a.update!(enabled: false) }
        "#{t('automations.bulk.disabled', count: list.size)}."
      when "shadow_on", "shadow_off"
        list.each { |a| a.update!(shadow: params[:op] == "shadow_on") }
        "#{t(params[:op] == 'shadow_on' ? 'automations.bulk.shadow_on' : 'automations.bulk.shadow_off', count: list.size)}."
      when "delete"
        list.each(&:destroy!)
        "#{t('automations.bulk.deleted', count: list.size)}."
      else t("automations.bulk.nothing")
      end
    end

    def run_script
      values = @automation.field_values(params.fetch(:fields, {}).permit(*@automation.fields.pluck("name")).to_h)
      confirm_risk!(@automation.run_risk(values))
      run = @automation.run_script!(values, title: "Executar (#{current_user.name})", user: current_user)
      return redirect_to(back, alert: t("automations.flash.script_running", mode: @automation.mode_label.downcase)) unless run

      redirect_to automation_run_path(run)
    rescue ArgumentError => e
      redirect_to run_automation_path(@automation), alert: e.message.upcase_first
    end

    def field_params
      p = params.require(:field).permit(:name, :label, :type, :default, :required, :options)
      fd = { "name" => p[:name].to_s.strip.downcase, "label" => p[:label].to_s.squish.presence || p[:name].to_s.humanize,
             "type" => p[:type].to_s, "required" => p[:required] == "1", "default" => p[:default].to_s.strip.presence }
      fd["options"] = p[:options].to_s.split(",").map(&:strip).compact_blank if fd["type"] == "select"
      fd.compact
    end

    # Padrão em texto → tipo do campo (ArgumentError se não converte).
    def with_defaults(list)
      probe = Automation.new(site: @site, kind: "script", fields: list)
      list.map { |fd| fd["default"].is_a?(String) ? fd.merge("default" => probe.cast_fields(fd["name"] => fd["default"])[fd["name"]]) : fd }
    end

    # Devolve o bloco para focar depois de salvar.
    def apply(editor)
      target = params[:target].to_s
      case params[:op]
      when "add" then editor.add(target, params[:type].to_s)
      when "update" then editor.update(target, params.fetch(:block, {}).permit(*Automations::Dsl.form_fields, **Automations::Dsl.array_form_fields, fields: {}).to_h)
      when "move" then editor.move(target, params[:dir])
      when "remove" then editor.remove(target) && nil
      when "toggle" then editor.toggle(target)
      when "duplicate" then editor.duplicate(target)
      when "sunset" then editor.use_sunset(target, sun_offset(target))
      else raise KeyError, "op"
      end
    end

    # Deslocamento sugerido para o gatilho (recalculado aqui, nunca vindo do formulário). Automação de
    # blueprint não troca: o blueprint refaz o rascunho.
    def sun_offset(target)
      raise KeyError, "sol" if @automation.blueprint_id

      s = Automations::SunSuggestion.for_automation(@automation).find { |x| x.path == target && x.location }
      s ? s.offset_min : raise(KeyError, "sol")
    end

    def load_automation(action)
      @automation = Automation.find(params[:id])
      @site = @automation.site
      authorize_site!(@site, action)
    end

    # Volta para a tela de onde veio o pedido (lista ou Nova), com o texto preservado.
    def compose_back = params[:from] == "nova" ? new_site_automation_path(@site) : site_automations_path(@site)

    def list_path = @automation.script? ? site_scripts_path(@site) : site_automations_path(@site)
    def back = url_from(params[:back].presence) || edit_automation_path(@automation)

    def automation_params
      params.require(:automation).permit(:name, :description, :mode, :max_runs, :area_id, :enabled, :icon, :label_list, :category, :shadow).tap do |p|
        p[:area_id] = p[:area_id].presence if p.key?(:area_id)
      end
    end

    # Papel do risco dos pontos comandados; crítico pede a confirmação da tela.
    def confirm_risk!(risk)
      authorize_site!(@site, :command, risk: risk)
      return if risk != "critical" || params[:confirm_critical] == "1"

      raise SiteMembership::Forbidden, t("automations.flash.critical", kind: @automation.kind_label.downcase)
    end
  end
end
