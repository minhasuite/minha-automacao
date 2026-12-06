require "rails_helper"

# Avisos da central (issues#141): backup fora de casa conferido e versão atrás da liberada para a onda.
RSpec.describe Integrator::Watch do
  let(:tenant) { create(:user).tenant }
  let(:now) { Time.current } # sem congelar o relógio: a ordem dos avisos vem do created_at

  def install(name = "Casa do João", **attrs) = within(tenant) { Installation.create_with_token!(name: name, **attrs).first }

  def report(i, backup: {}, tag: "v0.9.3", at: now)
    within(tenant) do
      i.update!(last_report: { "version" => { "tag" => tag }, "server" => { "online" => true }, "backup" => backup, "health" => {} },
                last_seen_at: at, version_tag: tag)
      described_class.evaluate!(i, now: at)
    end
  end

  def titles = within(tenant) { Notification.where(kind: "sistema").order(:created_at).pluck(:title) }

  describe "backup fora de casa" do
    let(:ok) { { "offsite_configured" => true, "offsite_at" => 2.hours.ago.iso8601, "offsite_error" => false } }

    it "sem cópia configurada = erro, avisa uma vez e o 'voltou'" do
      i = install
      2.times { report(i, backup: { "offsite_configured" => false, "local_at" => 1.hour.ago.iso8601 }) }
      expect(titles).to eq([ "Casa do João: sem backup fora de casa configurado" ])
      expect(i.reload).to have_attributes(status: "error")
      expect(i.active_alerts.keys).to eq([ "offsite_missing" ]) # sem cópia não é também "atrasado"
      report(i, backup: ok)
      expect(titles.last).to eq("Casa do João: voltou ao normal (Sem backup fora de casa)")
      expect(i.reload.status).to eq("ok")
    end

    it "cópia falhando = erro, com o 'voltou'" do
      i = install
      report(i, backup: ok.merge("offsite_error" => true))
      expect(titles).to eq([ "Casa do João: a cópia do backup fora de casa está falhando" ])
      expect(i.reload.status).to eq("error")
      report(i, backup: ok)
      expect(titles.last).to eq("Casa do João: voltou ao normal (Backup fora de casa falhando)")
    end

    it "atrasada olha só a cópia fora de casa: dump local recente não esconde; configurada sem cópia = atrasada" do
      i = install
      report(i, backup: ok.merge("offsite_at" => 3.days.ago.iso8601, "local_at" => 1.hour.ago.iso8601))
      expect(titles.last).to start_with("Casa do João: último backup em")
      expect(i.reload.status).to eq("warn")
      report(i, backup: ok)
      expect(titles.last).to eq("Casa do João: voltou ao normal (Backup atrasado)")

      j = install("Loja")
      report(j, backup: { "offsite_configured" => true, "local_at" => 1.hour.ago.iso8601 })
      expect(titles.last).to eq("Loja: nenhuma cópia fora de casa até agora")
      expect(j.reload.status).to eq("warn")
    end

    it "resumo antigo sem offsite_configured vale como desconhecido: sem 'sem cópia' e atraso só pela offsite_at" do
      i = install
      report(i, backup: { "local_at" => 1.hour.ago.iso8601 })
      expect(titles).to be_empty
      expect(i.reload.status).to eq("ok")
      report(i, backup: { "offsite_at" => 3.days.ago.iso8601, "local_at" => 1.hour.ago.iso8601 })
      expect(i.reload.active_alerts.keys).to eq([ "backup_late" ])
    end

    it "offsite_at malformada vale como ausente, sem derrubar a avaliação" do
      i = install
      expect { report(i, backup: ok.merge("offsite_at" => "ontem")) }.not_to raise_error
      expect(i.reload.active_alerts.keys).to eq([ "backup_late" ]) # configurada e sem cópia legível = atrasada
      expect(described_class.parse_time("2026-13-45T99:00")).to be_nil
    end
  end

  describe "versão atrás da liberada" do
    it "sem freio, a régua é a maior da frota; só avisa depois de 7 dias e avisa o 'voltou'" do
      report(install("Loja"), tag: "v0.9.5")
      i = install
      report(i, tag: "v0.9.3")
      expect(titles).to be_empty
      since = i.reload.alerts["version_behind_since"]
      expect(since).to eq(now.iso8601)
      expect(i.status).to eq("ok")

      report(i, tag: "v0.9.3", at: now + 6.days)
      expect(titles).to be_empty
      expect(i.reload.alerts["version_behind_since"]).to eq(since) # o início não anda

      report(i, tag: "v0.9.3", at: now + 8.days)
      expect(titles).to eq([ "Casa do João: na versão v0.9.3 há mais de 7 dias; a liberada é v0.9.5" ])
      expect(i.reload.status).to eq("warn")

      report(i, tag: "v0.9.5", at: now + 9.days)
      expect(titles.last).to eq("Casa do João: voltou ao normal (Versão atrasada)")
      expect(i.reload.alerts).not_to have_key("version_behind_since")
    end

    it "a régua é a versão liberada para a instalação (onda e freio), não a maior da frota" do
      report(install("Loja"), tag: "v0.9.5")
      i = install(max_version: "v0.9.3")
      report(i, tag: "v0.9.3")
      expect(i.reload.alerts).not_to have_key("version_behind_since")

      within(tenant) { Integrator::Waves.set!(tenant, "all", "v0.9.4") }
      within(tenant) { i.update!(max_version: nil) }
      report(i, tag: "v0.9.3")
      expect(i.reload.alerts).to have_key("version_behind_since")
      expect(within(tenant) { described_class.ahead(i) }).to eq("v0.9.4")
    end

    it "sem versão ou com tag fora do padrão não compara; o início guardado não vira 'voltou' das outras" do
      report(install("Loja"), tag: "v0.9.5")
      i = install
      report(i, tag: nil)
      report(i, tag: "latest")
      expect(i.reload.alerts.keys).to eq([ "last_outage_to" ])
      report(i, tag: "v0.9.3")
      report(i, tag: "v0.9.5")
      expect(titles).to be_empty
    end
  end

  it "status_for: sem cópia e cópia falhando são erro; atraso é atenção" do
    expect(described_class.status_for("offsite_missing" => "x")).to eq("error")
    expect(described_class.status_for("offsite_error" => "x")).to eq("error")
    expect(described_class.status_for("backup_late" => "x", "version_behind" => "y")).to eq("warn")
  end
end
