require "rails_helper"

# issues#147: os ganchos do vigia de acesso incomum na web, na API, na chave de integração e no comando, o Diário
# (fonte "Segurança") e a central do integrador. Nada muda na resposta: o vigia só avisa.
RSpec.describe "Avisos de acesso incomum" do
  let(:memory) { ActiveSupport::Cache::MemoryStore.new }
  let(:owner) { create(:user, name: "Teste Dono") }
  let(:tenant) { owner.tenant }
  let(:member) { create(:user, tenant: tenant, role: "member", name: "Teste Membro") }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let(:chrome) { { "User-Agent" => "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36" } }
  let(:firefox) { { "User-Agent" => "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:133.0) Gecko/20100101 Firefox/133.0" } }

  before { allow(Rails).to receive(:cache).and_return(memory) }

  def notes = ActsAsTenant.without_tenant { Notification.where(kind: "sistema").where("data->>'tag' LIKE 'seguranca:%'").to_a }
  def web_login(user, headers: chrome, ip: "192.168.0.10", password: "12345678")
    post "/entrar", params: { email: user.email, password: password }, headers: headers, env: { "REMOTE_ADDR" => ip }
  end

  describe "login na web" do
    it "primeiro login aprende, o mesmo aparelho não avisa e o novo avisa uma vez (pessoa + administradores)" do
      web_login(member)
      expect(response).to redirect_to(root_path)
      delete "/sair"
      web_login(member)
      expect(notes).to be_empty

      delete "/sair"
      web_login(member, headers: firefox)
      expect(response).to redirect_to(root_path)
      expect(notes.map(&:user_id)).to contain_exactly(nil, member.id)
      expect(AuditEvent.where(action: "security.new_login").sole.details).to include("via" => "web", "method" => "password", "ip" => "192.168.0.10")
    end

    it "o IP vem do X-Forwarded-For só pelo proxy confiável (rede do Docker), nunca pela LAN" do
      web_login(owner)
      delete "/sair"
      web_login(owner, headers: chrome.merge("X-Forwarded-For" => "203.0.113.9")) # LAN: cabeçalho ignorado
      expect(notes).to be_empty

      delete "/sair"
      web_login(owner, headers: chrome.merge("X-Forwarded-For" => "203.0.113.9"), ip: "172.18.0.5") # cloudflared
      expect(notes.sole.user_id).to be_nil
      expect(AuditEvent.where(action: "security.new_login").sole.details["ip"]).to eq("203.0.113.9")
    end

    it "trocar a própria senha refaz a sessão sem aviso" do
      web_login(owner)
      patch "/configuracoes/conta", params: { account: { name: owner.name, current_password: "12345678", password: "outra-senha-1" } },
                                    headers: firefox, env: { "REMOTE_ADDR" => "198.51.100.3" }
      expect(notes).to be_empty
    end

    it "senha errada 5 vezes = um aviso; e-mail inexistente responde igual ao existente" do
      5.times { web_login(member, password: "errada") }
      expect(response).to have_http_status(:unprocessable_content)
      expect(notes.map(&:user_id)).to contain_exactly(nil, member.id)
      body_existing = response.body.gsub(/value="[^"]*"/, "")

      post "/entrar", params: { email: "ninguem@exemplo.com", password: "errada" }, headers: chrome, env: { "REMOTE_ADDR" => "192.168.0.99" }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body.gsub(/value="[^"]*"/, "")).to eq(body_existing)
    end

    it "erro no vigia não derruba o login" do
      allow(SecurityWatch).to receive(:mark).and_raise(RuntimeError, "falhou")
      web_login(owner)
      expect(response).to redirect_to(root_path)
    end
  end

  describe "login pela API" do
    def api_login(user, device:, ip: "198.51.100.20", password: "12345678")
      post "/api/v1/auth/login", params: { email: user.email, password: password, device_name: device }, env: { "REMOTE_ADDR" => ip }, as: :json
    end

    it "aparelho novo pelo device_name avisa; o refresh não conta; o contrato não muda" do
      api_login(member, device: "Pixel 8")
      refresh = data["refresh_token"]
      expect(data.keys).to match_array(%w[access_token refresh_token token_type access_expires_at refresh_expires_at user])
      post "/api/v1/auth/refresh", params: { refresh_token: refresh }, env: { "REMOTE_ADDR" => "203.0.113.80" }, as: :json
      expect(response).to have_http_status(:ok)
      expect(notes).to be_empty

      api_login(member, device: "Galaxy S24")
      expect(response).to have_http_status(:created)
      expect(notes.map(&:user_id)).to contain_exactly(nil, member.id)
      expect(AuditEvent.where(action: "security.new_login").sole.details).to include("via" => "app", "device" => "Galaxy S24")
    end

    it "senha errada 5 vezes avisa uma vez, com a mesma resposta 401" do
      6.times { api_login(owner, device: "Pixel 8", password: "errada") }
      expect(response).to have_http_status(:unauthorized)
      expect(json.dig("error", "code")).to eq("invalid_credentials")
      expect(notes.sole.user_id).to be_nil
    end
  end

  describe "chave de integração" do
    let(:key_pair) { within(tenant) { ServiceApiKey.issue(owner, name: "Teste Painel", scopes: %w[read command], site_ids: [ site.id ]) } }
    let(:key) { key_pair.first }
    let(:headers) { { "X-Api-Key" => key_pair.last } }

    def call_api(ip) = get("/api/v1/sites", headers: headers, env: { "REMOTE_ADDR" => ip })

    it "primeiro uso aprende a rede, rede conhecida não avisa e rede nova avisa uma vez (sem o token)" do
      call_api("198.51.100.4")
      call_api("198.51.100.200")
      expect(notes).to be_empty
      2.times { call_api("203.0.113.4") }
      expect(response).to have_http_status(:ok)
      expect(notes.sole).to have_attributes(user_id: nil)
      expect(notes.sole.body).to include("Teste Painel", "203.0.113.4")
      expect(notes.sole.body).not_to include(key_pair.last)
      expect(AuditEvent.where(action: "security.api_key").sole.details).to include("key" => "Teste Painel", "reason" => "network")
    end

    it "parada há mais de 30 dias avisa (uma vez no dia) e o uso é registrado" do
      call_api("198.51.100.4")
      key.update_column(:last_used_at, 31.days.ago) # rubocop:disable Rails/SkipsModelValidations
      2.times { call_api("198.51.100.4") }
      expect(response).to have_http_status(:ok)
      expect(notes.sole.body).to include("31 dias")
      expect(key.reload.last_used_at).to be > 1.minute.ago
    end

    it "erro no vigia não derruba a requisição" do
      allow(SecurityWatch).to receive(:mark).and_raise(RuntimeError, "falhou")
      call_api("198.51.100.4")
      expect(response).to have_http_status(:ok)
    end

    it "chave de pessoa desativada responde 401 sem aprender rede nem avisar" do
      call_api("198.51.100.4")
      owner.update_column(:disabled_at, Time.current) # rubocop:disable Rails/SkipsModelValidations
      call_api("203.0.113.4")
      expect(response).to have_http_status(:unauthorized)
      expect(notes).to be_empty
      expect(key.reload.security_networks.size).to eq(1)
    end
  end

  describe "rajada de comandos críticos" do
    let(:gate) { within(tenant) { create(:point, site: site, device: create(:device, site: site), name: "Portão", risk: "critical", writable: true) } }

    it "pela chave conta pela chave e o comando segue (202)" do
      _, plain = within(tenant) { ServiceApiKey.issue(owner, name: "Teste Painel", scopes: %w[command], site_ids: [ site.id ]) }
      6.times { post "/api/v1/points/#{gate.id}/commands", params: { command: "toggle" }, headers: { "X-Api-Key" => plain }, as: :json }
      expect(response).to have_http_status(:accepted)
      within(tenant) { expect(Command.where(point: gate).count).to eq(6) }
      expect(notes.sole.body).to include("Teste Painel")
      expect(AuditEvent.where(action: "security.command_burst").sole.details).to include("author" => "key", "key" => "Teste Painel")
    end

    it "pelo app conta pela pessoa" do
      h = auth_headers(owner)
      5.times { post "/api/v1/points/#{gate.id}/commands", params: { command: "toggle" }, headers: h, as: :json }
      expect(response).to have_http_status(:accepted)
      expect(notes.sole.body).to include("Teste Dono")
    end
  end

  describe "Diário, fonte Segurança" do
    before do
      within(tenant) { SiteMembership.create!(site: site, user: member, role: "technician") } # técnico: vê o Diário, não a fonte
      AuditEvent.create!(tenant_id: tenant.id, user_id: member.id, action: "security.new_login", auditable_type: "User", auditable_id: member.id,
                         details: { "via" => "web", "method" => "password", "ip" => "203.0.113.9", "device" => "Firefox · Windows" })
      AuditEvent.create!(tenant_id: tenant.id, action: "security.api_key", auditable_type: "Tenant", auditable_id: tenant.id,
                         details: { "key" => "Teste Painel", "ip" => "203.0.113.4", "reason" => "idle", "days" => 40 })
      AuditEvent.create!(tenant_id: create(:user).tenant_id, action: "security.new_login", auditable_type: "Tenant", details: {}) # outra instalação
    end

    def logbook(user)
      get "/api/v1/sites/#{site.id}/logbook", headers: auth_headers(user), params: { period: "7d" }
      expect(response).to have_http_status(:ok), response.body.first(500)
      data.select { |i| i["source"] == "security" }
    end

    it "dono e administradores veem os alertas da instalação; membro comum não" do
      items = logbook(owner)
      expect(items.map { |i| i["title"] }).to contain_exactly("Entrada de aparelho novo", "Chave fora do padrão")
      expect(items.find { |i| i["title"] == "Entrada de aparelho novo" }).to include("user" => "Teste Membro", "tone" => "warn",
                                                                                     "detail" => "Firefox · Windows · na web · IP 203.0.113.9")
      expect(items.find { |i| i["title"] == "Chave fora do padrão" }["detail"]).to eq("chave Teste Painel · parada há 40 dias · IP 203.0.113.4")
      expect(logbook(member)).to eq([])
    end

    it "a IA da instalação não lê a fonte (IP é dado pessoal)" do
      expect(Ai::Ask::Tools::HIDDEN).to include("security")
    end
  end

  describe "central do integrador" do
    it "o resumo leva só a contagem das últimas 24 h" do
      AuditEvent.create!(tenant_id: tenant.id, action: "security.api_key", auditable_type: "Tenant", details: { "ip" => "203.0.113.4", "key" => "Teste Painel" })
      AuditEvent.create!(tenant_id: tenant.id, action: "security.new_login", auditable_type: "Tenant", details: {}, created_at: 2.days.ago)
      AuditEvent.create!(tenant_id: tenant.id, action: "login", auditable_type: "User", details: {})
      house = Integrator::Report.house([ tenant ], Time.current)
      expect(house["security_24h"]).to eq(1)
      expect(house.to_json).not_to include("203.0.113.4", "Teste Painel")
    end

    it "contagem > 0 vira atenção com aviso, zero (ou resumo antigo sem o campo) volta ao normal" do
      i = within(tenant) { Installation.create_with_token!(name: "Casa do João").first }
      send_report = lambda do |house|
        within(tenant) do
          i.update!(last_report: { "version" => { "tag" => "v0.9.3" }, "server" => { "online" => true }, "health" => {}, "house" => house,
                                   "backup" => { "offsite_configured" => true, "offsite_at" => 1.hour.ago.iso8601 } },
                    last_seen_at: Time.current, version_tag: "v0.9.3")
          Integrator::Watch.evaluate!(i, now: Time.current)
        end
      end
      send_report.call({ "security_24h" => 3 })
      titles = within(tenant) { Notification.where(kind: "sistema").order(:created_at).pluck(:title) }
      expect(titles).to include("Casa do João: 3 alertas de segurança nas últimas 24 h")
      expect(i.reload.status).to eq("warn")
      send_report.call({})
      titles = within(tenant) { Notification.where(kind: "sistema").order(:created_at).pluck(:title) }
      expect(titles.last).to eq("Casa do João: voltou ao normal (Alertas de segurança)")
      expect(i.reload.status).to eq("ok")
    end
  end
end
