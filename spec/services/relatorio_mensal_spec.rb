require "rails_helper"

# Relatório mensal (issues#132, docs/push.md "Relatório mensal"): cada parte do mês (Notifications::Monthly::SECTIONS)
# com mês cheio e vazio, simulação e sombra fora da conta, energia de um mês passado, locais por papel, o mês pedido e o
# push do dia 1 (uma vez por mês, só ligado, até o dia 3). Nada sai para fora: transporte de push falso.
RSpec.describe Notifications::Monthly do
  let(:tenant) { create(:tenant) }
  let(:zone) { ActiveSupport::TimeZone["America/Sao_Paulo"] }
  let(:owner) { create(:user, tenant: tenant, role: "owner", name: "Dona") }
  let(:site) { within(tenant) { create(:site, name: "Casa", timezone: "America/Sao_Paulo") } }
  let(:device) { within(tenant) { create(:device, site: site, name: "Virtual", driver: "virtual") } }
  let(:gate) { within(tenant) { create(:point, device: device, site: site, name: "Portão", capability: "gate") } }
  let(:light) { within(tenant) { create(:point, device: device, site: site, name: "Luz da sala") } }
  let(:november) { Date.new(2026, 11, 1) }
  let(:now) { zone.parse("2026-12-06 10:00") }
  let(:mid) { zone.parse("2026-11-15 12:00") }
  let(:pushed) { [] }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  before do
    got = pushed
    fake = Module.new do
      define_singleton_method(:configured?) { true }
      define_singleton_method(:capabilities) { Notifier::FEATURES }
      define_singleton_method(:deliver) { |user, message| got << [ user.id, message.to_h ] }
      define_singleton_method(:clear) { |_user, _tag| nil }
    end
    stub_const("Push::Pombo", fake)
    stub_const("Push::TRANSPORTS", %w[Pombo])
    allow(FeatureFlag).to receive(:on?).and_call_original
    allow(FeatureFlag).to receive(:on?).with("push").and_return(true)
    owner
  end

  def parts(user = owner, month = november) = travel_to(now) { described_class.build(user, month) }.to_h { |p| [ p["key"], p["lines"] ] }

  def rule(name, point = gate) = AlertRule.create!(site: point.site, point: point, name: name, operator: "eq", value: true, severity: "warning", escalation: [])
  def alert(rule, opened, resolved = nil) = Alert.create!(site: rule.site, alert_rule: rule, point: rule.point, opened_at: opened, resolved_at: resolved)
  def automation(name, s = site) = Automation.create!(site: s, name: name)

  def auto_run(auto, status, at = mid, **opts) = AutomationRun.create!(automation: auto, site: auto.site, status: status, started_at: at, **opts)

  def command(point, status, at = mid, source: "automation")
    travel_to(at) { Command.create!(site: point.site, point: point, command: "on", status: status, source: source) }
  end

  describe "mês e intervalo" do
    it "sem mês, inválido ou no futuro abre o mês anterior fechado; o corrente vale e vai até agora" do
      travel_to(now) do
        expect(described_class.month_for(tenant, nil)).to eq(november)
        expect(described_class.month_for(tenant, "2026-13")).to eq(november)
        expect(described_class.month_for(tenant, "lixo")).to eq(november)
        expect(described_class.month_for(tenant, "2027-01")).to eq(november)
        expect(described_class.month_for(tenant, "2026-12")).to eq(Date.new(2026, 12, 1))
        expect(described_class.month_for(tenant, "2026-03")).to eq(Date.new(2026, 3, 1))
        r = described_class.range(tenant, november)
        expect([ r.begin, r.end, r.exclude_end? ]).to eq([ zone.parse("2026-11-01 00:00"), zone.parse("2026-12-01 00:00"), true ])
        expect(described_class.range(tenant, Date.new(2026, 12, 1)).end).to eq(Time.current)
      end
    end
  end

  describe "mês vazio" do
    it "nenhuma parte aparece" do
      gate
      alert(rule("Vazamento"), zone.parse("2026-10-20 10:00")) # outubro
      auto_run(automation("Boa noite"), "done", zone.parse("2026-12-02 10:00")) # dezembro
      command(light, "failed", zone.parse("2026-10-31 23:00"))
      expect(parts).to eq({})
    end
  end

  describe "alertas" do
    it "abertos e fechados no mês e as regras mais frequentes" do
      leak = rule("Vazamento")
      open = rule("Portão aberto")
      3.times { |i| alert(leak, mid + i.hours, mid + i.hours + 5.minutes) }
      alert(open, mid)
      alert(open, zone.parse("2026-10-30 10:00"), zone.parse("2026-11-02 10:00")) # aberto em outubro, fechado em novembro
      expect(parts["alerts"]).to eq([ "Abertos: 4 · fechados: 4", "Mais frequentes: Vazamento (3), Portão aberto" ])
      expect(parts(owner, Date.new(2026, 10, 1))["alerts"]).to eq([ "Abertos: 1 · fechados: 0", "Mais frequentes: Portão aberto" ])
    end
  end

  describe "a casa fez sozinha" do
    it "conta execuções concluídas e comandos confirmados das automações, fora simulação e sombra" do
      night = automation("Boa noite")
      garden = automation("Jardim")
      2.times { auto_run(night, "done") }
      auto_run(garden, "done")
      auto_run(garden, "done", dry_run: true)
      auto_run(garden, "done", shadow: true)
      auto_run(garden, "failed")
      command(light, "confirmed")
      command(light, "confirmed", source: "web") # pessoa, não a casa
      expect(parts["done"]).to eq([ "Automações concluídas: 3 · comandos confirmados: 1", "Mais rodaram: Boa noite (2), Jardim" ])
    end

    it "só simulação e sombra: a parte some" do
      auto_run(automation("Jardim"), "done", dry_run: true)
      auto_run(automation("Boa noite"), "done", shadow: true)
      expect(parts).not_to have_key("done")
    end
  end

  describe "falhas" do
    it "comandos por ponto e execuções por automação, até 4 nomes" do
      2.times { command(light, "failed") }
      command(gate, "failed")
      auto_run(automation("Bomba"), "failed")
      auto_run(automation("Bomba"), "failed", dry_run: true)
      expect(parts["failures"]).to eq([ "3 comandos com falha: Luz da sala (2), Portão", "1 automação com falha: Bomba" ])
    end
  end

  describe "resolvido" do
    it "alertas fechados e pontos cujo último comando do mês foi confirmado" do
      alert(rule("Vazamento"), mid, mid + 1.hour)
      command(light, "failed", mid)
      command(light, "confirmed", mid + 1.hour) # voltou
      command(gate, "confirmed", mid)
      command(gate, "failed", mid + 1.hour) # continua com falha
      expect(parts["resolved"]).to eq([ "1 alerta fechado", "Voltou a funcionar: Luz da sala" ])
    end

    it "comando confirmado sem falha no mês não conta" do
      command(light, "confirmed")
      expect(parts).not_to have_key("resolved")
    end
  end

  describe "energia" do
    def rollup!(point, at, watts)
      ReadingRollup.insert_all!([ { point_id: point.id, bucket: "1h", starts_at: at.utc, min: watts, max: watts, avg: watts, last: watts, count: 1 } ])
    end

    let(:power) do
      within(tenant) do
        create(:point, device: create(:device, site: site, name: "Bomba"), name: "Potência", key: "bomba.potencia",
                       capability: "measure", data_type: "decimal", unit: "W", value: 5000, quality: "good")
      end
    end

    it "um mês passado mede aquele mês (com a última hora) e compara com o mês anterior inteiro" do
      rollup!(power, zone.parse("2026-11-10 01:00"), 2000)   # 2 kWh
      rollup!(power, zone.parse("2026-11-30 23:00"), 1000)   # 1 kWh, última hora do mês
      rollup!(power, zone.parse("2026-10-31 20:00"), 1500)   # outubro: 1,5 kWh
      rollup!(power, zone.parse("2026-12-02 10:00"), 9000)   # dezembro: fora
      within(tenant) { site.update!(settings: { "energy" => { "tariff" => 0.5 } }) }
      expect(parts["energy"]).to eq([ "3 kWh · R$ 1,50 (+100% sobre o mês anterior)" ])
      r = travel_to(now) { EnergyUse.report(site, period: "month", now: zone.parse("2026-11-30 23:59:59")) }
      expect(r["rows"].first).to include("from" => zone.parse("2026-11-01").iso8601, "kwh" => 3.0, "prev_kwh" => 1.5)
    end

    it "sem tarifa mostra só kWh; sem medidor a parte some" do
      expect(parts).not_to have_key("energy")
      rollup!(power, zone.parse("2026-11-10 01:00"), 2000)
      expect(parts["energy"]).to eq([ "2 kWh" ])
    end
  end

  describe "locais" do
    let(:shop) { within(tenant) { create(:site, name: "Loja", timezone: "America/Sao_Paulo") } }
    let(:shop_light) { within(tenant) { create(:point, device: create(:device, site: shop, name: "Loja"), site: shop, name: "Vitrine") } }
    let(:member) { create(:user, tenant: tenant, role: "member", name: "Morador") }

    it "só os locais da pessoa; com mais de um, cada linha leva o nome do local" do
      command(light, "failed")
      command(shop_light, "failed")
      within(tenant) { SiteMembership.create!(site: site, user: member, role: "resident") }
      expect(parts["failures"]).to eq([ "Casa: 1 comando com falha: Luz da sala", "Loja: 1 comando com falha: Vitrine" ])
      expect(parts(member)["failures"]).to eq([ "1 comando com falha: Luz da sala" ])
    end
  end

  describe "push do dia 1" do
    def at(text) = zone.parse(text)
    def turn_on(user = owner, enabled: true) = Notifications.save_user!(user, Notifications.user_prefs(user).merge("monthly" => { "enabled" => enabled, "at" => "09:00" }))
    def tick(time) = travel_to(time) { perform_enqueued_jobs(only: SendPushJob) { RunSchedulesJob.perform_now } }
    def sent = Notification.where(kind: "resumo_mensal")

    before do
      alert(rule("Vazamento"), mid)
      command(light, "failed")
      allow(Schedule).to receive(:run_due)
      allow(Integrations).to receive(:tick)
      allow(HelperTypes).to receive(:tick)
      allow(Points::Stale).to receive(:tick)
      allow(Automations::Triggers).to receive(:tick)
      allow(Notifications::Digest).to receive(:tick)
    end

    it "desligado por padrão: não envia" do
      expect(Notifications.user_prefs(owner).dig("monthly", "enabled")).to be(false)
      tick(at("2026-12-01 10:00"))
      expect(sent).to be_empty
    end

    it "envia uma vez por mês, depois da hora, com a tela do mês e até 3 números" do
      turn_on
      tick(at("2026-12-01 08:59"))
      expect(sent).to be_empty
      tick(at("2026-12-01 09:00"))
      tick(at("2026-12-01 15:00"))
      tick(at("2026-12-02 09:30"))
      n = sent.sole
      expect(n).to have_attributes(user_id: owner.id, title: "Relatório de novembro de 2026", body: "1 alerta · 1 falha",
                                   dedup_key: "monthly:#{owner.id}:2026-11")
      expect(n.data).to include("url" => "/notificacoes/resumo-mensal?mes=2026-11", "tag" => "resumo-mensal")
      expect(pushed.map { |_, m| m["title"] }).to eq([ "Relatório de novembro de 2026" ])
    end

    it "servidor desligado no dia 1: sai no dia 3; depois do dia 3 aquele mês não vai" do
      turn_on
      tick(at("2026-12-03 23:00"))
      expect(sent.sole.dedup_key).to eq("monthly:#{owner.id}:2026-11")
      tick(at("2027-01-04 09:30"))
      expect(sent.count).to eq(1)
    end

    it "preferência desligada não envia; no idioma da pessoa" do
      turn_on(enabled: false)
      tick(at("2026-12-01 10:00"))
      expect(sent).to be_empty
      turn_on
      owner.update!(dashboard_prefs: owner.dashboard_prefs.merge("locale" => "en"))
      tick(at("2026-12-01 10:00"))
      expect(sent.sole).to have_attributes(title: "November 2026 report", body: "1 alert · 1 failure")
    end

    it "com medidor o corpo leva a energia" do
      p = within(tenant) { create(:point, device: create(:device, site: site, name: "Bomba"), name: "Potência", key: "bomba.potencia", capability: "measure", data_type: "decimal", unit: "W", value: 0) }
      ReadingRollup.insert_all!([ { point_id: p.id, bucket: "1h", starts_at: at("2026-11-10 01:00").utc, min: 2000, max: 2000, avg: 2000, last: 2000, count: 1 } ])
      turn_on
      tick(at("2026-12-01 10:00"))
      expect(sent.sole.body).to eq("Energia 2 kWh · 1 alerta · 1 falha")
    end

    it "em sombra não sai" do
      turn_on
      allow(Notifier).to receive(:notify!).and_raise(Shadow::Blocked.new("x"))
      expect { tick(at("2026-12-01 10:00")) }.not_to raise_error
      expect(sent).to be_empty
    end

    it "preferências: grava ligado e hora; sem o campo não mexe" do
      Notifications::Settings.update(owner, { "monthly_enabled" => "1", "monthly_at" => "07:30" })
      expect(Notifications.user_prefs(owner.reload)["monthly"]).to eq("enabled" => true, "at" => "07:30")
      Notifications::Settings.update(owner, { "digest_enabled" => "1", "monthly_enabled" => "1", "monthly_at" => "25:00" })
      expect(Notifications.user_prefs(owner.reload)["monthly"]).to eq("enabled" => true, "at" => "07:30")
      Notifications::Settings.update(owner, { "digest_enabled" => "0" })
      expect(Notifications.user_prefs(owner.reload)["monthly"]["enabled"]).to be(true)
      expect(Notifications::Settings.show(owner)["monthly"]).to eq("enabled" => true, "at" => "07:30")
    end
  end
end
