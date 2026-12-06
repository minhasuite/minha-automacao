require "rails_helper"

# "Por que isso aconteceu?" (issues#125): Points::Why liga cada mudança de valor
# ao comando que a causou (janela WINDOW pelo sent_at/created_at, status sent ou
# confirmed, valor pedido igual ao que ficou) e diz quem foi.
RSpec.describe Points::Why do
  let(:tenant) { create(:tenant) }
  let(:site) { within(tenant) { create(:site, name: "Casa Why") } }
  let(:ana) { create(:user, tenant: tenant, name: "Ana") }
  let(:device) { within(tenant) { create(:device, site: site, name: "Interruptor") } }
  let(:luz) { within(tenant) { create(:point, device: device, site: site, name: "Luz da sala", writable: true, data_type: "bool") } }
  let(:t0) { 2.hours.ago.change(usec: 0) }

  around { |ex| within(tenant) { ex.run } }

  def change!(point, value, at) = travel_to(at) { point.report!(value) }

  def cmd!(point = luz, at: t0 - 3.seconds, sent_at: at, **attrs)
    Command.create!({ site: site, point: point, command: "on", source: "automation", status: "sent", created_at: at, sent_at: sent_at }.merge(attrs))
  end

  def why(point = luz) = described_class.call(point.reload)
  def first(point = luz) = why(point).first

  describe "mudanças" do
    it "até 5, a mais recente em cima, com o valor de antes e o de agora pelo texto da tela" do
      7.times { |i| change!(luz, i.even?, t0 + i.minutes) }
      items = why
      expect(items.size).to eq(5)
      expect(items.map(&:at)).to eq(items.map(&:at).sort.reverse)
      expect(items.first).to have_attributes(to: "Ligado", from: "Desligado", cause: "device")
      expect(items.last.from).to be_present
    end

    it "sem mudança registrada = lista vazia" do
      expect(why).to eq([])
    end

    it "ponto com history none: só a última mudança, sem o de" do
      luz.update!(history: "none")
      change!(luz, true, t0)
      change!(luz, false, t0 + 1.minute)
      items = why
      expect(items.size).to eq(1)
      expect(items.first).to have_attributes(from: nil, to: "Desligado")
      expect(items.first.at).to be_within(1.second).of(t0 + 1.minute)
    end

    it "última leitura cortada pela banda morta: só a última (changed_at), sem o de" do
      temp = create(:point, device: device, site: site, name: "Temperatura", capability: "measure", data_type: "decimal", unit: "°C", deadband: 1)
      change!(temp, 20.0, t0)
      change!(temp, 20.4, t0 + 1.minute) # dentro da banda: não grava leitura
      items = why(temp)
      expect(items.size).to eq(1)
      expect(items.first.from).to be_nil
      expect(items.first.to).to include("20,4").or include("20.4")
    end
  end

  describe "causas" do
    it "pessoa pela web" do
      cmd!(source: "web", user: ana)
      change!(luz, true, t0)
      expect(first).to have_attributes(cause: "person_web", label: "Ana, pela web", user: { id: ana.id, name: "Ana" })
    end

    it "pessoa pelo app (api com pessoa) e chave de integração (api sem pessoa)" do
      cmd!(source: "api", user: ana)
      change!(luz, true, t0)
      cmd!(source: "api", command: "off", at: t0 + 57.seconds)
      change!(luz, false, t0 + 1.minute)
      expect(why.map(&:cause)).to eq(%w[api_key person_app])
      expect(why.first.label).to eq("Chave de integração")
      expect(why.last.label).to eq("Ana, pelo app")
    end

    it "automação com execução: nome, quando rodou e status; execução em sombra e automação apagada" do
      auto = Automation.create!(site: site, name: "Boa noite")
      run = AutomationRun.create!(automation: auto, site: site, status: "done", started_at: t0 - 5.seconds)
      cmd!(automation_run_id: run.id, origin_kind: "automation", origin_id: auto.id)
      change!(luz, true, t0)
      item = first
      expect(item).to have_attributes(cause: "automation", label: "Automação Boa noite")
      expect(item.automation).to include(id: auto.id, name: "Boa noite", run_id: run.id, status: "done", status_label: "Concluída")

      shadow = AutomationRun.create!(automation: auto, site: site, status: "done", started_at: t0, shadow: true)
      cmd!(command: "off", automation_run_id: shadow.id, at: t0 + 58.seconds)
      change!(luz, false, t0 + 1.minute)
      expect(first).to have_attributes(cause: "device", automation: nil)

      # Execução apagada (retenção ou automação removida): a FK zera o automation_run_id, a origem fica.
      gone = AutomationRun.create!(automation: auto, site: site, status: "done", started_at: t0 + 2.minutes)
      cmd!(command: "on", automation_run_id: gone.id, origin_kind: "automation", origin_id: auto.id, at: t0 + 118.seconds)
      change!(luz, true, t0 + 2.minutes)
      auto.destroy!
      expect(first).to have_attributes(cause: "automation_removed", label: "Automação removida", automation: nil)
    end

    it "comando de automação grava a automação como origem (Points::Command com run:)" do
      auto = Automation.create!(site: site, name: "Boa noite")
      run = AutomationRun.create!(automation: auto, site: site, status: "running", started_at: t0)
      c = travel_to(t0) { Points::Command.call(luz, "on", source: "automation", user: nil, run: run) }
      expect(c).to have_attributes(automation_run_id: run.id, origin_kind: "automation", origin_id: auto.id)
      expect(first).to have_attributes(cause: "automation", label: "Automação Boa noite")
    end

    it "comando de automação antigo, sem origem nem execução: Automação genérica" do
      cmd!
      change!(luz, true, t0)
      expect(first).to have_attributes(cause: "automation_generic", label: "Automação")
    end

    it "cena por pessoa grava a origem e explica" do
      scene = Scene.create!(site: site, name: "Cinema", items: [ { point_id: luz.id, command: "on" } ])
      travel_to(t0) { scene.activate!(source: "web", user: ana) }
      expect(Command.order(:created_at).last).to have_attributes(origin_kind: "scene", origin_id: scene.id)
      expect(first).to have_attributes(cause: "scene_by", label: "Cena Cinema, por Ana", scene: { id: scene.id, name: "Cinema" })
    end

    it "cena acionada por automação mantém a execução (ação de cena e snapshot)" do
      scene = Scene.create!(site: site, name: "Cinema", items: [ { point_id: luz.id, command: "on" } ])
      auto = Automation.create!(site: site, name: "Chegada")
      run = AutomationRun.create!(automation: auto, site: site, status: "running", started_at: t0)
      engine = Struct.new(:ctx, :run) { def dry_run? = false }.new(Struct.new(:site).new(site), run)
      travel_to(t0) { Automations::ActionTypes::SceneAction.call(engine, [], { "scene" => scene.id }) }
      expect(Command.order(:created_at).last).to have_attributes(automation_run_id: run.id, origin_kind: "scene", origin_id: scene.id)
      expect(first).to have_attributes(cause: "scene_automation", label: "Cena Cinema, pela automação Chegada")
      expect(first.automation).to include(run_id: run.id)
    end

    it "agenda com ponto e agenda que aciona cena (pela agenda X)" do
      sch = Schedule.create!(name: "Ligar 17h", point: luz, command: "on", time_of_day: "17:00", days: (0..6).to_a)
      travel_to(t0) { sch.run_now! }
      expect(Command.order(:created_at).last).to have_attributes(origin_kind: "schedule", origin_id: sch.id)
      expect(first).to have_attributes(cause: "schedule", label: "Agenda Ligar 17h", schedule: { id: sch.id, name: "Ligar 17h" })

      scene = Scene.create!(site: site, name: "Noite", items: [ { point_id: luz.id, command: "off" } ])
      sch2 = Schedule.create!(name: "Noite 23h", scene: scene, time_of_day: "23:00", days: (0..6).to_a)
      travel_to(t0 + 1.minute) { sch2.run_now! }
      expect(Command.order(:created_at).last).to have_attributes(origin_kind: "scene", origin_id: scene.id)
      expect(first).to have_attributes(cause: "scene_schedule", label: "Cena Noite, pela agenda Noite 23h")
    end

    it "desligar automático" do
      luz.update!(max_on_s: 60)
      change!(luz, true, t0)
      travel_to(t0 + 1.minute) { AutoOffJob.perform_now(luz.id, luz.reload.changed_at.iso8601(6)) }
      expect(Command.order(:created_at).last).to have_attributes(origin_kind: "auto_off", origin_id: luz.id)
      expect(first).to have_attributes(cause: "auto_off", label: "Desligar automático", to: "Desligado")
    end

    it "grupo (helper) repassa a pessoa e grava a origem do helper" do
      outra = create(:point, device: device, site: site, name: "Luz da cozinha", writable: true, data_type: "bool")
      group = HelperTypes.build(site, HelperTypes::Group)
      group.name = "Térreo"
      HelperTypes::Group.assign(group, { "members" => [ luz.id, outra.id ] })
      group.save!
      travel_to(t0) { Points::Command.call(group, "on", source: "web", user: ana) }
      expect(luz.commands.last).to have_attributes(origin_kind: "helper", origin_id: group.id, source: "web", user_id: ana.id)
      expect(first).to have_attributes(cause: "helper", label: "Grupo ou helper Térreo", helper: { id: group.id, name: "Térreo" })
    end

    it "espelhamento" do
      origem = create(:point, device: device, site: site, name: "Interruptor da escada")
      cmd!(origin_point_id: origem.id)
      change!(luz, true, t0)
      expect(first).to have_attributes(cause: "mirror", label: "Espelhando Interruptor da escada", origin_point: { id: origem.id, name: "Interruptor da escada" })
    end

    it "Alexa com a pessoa, Google, voz, aviso, ponte e convidado" do
      { "alexa" => "Pela Alexa, por Ana", "google" => "Pelo Google, por Ana", "voice" => "Por voz, por Ana", "push" => "Pelo botão do aviso, por Ana",
        "bridge" => "Pela ponte, por Ana", "guest" => "Por convidado, por Ana" }.each_with_index do |(source, label), i|
        at = t0 + i.minutes
        cmd!(source: source, user: ana, command: i.even? ? "on" : "off", at: at - 2.seconds)
        change!(luz, i.even?, at)
        expect(first).to have_attributes(cause: source, label: label)
      end
      cmd!(source: "alexa", command: "on", at: t0 + 10.minutes)
      change!(luz, true, t0 + 10.minutes + 1.second)
      expect(first.label).to eq("Pela Alexa")
    end

    it "mudança sem comando = no próprio aparelho" do
      change!(luz, true, t0)
      expect(first).to have_attributes(cause: "device", label: "No próprio aparelho (botão físico, app do fabricante ou outro sistema)", user: nil)
    end
  end

  describe "janela e candidatos" do
    it "comando fora da janela de 30 s = aparelho; nova tentativa conta pelo sent_at" do
      cmd!(source: "web", user: ana, at: t0 - 31.seconds)
      change!(luz, true, t0)
      expect(first.cause).to eq("device")

      cmd!(source: "web", user: ana, command: "off", at: t0 + 1.minute - 5.minutes, sent_at: t0 + 1.minute - 10.seconds)
      change!(luz, false, t0 + 1.minute)
      expect(first.cause).to eq("person_web")
      expect(Points::Why::WINDOW).to eq(30.seconds)
    end

    it "até 2 s depois da mudança ainda conta; mais que isso não" do
      cmd!(source: "web", user: ana, at: t0 + 2.seconds)
      change!(luz, true, t0)
      expect(first.cause).to eq("person_web")
      cmd!(source: "web", user: ana, command: "off", at: t0 + 1.minute + 3.seconds)
      change!(luz, false, t0 + 1.minute)
      expect(first.cause).to eq("device")
    end

    it "failed, skipped, expired e pending não contam" do
      %w[failed skipped expired pending].each { |st| cmd!(source: "web", user: ana, status: st) }
      change!(luz, true, t0)
      expect(first.cause).to eq("device")
    end

    it "comando que pedia outro valor não é causa; vence o mais recente" do
      cmd!(source: "web", user: ana, command: "off", at: t0 - 1.second)
      change!(luz, true, t0)
      expect(first.cause).to eq("device")

      cmd!(source: "alexa", command: "off", at: t0 + 1.minute - 20.seconds)
      cmd!(source: "web", user: ana, command: "off", at: t0 + 1.minute - 2.seconds)
      change!(luz, false, t0 + 1.minute)
      expect(first.cause).to eq("person_web")
    end

    it "um comando explica uma mudança só (o botão físico logo depois fica com o aparelho)" do
      cmd!(source: "web", user: ana, command: "toggle", at: t0 - 1.second)
      change!(luz, true, t0)
      change!(luz, false, t0 + 5.seconds)
      expect(why.map(&:cause)).to eq(%w[device person_web])
    end

    it "set/select casam pelo valor pedido" do
      dim = create(:point, device: device, site: site, name: "Dimmer", capability: "dimmer", data_type: "integer", writable: true, min: 0, max: 100)
      cmd!(dim, command: "set", value: 40, source: "web", user: ana)
      change!(dim, 40, t0)
      expect(first(dim).cause).to eq("person_web")
      cmd!(dim, command: "set", value: 70, source: "web", user: ana, at: t0 + 1.minute - 1.second)
      change!(dim, 55, t0 + 1.minute)
      expect(first(dim).cause).to eq("device")
    end

    it "serializa para a API sem consulta por item" do
      cmd!(source: "web", user: ana)
      change!(luz, true, t0)
      json = first.as_json
      expect(json.keys).to eq(%i[at from to cause label user automation scene schedule helper origin_point])
      queries = 0
      counter = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
      5.times { |i| cmd!(source: "web", user: ana, command: i.even? ? "off" : "on", at: t0 + (i + 1).minutes - 1.second) }
      5.times { |i| change!(luz, i.odd?, t0 + (i + 1).minutes) }
      point = luz.reload
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { described_class.call(point) }
      expect(queries).to be <= 8
    end
  end
end
