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
end
