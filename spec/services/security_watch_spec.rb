require "rails_helper"

# issues#147: o vigia de acesso incomum (SecurityWatch). Só avisa; nunca barra nem quebra quem chamou.
RSpec.describe SecurityWatch do
  let(:memory) { ActiveSupport::Cache::MemoryStore.new }
  let!(:owner) { create(:user, name: "Teste Dono") }
  let(:tenant) { owner.tenant }
  let(:member) { create(:user, tenant: tenant, role: "member", name: "Teste Membro") }
  let(:chrome) { "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Mobile Safari/537.36" }
  let(:firefox) { "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:133.0) Gecko/20100101 Firefox/133.0" }

  before { allow(Rails).to receive(:cache).and_return(memory) }

  def notes = ActsAsTenant.without_tenant { Notification.where(kind: "sistema").order(:created_at).to_a }
  def events(rule = nil) = AuditEvent.where(rule ? { action: "security.#{rule}" } : nil).where("action LIKE 'security.%'").order(:created_at).to_a

  def login(user, ip: "203.0.113.7", ua: chrome, via: "web", method: "password", device: nil)
    described_class.login!(user.reload, ip: ip, user_agent: ua, via: via, method: method, device: device)
  end

  describe ".network e .family" do
    it "prefixo /24 no IPv4, /64 no IPv6 e IPv4 dentro do IPv6 vira IPv4" do
      expect(described_class.network("203.0.113.77")).to eq("203.0.113.0/24")
      expect(described_class.network("2001:db8:1:2:3:4:5:6")).to eq("2001:db8:1:2::/64")
      expect(described_class.network("::ffff:198.51.100.9")).to eq("198.51.100.0/24")
      expect(described_class.network("lixo")).to be_nil
    end

    it "família = navegador + sistema, sem versão" do
      expect(described_class.family(chrome)).to eq("Chrome · Android")
      expect(described_class.family(firefox)).to eq("Firefox · Windows")
      expect(described_class.family("Mozilla/5.0 (iPhone; CPU iPhone OS 17_1 like Mac OS X) AppleWebKit/605.1.15 Version/17.1 Mobile/15E148 Safari/604.1")).to eq("Safari · iOS")
      expect(described_class.family(nil)).to eq("?")
    end
  end

  describe ".limits" do
    it "padrão, com o que tenants.settings[\"security\"] ajustar (inteiro positivo)" do
      expect(described_class.limits(tenant)).to eq(described_class::DEFAULTS)
      tenant.update!(settings: tenant.settings.merge("security" => { "failed_logins_limit" => "3", "command_burst_limit" => -1, "outra" => 9 }))
      expect(described_class.limits(tenant)).to include("failed_logins_limit" => 3, "command_burst_limit" => 5)
      expect(described_class.limits(tenant).keys).to match_array(described_class::DEFAULTS.keys)
    end
  end

  describe ".login!" do
    it "primeira entrada só aprende; mesmo aparelho e rede não avisa; aparelho novo avisa uma vez" do
      login(member)
      expect(notes).to be_empty
      expect(member.reload.security_marks.size).to eq(1)
      login(member, ip: "203.0.113.200") # mesma /24
      expect(notes).to be_empty

      2.times { login(member, ua: firefox) }
      expect(notes.size).to eq(2) # dono/administradores + a pessoa
      expect(notes.map(&:user_id)).to contain_exactly(nil, member.id)
      expect(notes.first.data).to include("tag" => "seguranca:new_login")
      expect(notes.first.data["priority"]).to be_nil
      expect(notes.find { |n| n.user_id.nil? }.body).to include("Teste Membro", "203.0.113.7", "Firefox · Windows", "na web", "com senha")
      expect(events("new_login").sole).to have_attributes(tenant_id: tenant.id, user_id: member.id)
      expect(events.sole.details).to include("via" => "web", "method" => "password", "ip" => "203.0.113.7", "device" => "Firefox · Windows")
    end

    it "rede nova com o mesmo aparelho também avisa; dono recebe só o aviso sem pessoa" do
      login(owner)
      login(owner, ip: "198.51.100.4", via: "app", method: "google", device: "Pixel 8")
      expect(notes.size).to eq(1)
      expect(notes.sole.user_id).to be_nil
      expect(notes.sole.body).to include("no app", "com o Google", "Pixel 8")
    end

    it "guarda só digests, no máximo MAX_MARKS" do
      25.times { |i| login(owner, ip: "10.#{i}.0.1") }
      marks = owner.reload.security_marks
      expect(marks.size).to eq(described_class::MAX_MARKS)
      expect(marks.join).not_to include("10.", "Chrome")
    end

    it "erro no vigia é engolido" do
      allow(Notifier).to receive(:notify!).and_raise(RuntimeError, "falhou")
      login(owner)
      expect { login(owner, ua: firefox) }.not_to raise_error
    end
  end

  describe ".failed_login!" do
    it "5 falhas do mesmo e-mail em 15 min = um aviso só na janela, para a pessoa e os administradores" do
      7.times { described_class.failed_login!(email: member.email, ip: "203.0.113.9", via: "web") }
      expect(notes.map(&:user_id)).to contain_exactly(nil, member.id)
      expect(events("failed_logins").sole).to have_attributes(user_id: member.id)
      travel 16.minutes do
        5.times { described_class.failed_login!(email: member.email, ip: "203.0.113.9", via: "app") }
      end
      expect(events("failed_logins").size).to eq(2)
    end

    it "4 falhas não avisam; o limite ajustável vale" do
      4.times { described_class.failed_login!(email: owner.email, ip: "203.0.113.9", via: "web") }
      expect(notes).to be_empty
      tenant.update!(settings: { "security" => { "failed_logins_limit" => 2 } })
      described_class.failed_login!(email: owner.email, ip: "198.51.100.1", via: "web")
      expect(notes).to be_empty # o contador continua no mesmo balde (já passou do 2)
    end

    it "e-mail inexistente conta pelo IP e avisa os administradores com uma instalação só" do
      5.times { |i| described_class.failed_login!(email: "ninguem#{i}@exemplo.com", ip: "203.0.113.50", via: "web") }
      expect(notes.sole).to have_attributes(user_id: nil)
      expect(notes.sole.body).to include("203.0.113.50")
      expect(events("failed_logins").sole).to have_attributes(tenant_id: tenant.id, user_id: nil)
    end

    it "com várias instalações (demonstração), o aviso pelo IP fica só no log" do
      create(:user) # outra instalação
      5.times { |i| described_class.failed_login!(email: "ninguem#{i}@exemplo.com", ip: "203.0.113.50", via: "web") }
      expect(notes).to be_empty
      expect(events).to be_empty
    end
  end

  describe ".command!" do
    let(:site) { within(tenant) { create(:site) } }
    let(:gate) { within(tenant) { create(:point, site: site, device: create(:device, site: site), risk: "critical", writable: true) } }
    let(:lamp) { within(tenant) { create(:point, site: site, device: create(:device, site: site), risk: "sensitive", writable: true) } }

    it "5 comandos críticos do mesmo autor em 2 min = um aviso sem pessoa; automação e ponto não crítico não contam" do
      within(tenant) do
        4.times { described_class.command!(gate, source: "web", user: owner, key: nil) }
        5.times { described_class.command!(gate, source: "automation", user: nil, key: nil) }
        5.times { described_class.command!(lamp, source: "web", user: owner, key: nil) }
      end
      expect(notes).to be_empty
      within(tenant) { 3.times { described_class.command!(gate, source: "web", user: owner, key: nil) } }
      expect(notes.sole).to have_attributes(user_id: nil)
      expect(notes.sole.data).to include("tag" => "seguranca:command_burst")
      expect(events("command_burst").sole.details).to include("author" => "user", "count" => 5)
    end

    it "chave e pessoa contam separados" do
      key, = within(tenant) { ServiceApiKey.issue(owner, name: "Teste Painel", scopes: %w[command], site_ids: [ site.id ]) }
      within(tenant) do
        4.times { described_class.command!(gate, source: "api", user: owner, key: key) }
        4.times { described_class.command!(gate, source: "api", user: owner, key: nil) }
      end
      expect(notes).to be_empty
      within(tenant) { described_class.command!(gate, source: "api", user: owner, key: key) }
      expect(notes.sole.body).to include("Teste Painel")
      expect(events("command_burst").sole).to have_attributes(auditable_type: "ServiceApiKey", auditable_id: key.id)
    end
  end
end
