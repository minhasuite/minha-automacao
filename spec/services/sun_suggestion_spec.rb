require "rails_helper"

# issues#124: sugestão do pôr do sol para luz por hora fixa (Automations::SunSuggestion) e o check
# "Luzes com hora fixa" da Saúde.
RSpec.describe Automations::SunSuggestion do
  let(:tenant) { create(:tenant) }
  let!(:site) { within(tenant) { create(:site, name: "Casa", latitude: -23.55, longitude: -46.63, timezone: "America/Sao_Paulo") } }
  let!(:device) { within(tenant) { create(:device, site: site, name: "Quadro") } }
  let!(:lamp) { within(tenant) { create(:point, device: device, name: "Luz da sala", key: "sala.luz") } }
  let!(:dimmer) { within(tenant) { create(:point, device: device, name: "Pendente", key: "sala.pendente", capability: "dimmer") } }
  let!(:pump) { within(tenant) { create(:point, device: device, name: "Bomba", key: "jardim.bomba") } }
  let(:today) { Date.new(2026, 12, 5) }
  let(:zone) { ActiveSupport::TimeZone["America/Sao_Paulo"] }

  # Pôr do sol mais cedo do ano em SP, calculado aqui dia a dia (minutos do dia, hora local).
  let(:earliest) do
    (Date.new(2026, 1, 1)..Date.new(2026, 12, 31)).map { |d| t = Sun.at("sunset", d, -23.55, -46.63, zone).in_time_zone(zone); (t.hour * 60) + t.min }.min
  end

  def definition(triggers, actions) = { "triggers" => triggers, "conditions" => [], "actions" => actions }
  def at(hhmm, **extra) = { "type" => "time", "at" => hhmm, **extra }
  def on(point, command = "on", value = nil) = { "type" => "command", "point" => point.id, "command" => command, "value" => value }.compact
  def suggest(defn) = within(tenant) { described_class.for_definition(site, defn, today: today) }

  around { |ex| Rails.cache.clear; ex.run }

  it "liga luz às 17:00: sugere o pôr do sol com o deslocamento pelo pôr do sol mais cedo do ano (5 min)" do
    s = suggest(definition([ at("17:00", "days" => [ 1, 2, 3 ]) ], [ on(lamp) ])).sole
    expected = (((17 * 60) - earliest) / 5.0).round * 5
    expect(s.offset_min).to eq(expected)
    expect(s.offset_min).to be_between(-40, -15) # SP: o mais cedo do ano fica perto das 17:25
    expect(s.offset_min % 5).to eq(0)
    expect(s).to have_attributes(path: "triggers.0", at: "17:00", location: true, earliest: format("%<h>02d:%<m>02d", h: earliest / 60, m: earliest % 60))
    sunset = Sun.at("sunset", today, -23.55, -46.63, zone).in_time_zone(zone)
    expect(s.today_sunset).to eq(sunset)
    expect(s.lit_today).to eq(sunset + s.offset_min.minutes)
    expect(s.latest > s.earliest).to be(true)
    expect(s.when_label).to eq("ao pôr do sol #{format('%+d', s.offset_min)} min")
  end

  it "dimmer em set > 0, cena que liga luz e ação dentro de um se/então contam; o deslocamento zero vira só 'ao pôr do sol'" do
    expect(suggest(definition([ at("18:00") ], [ on(dimmer, "set", 60) ]))).to be_present
    expect(suggest(definition([ at("18:00") ], [ on(dimmer, "set", 0) ]))).to eq([])
    scene = within(tenant) { Scene.create!(site: site, name: "Noite", items: [ { point_id: lamp.id, command: "on" } ]) }
    expect(suggest(definition([ at("18:00") ], [ { "type" => "scene", "scene" => scene.id } ]))).to be_present
    nested = { "type" => "if", "conditions" => [], "then" => [ on(lamp) ] }
    expect(suggest(definition([ at("18:00") ], [ nested ]))).to be_present
    zero = format("%<h>02d:%<m>02d", h: earliest / 60, m: (earliest % 60) / 5 * 5)
    s = suggest(definition([ at(zero) ], [ on(lamp) ])).sole
    expect(s.offset_min.abs).to be <= 5
    expect(s.when_label).to eq("ao pôr do sol") if s.offset_min.zero?
  end

  it "ação que não é luz, gatilho a cada/no horário do ponto, desligar e hora a mais de 2 h do sol: nada" do
    expect(suggest(definition([ at("17:00") ], [ on(pump) ]))).to eq([])
    expect(suggest(definition([ { "type" => "time", "every" => "10m" } ], [ on(lamp) ]))).to eq([])
    expect(suggest(definition([ { "type" => "time", "at_point" => lamp.id } ], [ on(lamp) ]))).to eq([])
    expect(suggest(definition([ at("23:30") ], [ on(lamp, "off") ]))).to eq([])
    expect(suggest(definition([ at("06:00") ], [ on(lamp) ]))).to eq([])
    expect(suggest(definition([ at("14:00") ], [ on(lamp) ]))).to eq([])
    expect(suggest(definition([ at("17:00", "enabled" => false) ], [ on(lamp) ]))).to eq([])
    expect(suggest(definition([ at("17:00") ], [ on(lamp).merge("enabled" => false) ]))).to eq([])
  end

  it "círculo polar (dia sem pôr do sol): sem sugestão" do
    site.update!(latitude: 78.2, longitude: 15.6, timezone: "Europe/Stockholm")
    expect(suggest(definition([ at("17:00") ], [ on(lamp) ]))).to eq([])
  end

  it "local sem latitude/longitude: a nota pede a localização (sem números)" do
    site.update!(latitude: nil, longitude: nil)
    s = suggest(definition([ at("17:00") ], [ on(lamp) ])).sole
    expect(s).to have_attributes(location: false, offset_min: nil, at: "17:00")
  end

  it "script não recebe; o gatilho novo mantém dias e id" do
    a = within(tenant) { Automation.create!(site: site, name: "Script", kind: "script", draft: { "actions" => [ on(lamp) ] }) }
    expect(within(tenant) { described_class.for_automation(a) }).to eq([])
    tr = at("17:00", "days" => [ 1, 5 ], "id" => "noite")
    expect(described_class.sun_trigger(tr, -25)).to eq("type" => "sun", "event" => "sunset", "offset" => "-25m", "days" => [ 1, 5 ], "id" => "noite")
    expect(described_class.sun_trigger(at("17:00"), 0)).to eq("type" => "sun", "event" => "sunset")
  end

  it "editor: a operação troca só o gatilho de horário" do
    editor = Automations::Editor.new(definition([ at("17:00", "id" => "x") ], [ on(lamp) ]), site)
    editor.use_sunset("triggers.0", -25)
    expect(editor.definition["triggers"]).to eq([ { "type" => "sun", "event" => "sunset", "offset" => "-25m", "id" => "x" } ])
    expect { editor.use_sunset("triggers.0", -25) }.to raise_error(KeyError, "sol")
    expect { editor.use_sunset("actions.0", -25) }.to raise_error(KeyError)
  end

  describe Health::Checks::SunLights do
    def run = Health.run(tenant, only: "sun_lights").sole

    def publish(defn, enabled: true)
      within(tenant) do
        Automation.create!(site: site, name: "Luz 17h", draft: defn).tap { |a| a.publish!; a.update!(enabled: enabled) }
      end
    end

    it "é informativa e, sem nenhuma luz por hora fixa, mostra um ok" do
      expect(described_class.alerts?).to be(false)
      expect(Health::CHECKS).to include("SunLights")
      expect(run.items.map(&:status)).to eq([ "ok" ])
      expect(run.items.sole.title).to eq("Nenhuma luz por hora fixa")
    end

    it "um warn por automação publicada e ligada e por agenda ligada, com chave estável e link para editar" do
      a = publish(definition([ at("17:00") ], [ on(lamp) ]))
      publish(definition([ at("17:00") ], [ on(lamp) ]), enabled: false)
      publish(definition([ at("23:30") ], [ on(lamp, "off") ]))
      sc = within(tenant) { Schedule.create!(site: site, name: "Varanda", point: lamp, command: "on", kind: "time", time_of_day: "17:30", days: (0..6).to_a) }
      within(tenant) { Schedule.create!(site: site, name: "Desliga", point: lamp, command: "off", kind: "time", time_of_day: "17:30", days: (0..6).to_a) }
      within(tenant) { Schedule.create!(site: site, name: "Pôr do sol", point: lamp, command: "on", kind: "sunset", days: (0..6).to_a) }

      items = run.items
      expect(items.map(&:key)).to contain_exactly("automation:#{a.id}", "schedule:#{sc.id}")
      expect(items.map(&:status).uniq).to eq([ "warn" ])
      expect(items.find { |i| i.key.start_with?("automation") }.fix[:url]).to eq("/automacoes/#{a.id}/editar")
      expect(items.find { |i| i.key.start_with?("schedule") }.fix[:url]).to eq(Rails.application.routes.url_helpers.edit_schedule_path(sc, sol: 1))
      expect(items.first.detail).to include("ao pôr do sol")

      Health.ignore!(tenant, "sun_lights:automation:#{a.id}")
      expect(run.items.find { |i| i.key == "automation:#{a.id}" }.ignored).to be(true)
    end

    it "sem coordenadas pede a localização com o link para o local" do
      publish(definition([ at("17:00") ], [ on(lamp) ]))
      site.update!(latitude: nil, longitude: nil)
      item = run.items.sole
      expect(item.detail).to include("Cadastre a localização")
      expect(item.fix[:url]).to eq("/locais/#{site.id}/editar")
    end
  end
end
