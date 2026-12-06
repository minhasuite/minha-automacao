module Web
  # Agenda por horário ou sol (Schedule).
  class SchedulesController < AutomationController
    self.model = Schedule
    self.label = "Agenda"

    # `?sol=1` (o "Usar pôr do sol" das regras, issues#124): o formulário abre
    # preenchido com o pôr do sol e o deslocamento sugerido, sem gravar.
    def edit
      load_record
      @sun = Automations::SunSuggestion.for_schedule(@record)
      if params[:sol].present? && @sun&.location
        @record.assign_attributes(kind: "sunset", offset_min: @sun.offset_min)
        @sun_filled = true
      end
      render "web/automation/edit"
    end

    private

    def defaults = { point_id: params[:point_id], command: "on", time_of_day: "17:00" }
    def permitted = [ :name, :kind, :time_of_day, :offset_min, :point_id, :scene_id, :command, :value, :enabled, { days: [] } ]
  end
end
