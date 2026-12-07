require "rails_helper"

# Integrador (docs/PROPOSTA-integrador.md, 24/11/2026): a instalação manda o resumo (só contagens e situações) e a
# central mostra, avisa e segura versão. Nada sai para a rede (WebMock); o estado vai para arquivos temporários.
RSpec.describe "Integrador" do
  let(:owner) { create(:user) }
  let(:tenant) { owner.tenant }
  let(:tmp) { Pathname(Dir.mktmpdir) }

  around do |ex|
    old = ENV.to_h.slice("INTEGRATOR_HUB", "INTEGRATOR_URL", "INTEGRATOR_TOKEN")
    ex.run
  ensure
    %w[INTEGRATOR_HUB INTEGRATOR_URL INTEGRATOR_TOKEN].each { |k| ENV[k] = old[k] }
  end

  before do
    allow(Integrator).to receive(:state_path).and_return(tmp.join("integrator.json"))
    allow(ServerVitals).to receive(:path).and_return(tmp.join("vitals.json"))
    allow(ServerVitals).to receive(:temperature).and_return(62)
  end

  after { FileUtils.rm_rf(tmp) }

  def sign_in(u = owner) = post("/entrar", params: { email: u.email, password: "12345678" })
  def titles = within(tenant) { Notification.where(kind: "sistema").order(:created_at).pluck(:title) }

  describe "instalação: o resumo" do
    it "traz versão, servidor, backup, saúde e contagens da casa, sem nome de aparelho nem de pessoa" do
      within(tenant) do
        site = create(:site, name: "Casa da Eva")
        dev = create(:device, site: site, name: "Echo Suíte Eva")
        create(:point, device: dev, name: "Luz do quarto da Eva", quality: "unavailable")
      end
      r = Integrator::Report.build
      expect(r.keys).to include("version", "server", "backup", "health", "house")
      expect(r["server"]).to include("temp" => 62, "online" => true)
      expect(r["house"]).to include("devices" => 1, "points_unavailable" => 1)
      expect(r["health"]["server"]).to include("status" => "ok")
      expect(r["health"]).not_to have_key("services") # issues#154: só a tela e a API leem os stats
      expect(r.to_json).not_to include("Eva") # LGPD: só contagens e situações
    end

    it "manda com o token e guarda a versão liberada pela central; falha fica no estado" do
      ENV["INTEGRATOR_URL"] = "https://central.exemplo.com"
      ENV["INTEGRATOR_TOKEN"] = "ma_inst_abc"
      req = stub_request(:post, "https://central.exemplo.com/api/v1/integrador/resumo")
              .with(headers: { "Authorization" => "Bearer ma_inst_abc" }).to_return(status: 200, body: { max_version: "v0.9.3" }.to_json)
      IntegratorReportJob.perform_now
      expect(req).to have_been_requested
      expect(Integrator.max_version).to eq("v0.9.3")

      stub_request(:post, "https://central.exemplo.com/api/v1/integrador/resumo").to_raise(Errno::ECONNREFUSED)
      expect { IntegratorReportJob.perform_now }.not_to raise_error
      expect(Integrator.state["error"]).to be_present
      expect(Integrator.max_version).to eq("v0.9.3") # a última resposta continua valendo
    end

    it "o freio: a atualização sozinha não passa da versão liberada" do
      allow(Integrator).to receive(:max_version).and_return("v0.9.3")
      expect(Updates::Auto.held?({ "tag" => "v0.9.4" })).to be(true)
      expect(Updates::Auto.held?({ "tag" => "v0.9.3" })).to be(false)
      allow(Integrator).to receive(:max_version).and_return(nil)
      expect(Updates::Auto.held?({ "tag" => "v9.0.0" })).to be(false)
    end
  end

  describe "central" do
    let(:payload) do
      { "schema" => 1, "version" => { "tag" => "v0.9.3", "channel" => "stable" },
        "server" => { "temp" => 61, "cpu" => 12, "memory" => 40, "disk" => { "used" => 30, "free" => 70 }, "online" => true, "last_outage" => nil, "queue_late" => 0 },
        "backup" => { "offsite_at" => 1.hour.ago.iso8601, "restore_ok" => true }, "health" => { "server" => { "status" => "ok", "problems" => 0 } },
        "house" => { "devices" => 12, "points_unavailable" => 0 } }
    end

    def report(token, body = payload) = post("/api/v1/integrador/resumo", params: body, as: :json, headers: { "Authorization" => "Bearer #{token}" })

    it "só existe com INTEGRATOR_HUB=1; token errado = 404; o resumo grava, responde o freio e vira amostra" do
      inst, token = within(tenant) { Installation.create_with_token!(name: "Casa do João") }
      report(token)
      expect(response).to have_http_status(:not_found)

      ENV["INTEGRATOR_HUB"] = "1"
      report("errado")
      expect(response).to have_http_status(:not_found)
      within(tenant) { inst.update!(max_version: "v0.9.3") }
      report(token)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("max_version" => "v0.9.3", "status" => "ok")
      expect(inst.reload).to have_attributes(version_tag: "v0.9.3", status: "ok")
      expect(inst.samples.pluck(:temp)).to eq([ 61 ])
    end

    it "avisa o problema uma vez e o 'voltou'; sem sinal só pelo relógio; queda contada avisa uma vez" do
      ENV["INTEGRATOR_HUB"] = "1"
      inst, token = within(tenant) { Installation.create_with_token!(name: "Casa do João") }
      report(token, payload.deep_merge("server" => { "temp" => 93 }))
      report(token, payload.deep_merge("server" => { "temp" => 94 }))
      expect(titles).to eq([ "Casa do João: servidor a 93 °C" ])
      expect(inst.reload.status).to eq("error")
      report(token)
      expect(titles.last).to eq("Casa do João: voltou ao normal (Servidor quente)")

      outage = { "kind" => "network", "from" => 2.hours.ago.iso8601, "to" => 1.hour.ago.iso8601, "seconds" => 3600 }
      report(token, payload.deep_merge("server" => { "last_outage" => outage }))
      report(token, payload.deep_merge("server" => { "last_outage" => outage }))
      expect(titles.last).to eq("Casa do João: o servidor ficou sem internet por 1 h")
      expect(titles.count { |t| t.include?("sem internet por") }).to eq(1)

      travel(20.minutes) { Integrator::Watch.tick }
      expect(titles.last).to start_with("Casa do João: sem sinal desde")
      expect(inst.reload.status).to eq("offline")
    end

    it "a primeira queda que a instalação conta não vira aviso (é história de antes de ligar a central)" do
      ENV["INTEGRATOR_HUB"] = "1"
      _inst, token = within(tenant) { Installation.create_with_token!(name: "Loja") }
      report(token, payload.deep_merge("server" => { "last_outage" => { "kind" => "off", "from" => 3.days.ago.iso8601, "to" => 3.days.ago.iso8601, "seconds" => 600 } }))
      expect(titles).to be_empty
    end

    it "a tela: só o dono e só na central; cria com o token uma vez, mostra o resumo e salva o freio" do
      sign_in
      get "/integrador"
      expect(response).to have_http_status(:not_found)
      ENV["INTEGRATOR_HUB"] = "1"
      get "/integrador"
      expect(response.body).to include("Nenhuma instalação ainda")
      post "/integrador", params: { installation: { name: "Casa do João" } }
      expect(response.body).to include("INTEGRATOR_TOKEN=ma_inst_", "Instalação Casa do João criada")
      inst = within(tenant) { Installation.last }
      get "/integrador/#{inst.id}"
      expect(response.body).to include("Casa do João", "Ainda não chegou nenhum resumo")
      patch "/integrador/#{inst.id}", params: { installation: { name: "Casa do João", max_version: "v0.9.3" } }
      expect(inst.reload.max_version).to eq("v0.9.3")
      patch "/integrador/#{inst.id}", params: { installation: { name: "Casa do João", max_version: "qualquer" } }
      expect(inst.reload.max_version).to eq("v0.9.3")

      member = create(:user, tenant: tenant, role: "member", email: "membro.integ@ex.com")
      sign_in(member)
      get "/integrador"
      expect(response).to redirect_to("/")
    end
  end

  describe "painel de frota e ondas (issues#141)" do
    let(:payload) do
      { "schema" => 1, "version" => { "tag" => "v0.9.3", "channel" => "stable" }, "server" => { "temp" => 50, "online" => true, "queue_late" => 0 },
        "backup" => { "offsite_configured" => true, "offsite_at" => 1.hour.ago.iso8601 }, "health" => {}, "house" => {} }
    end

    before { ENV["INTEGRATOR_HUB"] = "1" }

    def report(token, body = payload) = post("/api/v1/integrador/resumo", params: body, as: :json, headers: { "Authorization" => "Bearer #{token}" })
    def install(name, **attrs) = within(tenant) { Installation.create_with_token!(name: name, **attrs) }

    it "responde a versão da onda, a mais restrita entre onda e instalação, e para quem vão os avisos técnicos" do
      inst, token = install("Casa do João")
      report(token)
      expect(response.parsed_body).to include("max_version" => nil, "technical_alerts" => "integrator")

      within(tenant) { Integrator::Waves.set!(tenant, "all", "v0.9.5") }
      report(token)
      expect(response.parsed_body["max_version"]).to eq("v0.9.5")

      within(tenant) { inst.update!(max_version: "v0.9.4") }
      report(token)
      expect(response.parsed_body["max_version"]).to eq("v0.9.4") # a instalação é mais restrita

      within(tenant) { inst.update!(max_version: "v0.9.9", wave: "pilot", technical_alerts_to_integrator: false) }
      report(token)
      expect(response.parsed_body).to include("max_version" => "v0.9.9", "technical_alerts" => "owner") # Piloto sem versão: só o freio

      within(tenant) { Integrator::Waves.set!(tenant, "pilot", "v0.9.6") }
      report(token)
      expect(response.parsed_body["max_version"]).to eq("v0.9.6") # a onda é mais restrita
    end

    it "o topo conta por situação e por versão, filtra por ?status= e mostra a coluna do backup fora de casa" do
      _a, ta = install("Casa A")
      _b, tb = install("Casa B")
      install("Casa C")
      report(ta)
      report(tb, payload.deep_merge("version" => { "tag" => "v0.9.4" }, "backup" => { "offsite_configured" => false }))
      sign_in
      get "/integrador"
      expect(response.body).to include("Todas (3)", "Com erro (1)", "Ok (1)", "Aguardando (1)", "v0.9.4 · 1", "v0.9.3 · 1", "— · 1",
                                       "Backup fora de casa", "não configurado")

      get "/integrador", params: { status: "error" }
      expect(response.body).to include("Casa B")
      expect(response.body).not_to include("Casa A", "Casa C")

      get "/integrador", params: { status: "offline" }
      expect(response.body).to include("Nenhuma instalação nessa situação", "Limpar filtro")

      get "/integrador", params: { status: "qualquer" }
      expect(response.body).to include("Casa A", "Casa B", "Casa C")
    end

    it "offsite_at malformada no resumo não derruba a listagem nem a página da instalação" do
      inst, token = install("Casa A")
      report(token, payload.deep_merge("backup" => { "offsite_at" => "ontem" }))
      expect(response).to have_http_status(:ok)
      sign_in
      get "/integrador"
      expect(response).to have_http_status(:ok)
      get "/integrador/#{inst.id}"
      expect(response).to have_http_status(:ok)
    end

    it "libera a versão por onda (com AuditEvent), recusa formato errado e pede confirmação no Todos fora do Piloto" do
      inst, token = install("Piloto", wave: "pilot")
      report(token)
      sign_in
      patch "/integrador/ondas/pilot", params: { wave_release: { version: "v0.9.3" } }
      expect(response).to redirect_to("/integrador")
      expect(Integrator::Waves.version(tenant.reload, "pilot")).to eq("v0.9.3")
      expect(AuditEvent.where(action: "integrador.onda_versao").last.details).to include("wave" => "pilot", "to" => "v0.9.3")

      patch "/integrador/ondas/all", params: { wave_release: { version: "qualquer" } }
      expect(flash[:alert]).to be_present
      expect(Integrator::Waves.version(tenant.reload, "all")).to be_nil

      get "/integrador"
      expect(response.body).to include('data-controller="wave-confirm ss-validate"', "[&quot;v0.9.3&quot;]", "1 de 1 instalações já estão na v0.9.3")

      patch "/integrador/#{inst.id}", params: { installation: { name: "Piloto", wave: "all", technical_alerts_to_integrator: "0" } }
      expect(inst.reload).to have_attributes(wave: "all", technical_alerts_to_integrator: false)
      expect(AuditEvent.where(action: "integrador.instalacao").last.details).to include("wave" => { "from" => "pilot", "to" => "all" })
      patch "/integrador/#{inst.id}", params: { installation: { name: "Piloto", wave: "beta" } }
      expect(inst.reload.wave).to eq("all")
      get "/integrador/#{inst.id}"
      expect(response.body).to include("Grupo", "Avisos técnicos só para o integrador", "Backup fora de casa")
    end

    it "quem não é dono da instalação recebe 404" do
      inst, = install("Casa do João")
      other = create(:user, email: "outro.integ@ex.com")
      sign_in(other)
      get "/integrador/#{inst.id}"
      expect(response).to have_http_status(:not_found)
      patch "/integrador/#{inst.id}", params: { installation: { wave: "pilot" } }
      expect(response).to have_http_status(:not_found)
      expect(inst.reload.wave).to eq("all")
    end
  end

  describe "cliente: avisos técnicos só para o integrador (issues#141)" do
    before do
      tenant # a empresa que recebe os avisos
      ENV["INTEGRATOR_URL"] = "https://central.exemplo.com"
      ENV["INTEGRATOR_TOKEN"] = "ma_inst_abc"
    end

    def central(alerts) = stub_request(:post, "https://central.exemplo.com/api/v1/integrador/resumo").to_return(status: 200, body: { technical_alerts: alerts }.to_json)

    def update_result!
      allow(Updates).to receive_messages(status: { "state" => "done", "at" => Time.current.iso8601, "to" => "ghcr.io/x:v0.9.4" }, settings: {})
      allow(Updates).to receive(:save_settings!)
      Updates::Auto.notify_result!
    end

    it "silenciado: Saúde (menos a custom), servidor e atualização não avisam o dono; bateria continua" do
      central("integrator")
      IntegratorReportJob.perform_now
      expect(Integrator.technical_to_integrator?).to be(true)
      allow(Health).to receive(:run).and_return([])
      Health.alert!(tenant)
      expect(Health).to have_received(:run).with(tenant, only: [ "custom" ])
      ServerVitals.notify(:hot, { "temp" => 95 })
      update_result!
      expect(titles).to be_empty
      expect(Diagnostics).to receive(:notify!).with(tenant)
      HealthCheckJob.perform_now
    end

    it "central sumida há mais de 1 hora: tudo volta ao dono" do
      central("integrator")
      IntegratorReportJob.perform_now
      travel(61.minutes) do
        expect(Integrator.technical_to_integrator?).to be(false)
        ServerVitals.notify(:hot, { "temp" => 95 })
        update_result!
        expect(titles.size).to eq(2)
      end
    end

    it "owner ou sem central: como sempre" do
      central("owner")
      IntegratorReportJob.perform_now
      expect(Integrator.technical_to_integrator?).to be(false)
      ServerVitals.notify(:hot, { "temp" => 95 })
      expect(titles.size).to eq(1)
      ENV.delete("INTEGRATOR_URL")
      Integrator.save_state!("technical_alerts" => "integrator", "sent_at" => Time.current.iso8601)
      expect(Integrator.technical_to_integrator?).to be(false)
    end
  end

  describe "segredos dos clientes (issues#161)" do
    let(:payload) do
      { "schema" => 1, "version" => { "tag" => "v0.9.3", "channel" => "stable" }, "server" => { "temp" => 50, "online" => true, "queue_late" => 0 },
        "backup" => { "offsite_configured" => true, "offsite_at" => 1.hour.ago.iso8601 }, "health" => {}, "house" => {} }
    end
    let(:pending) do
      { "total" => 9, "expired" => 2, "expiring" => 1, "oldest_days" => 420,
        "pending" => [ { "kind" => "ai:anthropic", "state" => "expired", "days" => 420 }, { "kind" => "cofre_novo", "state" => "expired", "days" => 380 },
                       { "kind" => "device:tuya_local", "state" => "expiring", "days" => 340 } ] }
    end
    let(:in_day) { { "total" => 4, "expired" => 0, "expiring" => 0, "oldest_days" => 120, "pending" => [] } }

    before { ENV["INTEGRATOR_HUB"] = "1" }

    def report(token, body) = post("/api/v1/integrador/resumo", params: body, as: :json, headers: { "Authorization" => "Bearer #{token}" })
    def install(name) = within(tenant) { Installation.create_with_token!(name: name) }

    it "o resumo aceita schema 1 (sem dado) e 2 (com os segredos); o vencido deixa em atenção e avisa uma vez" do
      a, ta = install("Casa A")
      report(ta, payload)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["status"]).to eq("ok")
      expect(a.reload.secrets).to be_nil

      report(ta, payload.merge("schema" => 2, "secrets" => pending))
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["status"]).to eq("warn")
      expect(a.reload.secrets).to include("expired" => 2)
      report(ta, payload.merge("schema" => 2, "secrets" => pending))
      expect(titles).to eq([ "Casa A: 2 segredos vencidos (IA · anthropic, cofre_novo)" ])
    end

    it "a lista mostra a coluna Segredos (vencidos e a vencer, Em dia, — sem dado) e põe o vencido em cima" do
      _a, ta = install("Casa A")
      _b, tb = install("Casa B")
      _c, tc = install("Casa C")
      report(ta, payload.merge("schema" => 2, "secrets" => in_day))
      report(tb, payload)
      report(tc, payload.merge("schema" => 2, "secrets" => pending))
      sign_in
      get "/integrador"
      body = response.body
      expect(body).to include("Segredos", "2 vencidos · 1 a vencer", "Em dia")
      expect(body.index("Casa C")).to be < body.index("Casa A") # atenção antes de ok
      doc = Nokogiri::HTML(body)
      row = doc.css("#instalacoes tr").find { |tr| tr.text.include?("Casa B") }
      expect(row.text).not_to include("Em dia")
    end

    it "a página do cliente: cada pendência com tipo, situação e dias; todos em dia; nota sem dado" do
      a, ta = install("Casa A")
      sign_in
      report(ta, payload)
      get "/integrador/#{a.id}"
      expect(response.body).to include("Segredos", "ainda não conta a situação dos segredos")

      report(ta, payload.merge("schema" => 2, "secrets" => in_day))
      get "/integrador/#{a.id}"
      expect(response.body).to include("Todos os segredos em dia", "4 segredos acompanhados")

      report(ta, payload.merge("schema" => 2, "secrets" => pending.merge("expired" => 60)))
      get "/integrador/#{a.id}"
      expect(response.body).to include("IA · anthropic", "cofre_novo", "Aparelho · tuya_local", "Vencido", "A vencer", "420 dias", "340 dias",
                                       "De 9 segredos acompanhados; o mais antigo tem 420 dias.", "E mais 58 na instalação")

      one_day = { "total" => 1, "expired" => 0, "expiring" => 1, "oldest_days" => 1,
                  "pending" => [ { "kind" => "ai:anthropic", "state" => "expiring", "days" => 1 } ] }
      report(ta, payload.merge("schema" => 2, "secrets" => one_day))
      get "/integrador/#{a.id}"
      expect(response.body).to include("De 1 segredo acompanhado; o mais antigo tem 1 dia.")
    end
  end
end
