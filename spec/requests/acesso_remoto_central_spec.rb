require "rails_helper"
require "open3"
require "tmpdir"

# issues#143, lado da instalação: o provedor "central" (RemoteAccess::IntegratorTunnel) liga o túnel que a central
# entrega no resumo pelo supervisor (falso, WebMock), respeita o túnel manual e o token colado, e a tela mostra o
# cartão só leitura. O install.sh grava INTEGRATOR_URL/INTEGRATOR_TOKEN.
RSpec.describe "Acesso remoto pela central do integrador (instalação)" do
  let(:owner) { create(:user, email: "dono.central@ex.com") }
  let(:tenant) { owner.tenant }
  let(:base) { "http://supervisor:8099" }
  let(:token) { "tok-central-#{'a' * 30}" }
  let(:url) { "https://ma-casa.minhasuite.com" }
  let(:tmp) { Pathname(Dir.mktmpdir) }

  def with_env(vars)
    old = vars.keys.to_h { |k| [ k, ENV[k] ] }
    vars.each { |k, v| ENV[k] = v }
    yield
  ensure
    old.each { |k, v| ENV[k] = v }
  end

  around do |ex|
    with_env("SUPERVISOR_URL" => base, "SUPERVISOR_TOKEN" => "x" * 40, "INTEGRATOR_URL" => "https://central.exemplo.com",
             "INTEGRATOR_TOKEN" => "ma_inst_abc", "INTEGRATOR_HUB" => nil) { ex.run }
  end

  before do
    tenant
    allow(Integrator).to receive(:state_path).and_return(tmp.join("integrator.json"))
    allow(ServerVitals).to receive(:path).and_return(tmp.join("vitals.json"))
  end

  after { FileUtils.rm_rf(tmp) }

  def live(data) = stub_request(:get, "#{base}/system/remote").to_return(body: { data: data }.to_json)
  def post_on = stub_request(:post, "#{base}/system/remote").with(body: { provider: "cloudflare", token: token }.to_json).to_return(body: { data: {} }.to_json)
  def apply(body) = RemoteAccess::IntegratorTunnel.apply!(body, tenant: tenant)
  def ra = tenant.reload.settings["remote_access"] || {}

  describe "provedor central" do
    it "liga pelo supervisor e guarda o token cifrado; mesmo token com o container de pé não religa" do
      live(manual: false, provider: nil, state: nil)
      on = post_on
      expect(apply("tunnel" => { "url" => url, "token" => token })).to eq("starting")
      expect(on).to have_been_requested.once
      expect(ra).to include("provider" => "central", "enabled" => true, "url" => url)
      expect(ra["secret"]).not_to include(token)
      expect(RemoteAccess.unseal(ra["secret"])).to eq(token)

      live(manual: false, provider: "cloudflare", state: "running")
      expect(apply("tunnel" => { "url" => url, "token" => token })).to eq("running")
      expect(on).to have_been_requested.once
    end

    it "religa se o container sumiu ou o token mudou" do
      live(manual: false, provider: nil, state: nil)
      on = post_on
      apply("tunnel" => { "url" => url, "token" => token })
      apply("tunnel" => { "url" => url, "token" => token }) # container não está rodando
      expect(on).to have_been_requested.twice

      live(manual: false, provider: "cloudflare", state: "running")
      novo = stub_request(:post, "#{base}/system/remote").with(body: { provider: "cloudflare", token: "novo-#{token}" }.to_json).to_return(body: "{}")
      apply("tunnel" => { "url" => url, "token" => "novo-#{token}" })
      expect(novo).to have_been_requested
    end

    it "tunnel null desliga o da central; chave ausente não mexe" do
      live(manual: false, provider: nil, state: nil)
      post_on
      apply("tunnel" => { "url" => url, "token" => token })
      WebMock::RequestRegistry.instance.reset!
      expect(apply("max_version" => nil)).to be_nil
      expect(WebMock).not_to have_requested(:any, /supervisor/)

      live(manual: false, provider: "cloudflare", state: "running")
      off = stub_request(:delete, "#{base}/system/remote").to_return(body: "{}")
      expect(apply("tunnel" => nil)).to eq("off")
      expect(off).to have_been_requested
      expect(ra).to include("enabled" => false, "secret" => nil)
    end

    it "o túnel manual do compose e o token colado pelo dono têm prioridade" do
      live(manual: true)
      expect(apply("tunnel" => { "url" => url, "token" => token })).to eq("manual")
      RemoteAccess.save!(tenant, "provider" => "cloudflare", "enabled" => true, "secret" => RemoteAccess.seal("tok-dono-#{'d' * 30}"))
      live(manual: false, provider: "cloudflare", state: "running")
      expect(apply("tunnel" => { "url" => url, "token" => token })).to eq("other")
      expect(apply("tunnel" => nil)).to eq("other")
      expect(WebMock).not_to have_requested(:post, "#{base}/system/remote")
      expect(WebMock).not_to have_requested(:delete, "#{base}/system/remote")
      expect(ra["provider"]).to eq("cloudflare")
      expect(RemoteAccess.unseal(ra["secret"])).to eq("tok-dono-#{'d' * 30}")
    end

    it "supervisor fora do ar ou sem SUPERVISOR_URL só registra o estado; payload estranho vira erro" do
      stub_request(:get, "#{base}/system/remote").to_raise(Errno::ECONNREFUSED)
      expect(apply("tunnel" => { "url" => url, "token" => token })).to eq("offline")
      expect(ra.dig("central", "error")).to eq("Supervisor dos aplicativos fora do ar.")
      with_env("SUPERVISOR_URL" => nil) { expect(apply("tunnel" => { "url" => url, "token" => token })).to eq("offline") }
      expect(apply("tunnel" => { "url" => "http://inseguro", "token" => token })).to eq("error")
      expect(apply("tunnel" => "x")).to eq("error")
    end

    it "o envio do resumo entrega o túnel ao provedor, sem gravar o token em storage/integrator.json" do
      live(manual: false, provider: nil, state: nil)
      on = post_on
      stub_request(:post, "https://central.exemplo.com/api/v1/integrador/resumo")
        .to_return(status: 200, body: { max_version: nil, status: "ok", tunnel: { url: url, token: token } }.to_json)
      IntegratorReportJob.perform_now
      expect(on).to have_been_requested
      expect(File.read(tmp.join("integrator.json"))).not_to include(token)
      expect(Integrator.state["error"]).to be_nil

      stub_request(:get, "#{base}/system/remote").to_raise(Errno::ECONNREFUSED)
      expect { Integrator.send_report! }.not_to raise_error
    end

    it "o resumo leva o bloco remote só com a situação e a url, sem token" do
      live(manual: false, provider: nil, state: nil)
      expect(Integrator::Report.build["remote"]).to eq("state" => "off")
      RemoteAccess.save!(tenant, "provider" => "central", "enabled" => true, "url" => url, "secret" => RemoteAccess.seal(token))
      live(manual: false, provider: "cloudflare", state: "running")
      r = Integrator::Report.build
      expect(r["remote"]).to eq("state" => "running", "url" => url)
      expect(r.to_json).not_to include(token, "tok-")
      live(manual: true)
      expect(RemoteAccess.report(tenant)).to eq("state" => "manual")
      RemoteAccess.save!(tenant, "provider" => "cloudflare", "enabled" => true)
      live(manual: false, provider: "cloudflare", state: "running")
      expect(RemoteAccess.report(tenant)).to eq("state" => "other")
      stub_request(:get, "#{base}/system/remote").to_raise(Errno::ECONNREFUSED)
      expect(RemoteAccess.report(tenant)).to eq("state" => "offline")
    end

    it "o tenant do estado é o mais antigo do servidor" do
      tenant
      travel(1.minute) { create(:tenant) }
      expect(RemoteAccess.central_tenant).to eq(tenant)
    end
  end

  describe "tela Configurações → Acesso remoto" do
    def sign_in(u = owner) = post("/entrar", params: { email: u.email, password: "12345678" })

    before { sign_in }

    it "cartão só leitura: conectado com o endereço, sem o Desligar de cima e com a nota no do token colado" do
      RemoteAccess.save!(tenant, "provider" => "central", "enabled" => true, "url" => url, "secret" => RemoteAccess.seal(token),
                                 "central" => { "state" => "running" })
      live(manual: false, provider: "cloudflare", state: "running")
      get "/configuracoes/acesso-remoto"
      expect(response.body).to include("Pela central do integrador", "Conectado", url, "substitui o acesso da central", "Cloudflare Tunnel", "Em breve")
      expect(response.body).not_to include(token)
      expect(response.body).not_to include("Desligar o acesso remoto?")
      delete "/configuracoes/acesso-remoto"
      expect(flash[:alert]).to eq("Este acesso é da central do integrador; quem liga e remove é ela.")
      patch "/configuracoes/acesso-remoto", params: { provider: "central" }
      expect(flash[:alert]).to eq("Este acesso é da central do integrador; quem liga e remove é ela.")
    end

    it "estados: aguardando, erro, supervisor fora do ar, configurado no servidor; some sem INTEGRATOR_*" do
      live(manual: false)
      get "/configuracoes/acesso-remoto"
      expect(response.body).to include("Aguardando a central")
      RemoteAccess.save!(tenant, "central" => { "state" => "error", "error" => "A central mandou um acesso remoto em formato inválido." })
      get "/configuracoes/acesso-remoto"
      expect(response.body).to include("Com erro", "formato inválido")
      live(manual: true)
      get "/configuracoes/acesso-remoto"
      expect(response.body).to include("vale sobre o da central")
      stub_request(:get, "#{base}/system/remote").to_raise(Errno::ECONNREFUSED)
      get "/configuracoes/acesso-remoto"
      expect(response.body).to include("Supervisor fora do ar")
      # O último resumo contou "offline", mas o supervisor já voltou: vale o estado ao vivo.
      RemoteAccess.save!(tenant, "central" => { "state" => "offline" })
      live(manual: false)
      get "/configuracoes/acesso-remoto"
      expect(response.body).to include("Aguardando a central")
      expect(response.body).not_to include("Supervisor fora do ar")
      with_env("INTEGRATOR_URL" => nil) do
        get "/configuracoes/acesso-remoto"
        expect(response.body).not_to include("Pela central do integrador")
      end
    end

    it "token colado com o da central ligado: campo vazio não reaproveita o token da central" do
      RemoteAccess.save!(tenant, "provider" => "central", "enabled" => true, "url" => url, "secret" => RemoteAccess.seal(token))
      patch "/configuracoes/acesso-remoto", params: { provider: "cloudflare", remote: { token: "", url: "" } }
      expect(flash[:alert]).to eq("Token do túnel inválido.")
    end
  end

  describe "install.sh" do
    let(:dir) { Dir.mktmpdir("integrador") }
    let(:env_path) { File.join(dir, ".env") }

    after { FileUtils.rm_rf(dir) }

    def gravar(vars)
      out, status = Open3.capture2e(vars, "bash", "-c", %(source "$1"; integrador_gravar "$2"), "bash", Rails.root.join("install.sh").to_s, env_path)
      [ out, status ]
    end

    it "grava INTEGRATOR_URL e INTEGRATOR_TOKEN a partir de MA_INTEGRATOR_*, sem sobrescrever" do
      File.write(env_path, "SECRET_KEY_BASE=abc\n")
      out, status = gravar("MA_INTEGRATOR_URL" => "https://central.exemplo.com/", "MA_INTEGRATOR_TOKEN" => "ma_inst_#{'x' * 20}")
      expect(status).to be_success, out
      expect(File.read(env_path)).to eq("SECRET_KEY_BASE=abc\nINTEGRATOR_URL=https://central.exemplo.com\nINTEGRATOR_TOKEN=ma_inst_#{'x' * 20}\n")

      gravar("MA_INTEGRATOR_URL" => "https://outra.exemplo.com", "MA_INTEGRATOR_TOKEN" => "ma_inst_#{'y' * 20}")
      expect(File.read(env_path).scan("INTEGRATOR_").size).to eq(2)
      expect(File.read(env_path)).to include("central.exemplo.com", "x" * 20)

      _, status = gravar({})
      expect(status).to be_success
      _, status = gravar("MA_INTEGRATOR_TOKEN" => "tem espaço\nE=1")
      expect(status).not_to be_success
    end
  end
end
