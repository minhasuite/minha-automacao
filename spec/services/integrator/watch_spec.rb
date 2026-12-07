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

  describe "canal fora do grupo (issues#144)" do
    def report_channel(i, channel, at)
      within(tenant) do
        i.update!(last_report: { "version" => { "tag" => "v0.9.3", "channel" => channel }.compact, "server" => { "online" => true }, "backup" => {}, "health" => {} },
                  last_seen_at: at, version_tag: "v0.9.3")
        described_class.evaluate!(i, now: at)
      end
    end

    it "cliente no beta avisa (depois da troca de grupo assentar) e avisa o 'voltou'; é atenção, não erro" do
      i = install
      report_channel(i, "beta", now)
      expect(i.reload.alerts).to have_key("channel_off_since")
      expect(i.active_alerts).not_to have_key("channel") # a troca de grupo leva um resumo para valer
      report_channel(i, "beta", now + 20.minutes)
      expect(titles).to eq([ "Casa do João: Cliente no canal Beta; o do grupo é Estável" ])
      expect(i.reload.status).to eq("warn")
      report_channel(i, "stable", now + 25.minutes)
      expect(titles.last).to eq("Casa do João: voltou ao normal (Canal fora do grupo)")
      expect(i.reload.alerts).not_to have_key("channel_off_since")
    end

    it "piloto no beta não avisa; piloto no estável avisa; sem canal no resumo não avisa" do
      p = install("Piloto", wave: "pilot")
      report_channel(p, "beta", now)
      report_channel(p, "beta", now + 20.minutes)
      expect(titles).to be_empty
      report_channel(p, "stable", now + 25.minutes)
      report_channel(p, "stable", now + 45.minutes)
      expect(titles).to eq([ "Piloto: Piloto no canal Estável; o do grupo é Beta" ])

      c = install("Loja")
      report_channel(c, nil, now)
      report_channel(c, nil, now + 20.minutes)
      expect(c.reload.alerts).not_to have_key("channel_off_since")
      expect(titles.size).to eq(1)
    end
  end

  it "status_for: sem cópia e cópia falhando são erro; atraso é atenção" do
    expect(described_class.status_for("offsite_missing" => "x")).to eq("error")
    expect(described_class.status_for("offsite_error" => "x")).to eq("error")
    expect(described_class.status_for("backup_late" => "x", "version_behind" => "y")).to eq("warn")
  end

  describe "segredos vencidos (issues#161)" do
    def secrets_report(i, secrets, health: {})
      within(tenant) do
        body = { "version" => { "tag" => "v0.9.3" }, "server" => { "online" => true }, "backup" => {}, "health" => health }
        body["secrets"] = secrets unless secrets.nil?
        i.update!(last_report: body, last_seen_at: now, version_tag: "v0.9.3")
        described_class.evaluate!(i, now: now)
      end
    end

    let(:expired) do
      { "total" => 6, "expired" => 2, "expiring" => 1, "oldest_days" => 420,
        "pending" => [ { "kind" => "ai:anthropic", "state" => "expired", "days" => 420 }, { "kind" => "server:DB_PASSWORD", "state" => "expired", "days" => 380 },
                       { "kind" => "device:tuya_local", "state" => "expiring", "days" => 340 } ] }
    end
    let(:ok) { { "total" => 6, "expired" => 0, "expiring" => 0, "oldest_days" => 100, "pending" => [] } }

    it "começou: um aviso com a quantidade e os tipos; continua sem repetir; zerou: o 'voltou'; status atenção" do
      i = install
      secrets_report(i, expired)
      expect(titles).to eq([ "Casa do João: 2 segredos vencidos (IA · anthropic, Servidor · DB_PASSWORD)" ])
      expect(i.reload.status).to eq("warn")
      expect(i.active_alerts.keys).to eq([ "secrets_expired" ])
      secrets_report(i, expired.merge("expired" => 3))
      expect(titles.size).to eq(1)
      secrets_report(i, ok)
      expect(titles.last).to eq("Casa do João: voltou ao normal (Segredo vencido)")
      expect(i.reload.status).to eq("ok")
      expect(within(tenant) { Notification.where(kind: "sistema").pluck(:data).map { _1["tag"] }.uniq }).to eq([ "integrador:#{i.id}:secrets_expired" ])
    end

    it "só a vencer não avisa (só na tela); resumo antigo sem o bloco ou malformado não avisa" do
      i = install
      secrets_report(i, ok.merge("expiring" => 2, "pending" => [ { "kind" => "http", "state" => "expiring", "days" => 350 } ]))
      secrets_report(i, nil)
      secrets_report(i, "quebrado")
      expect(titles).to be_empty
      expect(i.reload.status).to eq("ok")
      expect(i.secrets).to be_nil
    end

    it "a verificação Segredos da Saúde com erro não vira um segundo aviso pela regra health" do
      i = install
      secrets_report(i, expired, health: { "secrets" => { "status" => "error", "problems" => 2 } })
      expect(titles).to eq([ "Casa do João: 2 segredos vencidos (IA · anthropic, Servidor · DB_PASSWORD)" ])
      expect(i.reload.status).to eq("warn")
      secrets_report(i, ok, health: { "secrets" => { "status" => "error", "problems" => 1 }, "backup" => { "status" => "error", "problems" => 1 } })
      expect(titles).to include("Casa do João: Saúde com erro em Backup") # só o Backup: a Segredos não entra
    end

    it "tipo que a central não conhece aparece pela própria chave" do
      expect(Installation.secret_kind_label("cofre_novo:x")).to eq("cofre_novo · x")
      expect(Installation.secret_kind_label("webhook")).to eq("Webhook")
    end
  end
end
