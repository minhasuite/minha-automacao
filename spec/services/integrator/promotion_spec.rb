require "rails_helper"

# Canais beta e estável (issues#144): o grupo da instalação (a onda Piloto/Cliente), o canal imposto, o registro das
# betas nos pilotos com as falhas que contam e a regra de "apta à estável".
RSpec.describe Integrator::Promotion do
  let(:tenant) { create(:user).tenant }
  let(:t0) { Time.zone.parse("2026-12-01 10:00") }

  def install(name, wave: "pilot") = within(tenant) { Installation.create_with_token!(name: name, wave: wave).first }

  # Um resumo como o do controller: grava e avalia os avisos.
  def report(i, tag:, at:, update: nil, health: {}, queue: 0, channel: nil)
    payload = { "schema" => 2, "version" => { "tag" => tag, "channel" => channel }.compact, "server" => { "online" => true, "queue_late" => queue },
                "backup" => {}, "health" => health, "house" => {}, "update" => update }
    within(tenant) do
      i.receive!(payload, now: at)
      Integrator::Watch.evaluate!(i, now: at)
    end
    i.reload
  end

  def evaluate(now, days: 3) = described_class.evaluate(within(tenant) { Installation.all.to_a }, days: days, now: now)
  def failures(i) = i.beta_runs.values.flat_map { |r| Array(r["failures"]) }.map { |f| f["reason"] }

  describe "grupo e canal" do
    it "padrão Cliente (onda all) no estável; Piloto no beta; grupo inválido recusado" do
      i = install("Casa", wave: "all")
      expect(i).to have_attributes(wave: "all", pilot?: false, channel: "stable")
      within(tenant) { i.update(wave: "pilot") }
      expect(i.channel).to eq("beta")
      within(tenant) { expect(i.update(wave: "client")).to be(false) }
      expect(i.errors[:wave]).to be_present
    end
  end

  describe "registro da beta no piloto" do
    it "guarda o início de cada beta uma vez; cliente não registra" do
      p = install("Piloto")
      c = install("Cliente", wave: "all")
      report(p, tag: "v1.2.0", at: t0)
      expect(p.beta_runs).to eq({})
      report(p, tag: "v1.2.1-beta.3", at: t0 + 1.hour)
      report(p, tag: "v1.2.1-beta.3", at: t0 + 2.hours)
      expect(p.beta_runs["v1.2.1-beta.3"]["since"]).to eq((t0 + 1.hour).iso8601)
      report(c, tag: "v1.2.1-beta.3", at: t0)
      expect(c.beta_runs).to eq({})
    end

    it "conta a atualização para a beta que voltou ou falhou (uma vez), não a de outra versão nem a que deu certo" do
      p = install("Piloto")
      back = { "state" => "rolled_back", "tag" => "v1.2.1-beta.4", "at" => t0.iso8601 }
      2.times { report(p, tag: "v1.2.1-beta.3", at: t0 + 5.minutes, update: back) }
      expect(p.beta_runs["v1.2.1-beta.4"]["failures"]).to eq([ { "reason" => "rolled_back", "at" => t0.iso8601 } ])
      report(p, tag: "v1.2.1-beta.3", at: t0 + 10.minutes, update: { "state" => "failed", "tag" => "v1.2.0", "at" => t0.iso8601 })
      report(p, tag: "v1.2.1-beta.3", at: t0 + 15.minutes, update: { "state" => "done", "tag" => "v1.2.1-beta.3", "at" => t0.iso8601 })
      expect(failures(p)).to eq([ "rolled_back" ])
    end

    it "fila parada ou Saúde com erro depois do início contam; a Saúde aberta antes da beta não" do
      p = install("Piloto")
      bad = { "server" => { "status" => "error", "problems" => 1 } }
      report(p, tag: "v1.2.0", at: t0, health: bad) # health aberto antes da beta
      report(p, tag: "v1.2.1-beta.3", at: t0 + 1.hour, health: bad)
      expect(failures(p)).to be_empty
      report(p, tag: "v1.2.1-beta.3", at: t0 + 2.hours, queue: 9)
      expect(p.beta_runs["v1.2.1-beta.3"]["failures"].map { |f| f["reason"] }).to eq([ "queue" ])
      report(p, tag: "v1.2.1-beta.3", at: t0 + 3.hours, health: bad)
      expect(failures(p)).to eq(%w[queue health])
    end

    it "sem sinal, calor, disco, internet e backup não contam" do
      p = install("Piloto")
      report(p, tag: "v1.2.1-beta.3", at: t0)
      within(tenant) do
        p.update!(last_report: p.report.deep_merge("server" => { "temp" => 99, "online" => false, "disk" => { "used" => 99 } },
                                                   "backup" => { "offsite_configured" => false }))
        Integrator::Watch.evaluate!(p, now: t0 + 1.hour) # também sem sinal (último resumo há 1 h)
      end
      expect(p.reload.active_alerts.keys).to include("offline")
      expect(failures(p)).to be_empty
    end

    it "poda as betas com mais de 90 dias no tick" do
      ENV["INTEGRATOR_HUB"] = "1"
      p = install("Piloto")
      report(p, tag: "v1.0.0-beta.1", at: t0)
      report(p, tag: "v1.2.1-beta.3", at: t0 + 80.days)
      Integrator::Watch.tick((t0 + 91.days).change(min: 0))
      expect(p.reload.beta_runs.keys).to eq([ "v1.2.1-beta.3" ])
    ensure
      ENV.delete("INTEGRATOR_HUB")
    end
  end

  describe "apta à estável" do
    it "sem piloto e sem beta" do
      install("Cliente", wave: "all")
      expect(evaluate(t0).reason).to eq("sem_piloto")
      p = install("Piloto")
      report(p, tag: "v1.2.0", at: t0)
      expect(evaluate(t0)).to have_attributes(reason: "sem_beta", beta: nil)
    end

    it "curta antes de N dias (com a data em que fica apta), apta depois; N vem da empresa" do
      p = install("Piloto")
      report(p, tag: "v1.2.1-beta.3", at: t0)
      report(p, tag: "v1.2.1-beta.3", at: t0 + 2.days)
      r = evaluate(t0 + 2.days)
      expect(r).to have_attributes(reason: "curta", beta: nil, testing: "v1.2.1-beta.3", apt_at: t0 + 3.days)
      expect(r.runs.first).to include(days: 2.0, online: true)

      report(p, tag: "v1.2.1-beta.3", at: t0 + 3.days)
      expect(evaluate(t0 + 3.days)).to have_attributes(reason: "apta", beta: "v1.2.1-beta.3", testing_apt?: true)

      within(tenant) { described_class.set_days!(tenant, 5) }
      expect(described_class.days(tenant.reload)).to eq(5)
      expect(evaluate(t0 + 3.days, days: 5).reason).to eq("curta")
      expect(within(tenant) { described_class.set_days!(tenant, 31) }).to be(false)
      expect(described_class.days(tenant.reload)).to eq(5)
    end

    it "piloto sem sinal não fecha a contagem" do
      p = install("Piloto")
      report(p, tag: "v1.2.1-beta.3", at: t0)
      expect(evaluate(t0 + 4.days)).to have_attributes(reason: "curta", apt_at: nil)
    end

    it "uma falha em qualquer piloto barra a beta; a apta mais nova vale mesmo com outra mais nova em teste" do
      a = install("Piloto A")
      b = install("Piloto B")
      report(a, tag: "v1.2.1-beta.3", at: t0)
      report(b, tag: "v1.2.1-beta.3", at: t0)
      report(b, tag: "v1.2.1-beta.3", at: t0 + 1.hour, queue: 9)
      report(a, tag: "v1.2.1-beta.3", at: t0 + 4.days)
      r = evaluate(t0 + 4.days)
      expect(r).to have_attributes(reason: "falhou", beta: nil, apt_at: nil)
      expect(r.failures.map { |f| [ f[:installation].name, f[:reason] ] }).to eq([ [ "Piloto B", "queue" ] ])

      report(b, tag: "v1.2.1-beta.5", at: t0 + 4.days)
      report(a, tag: "v1.2.1-beta.4", at: t0 + 4.days)
      report(a, tag: "v1.2.1-beta.4", at: t0 + 8.days)
      report(b, tag: "v1.2.1-beta.5", at: t0 + 8.days)
      report(b, tag: "v1.2.1-beta.6", at: t0 + 8.days)
      r = evaluate(t0 + 8.days)
      expect(r).to have_attributes(reason: "apta", beta: "v1.2.1-beta.4", testing: "v1.2.1-beta.6", testing_apt?: false)
    end
  end
end
