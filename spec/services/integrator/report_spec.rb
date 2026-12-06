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

  it "cópia configurada: offsite_configured = true, sem destino, URL nem nome de arquivo; schema continua 1" do
    ENV["BACKUP_OFFSITE_URL"] = "ssh://backup@vps.exemplo.com/clientes/casa-segredo"
    ENV["BACKUP_PASSPHRASE"] = "senha-secreta"
    r = described_class.build
    expect(r["schema"]).to eq(1)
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
end
