require "rails_helper"

# O resumo da instalação (issues#141): diz se a cópia fora de casa está configurada, só o sim/não (LGPD).
RSpec.describe Integrator::Report do
  let(:tmp) { Pathname(Dir.mktmpdir) }

  around do |ex|
    old = ENV.to_h.slice("BACKUP_OFFSITE_URL", "BACKUP_PASSPHRASE")
    ex.run
  ensure
    %w[BACKUP_OFFSITE_URL BACKUP_PASSPHRASE].each { |k| ENV[k] = old[k] }
  end

  before do
    create(:user)
    allow(ServerVitals).to receive_messages(path: tmp.join("vitals.json"), temperature: 55)
    allow(Backups).to receive(:status).and_return({ "uploaded_at" => 2.hours.ago.iso8601, "file" => "ma-2026-12-06.sql.gz.enc" })
  end

  after { FileUtils.rm_rf(tmp) }

  it "cópia configurada: offsite_configured = true, sem destino, URL nem nome de arquivo; schema 2" do
    ENV["BACKUP_OFFSITE_URL"] = "ssh://backup@vps.exemplo.com/clientes/casa-segredo"
    ENV["BACKUP_PASSPHRASE"] = "senha-secreta"
    r = described_class.build
    expect(r["schema"]).to eq(2)
    expect(r["backup"]).to include("offsite_configured" => true, "offsite_error" => false)
    json = r.to_json
    expect(json).not_to include("casa-segredo", "vps.exemplo.com", "senha-secreta", "ma-2026-12-06")
  end

  it "sem cópia configurada: offsite_configured = false" do
    ENV.delete("BACKUP_OFFSITE_URL")
    ENV.delete("BACKUP_PASSPHRASE")
    allow(Backups).to receive(:url).and_return(nil)
    expect(described_class.build["backup"]["offsite_configured"]).to be(false)
  end

  describe "resultado da última atualização (issues#144)" do
    it "leva situação, versão e hora do fim, sem passo nem mensagem" do
      allow(Updates).to receive(:status).and_return({ "state" => "rolled_back", "step" => "up", "from" => "x:v1.0.0", "to" => "ghcr.io/minhasuite/minha-automacao:v1.1.0-beta.3",
                                                      "at" => "2026-12-05T03:10:00Z", "message" => "O /up não respondeu" })
      expect(described_class.build["update"]).to eq("state" => "rolled_back", "tag" => "v1.1.0-beta.3", "at" => "2026-12-05T03:10:00Z")
    end

    it "nenhuma atualização ou uma rodando = nil" do
      allow(Updates).to receive(:status).and_return({})
      expect(described_class.build["update"]).to be_nil
      allow(Updates).to receive(:status).and_return({ "state" => "running", "to" => "x:v1.1.0", "at" => "2026-12-05T03:10:00Z" })
      expect(described_class.build["update"]).to be_nil
    end
  end

  describe "segredos (issues#161)" do
    let(:tenant) { Tenant.first }
    let(:site) { within(tenant) { create(:site, name: "Casa da Eva") } }

    before { allow(Secrets::Sources::ServerEnv).to receive(:entries).and_return([]) }

    it "contagens, idade e o tipo fixo de cada pendência; nunca valor, final, digest, nome nem dono" do
      within(tenant) do
        create(:device, site: site, name: "Tomada do quarto da Eva", driver: "tuya_local", external_id: "bf01", address: { "host" => "127.0.0.1" },
                        credential: "chave-local-conhecida-9876", created_at: 400.days.ago)
        AiAccount.create!(provider: "anthropic", api_key: "sk-ant-valor-conhecido-abcd", created_at: 340.days.ago)
        AiAccount.create!(provider: "openai", api_key: "sk-openai-valor-novo-wxyz")
        create(:device, site: site, name: "Desligada", driver: "shelly", credential: "senha-do-shelly-123", disabled: true, created_at: 900.days.ago)
      end
      s = described_class.build["secrets"]
      expect(s).to include("total" => 3, "expired" => 1, "expiring" => 1, "oldest_days" => 400) # o desligado (não usado) fica fora
      expect(s["pending"]).to eq([ { "kind" => "device:tuya_local", "state" => "expired", "days" => 400 },
                                   { "kind" => "ai:anthropic", "state" => "expiring", "days" => 340 } ])
      json = described_class.build.to_json
      expect(json).not_to include("chave-local-conhecida", "9876", "valor-conhecido", "abcd", "wxyz", "Eva", "Tomada", "Anthropic")
      ciphers = ActiveRecord::Base.connection.select_values("SELECT credential FROM devices UNION ALL SELECT api_key FROM ai_accounts").compact
      expect(ciphers).not_to be_empty
      ciphers.each { |c| expect(json).not_to include(c) } # a cifra também não vai
    end

    it "lista até 50 pendências, vencidas primeiro e as mais velhas antes; a contagem leva todas" do
      within(tenant) do
        55.times { |n| create(:device, site: site, driver: "shelly", credential: "senha-#{n}-123456", created_at: (400 + n).days.ago) }
        create(:device, site: site, driver: "shelly", credential: "senha-a-vencer-1", created_at: 350.days.ago)
      end
      s = described_class.build["secrets"]
      expect(s).to include("expired" => 55, "expiring" => 1)
      expect(s["pending"].size).to eq(50)
      expect(s["pending"].first).to eq("kind" => "device:shelly", "state" => "expired", "days" => 454)
      expect(s["pending"].map { _1["state"] }.uniq).to eq([ "expired" ])
    end

    it "sem segredo nenhum: zeros e lista vazia" do
      expect(described_class.build["secrets"]).to eq("total" => 0, "expired" => 0, "expiring" => 0, "oldest_days" => 0, "pending" => [])
    end
  end
end
