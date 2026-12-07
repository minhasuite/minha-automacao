require "rails_helper"
require "rake"

# Registro da instalação na central por código (issues#142): a central mostra um código curto de uso único (7 dias),
# a instalação troca por um token novo em POST /api/v1/integrador/registro e grava URL/nome/token cifrado em
# storage/integrator.json, pela primeira configuração, por Configurações → Sistema ou pela rake do install.sh.
# Nada sai para a rede (WebMock); o estado vai para arquivos temporários.
RSpec.describe "Integrador: registro por código" do
  let(:owner) { create(:user) }
  let(:tenant) { owner.tenant }
  let(:tmp) { Pathname(Dir.mktmpdir) }
  let(:central) { "https://central.exemplo.com" }
  let(:registro) { "#{central}/api/v1/integrador/registro" }
  let(:resumo) { "#{central}/api/v1/integrador/resumo" }

  around do |ex|
    old = ENV.to_h.slice("INTEGRATOR_HUB", "INTEGRATOR_URL", "INTEGRATOR_TOKEN", "MA_CODIGO", "MA_CENTRAL")
    ex.run
  ensure
    %w[INTEGRATOR_HUB INTEGRATOR_URL INTEGRATOR_TOKEN MA_CODIGO MA_CENTRAL].each { |k| ENV[k] = old[k] }
  end

  before do
    %w[INTEGRATOR_HUB INTEGRATOR_URL INTEGRATOR_TOKEN MA_CODIGO MA_CENTRAL].each { |k| ENV.delete(k) }
    allow(Integrator).to receive(:state_path).and_return(tmp.join("integrator.json"))
    allow(ServerVitals).to receive(:path).and_return(tmp.join("vitals.json"))
    allow(SafeHttp).to receive(:lookup).and_return([ "93.184.216.34" ])
  end

  after { FileUtils.rm_rf(tmp) }

  def sign_in(u = owner) = post("/entrar", params: { email: u.email, password: "12345678" })
  def redeem(code) = post("/api/v1/integrador/registro", params: { code: code }, as: :json)
  def audits(action) = AuditEvent.where(action: action)

  describe "central" do
    before { ENV["INTEGRATOR_HUB"] = "1" }

    it "o código: 8 caracteres sem ambíguos, só o digest no banco e válido por 7 dias" do
      inst, _token, code = within(tenant) { Installation.create_with_token!(name: "Casa do João") }
      expect(code).to match(/\A[A-HJKMNP-Z2-9]{4}-[A-HJKMNP-Z2-9]{4}\z/)
      expect(inst.reload.code_digest).to eq(Installation.code_digest(code.delete("-")))
      expect(inst.code_digest).not_to include(code.delete("-"))
      expect(inst.code_expires_at).to be_within(1.minute).of(7.days.from_now)
      expect(Installation.normalize_code(" #{code.downcase.tr('-', ' ')} ")).to eq(code.delete("-"))
      expect(Installation.normalize_code("ABCD-0OIL")).to be_nil
    end

    it "troca o código por um token novo uma vez só; o token devolvido manda resumo e o antigo para" do
      inst, old_token, code = within(tenant) { Installation.create_with_token!(name: "Casa do João") }
      redeem(code.downcase.delete("-"))
      expect(response).to have_http_status(:ok)
      token = response.parsed_body["token"]
      expect(token).to start_with("ma_inst_")
      expect(response.parsed_body["name"]).to eq("Casa do João")
      expect(inst.reload.code_digest).to be_nil
      expect(Installation.find_by_token(token)).to eq(inst)
      expect(Installation.find_by_token(old_token)).to be_nil

      post "/api/v1/integrador/resumo", params: { "schema" => 1, "version" => { "tag" => "v0.9.3" } }, as: :json, headers: { "Authorization" => "Bearer #{token}" }
      expect(response).to have_http_status(:ok)

      redeem(code) # reuso
      expect(response).to have_http_status(:unprocessable_content)
      generic = response.parsed_body.dig("error", "message")
      redeem("ABCD-2345") # errado
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body.dig("error", "message")).to eq(generic)
      redeem("") # vazio
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "código vencido não troca; fora da central é 404" do
      inst, _t, code = within(tenant) { Installation.create_with_token!(name: "Loja") }
      travel_to(8.days.from_now) { redeem(code) }
      expect(response).to have_http_status(:unprocessable_content)
      expect(inst.reload.code_digest).to be_present

      ENV.delete("INTEGRATOR_HUB")
      redeem(code)
      expect(response).to have_http_status(:not_found)
    end

    it "limita as tentativas por IP (429)" do
      store = ActiveSupport::Cache::MemoryStore.new
      allow(Api::V1::IntegratorRegistrationsController.cache_store).to receive(:increment) { |*a, **k| store.increment(*a, **k) }
      10.times { redeem("ABCD-2345") }
      expect(response).to have_http_status(:unprocessable_content)
      redeem("ABCD-2345")
      expect(response).to have_http_status(:too_many_requests)
    end

    it "a tela: Nova instalação mostra o código (e o .env recolhido); Gerar novo código invalida o anterior" do
      sign_in
      post "/integrador", params: { installation: { name: "Casa do João" } }
      expect(response.body).to include("Código de registro", "INTEGRATOR_TOKEN=ma_inst_")
      first = response.body[/[A-HJKMNP-Z2-9]{4}-[A-HJKMNP-Z2-9]{4}/]
      inst = within(tenant) { Installation.last }
      expect(Installation.code_digest(first.delete("-"))).to eq(inst.code_digest)
      expect(flash.to_h.values.join).not_to include(first)

      get "/integrador/#{inst.id}"
      expect(response.body).to include("Gerar novo código")
      expect(response.body).not_to include("o token muda") # ainda não mandou resumo: sem confirmação

      post "/integrador/#{inst.id}/codigo", headers: { "Accept" => "text/vnd.turbo-stream.html" }
      expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      second = response.body[/[A-HJKMNP-Z2-9]{4}-[A-HJKMNP-Z2-9]{4}/]
      expect(second).to be_present
      expect(inst.reload.code_digest).to eq(Installation.code_digest(second.delete("-")))
      redeem(first)
      expect(response).to have_http_status(:unprocessable_content)

      within(tenant) { inst.update!(last_seen_at: Time.current) }
      get "/integrador/#{inst.id}"
      expect(response.body).to include("data-turbo-confirm", "o token muda")

      post "/integrador/#{inst.id}/codigo" # sem Turbo: a página inteira
      expect(response.body).to include("Novo código de registro")
    end
  end

  describe "instalação" do
    def stub_registro(status: 200, body: { token: "ma_inst_novo", name: "Casa do João" })
      stub_request(:post, registro).to_return(status: status, body: body.to_json, headers: { "Content-Type" => "application/json" })
    end

    it "registra: grava URL, nome e token cifrado, e o próximo resumo já sai com o token novo" do
      req = stub_registro
      Integrator.save_state!("channel" => "beta") # canal imposto por outra central antes
      expect(Integrator.register!("central.exemplo.com/", "abcd 2345", user: owner)).to eq("Casa do João")
      expect(Integrator.channel).to be_nil
      expect(req.with(body: { code: "abcd 2345" }.to_json)).to have_been_requested

      raw = File.read(Integrator.state_path)
      expect(raw).not_to include("ma_inst_novo")
      expect(Integrator.state).to include("url" => central, "name" => "Casa do João")
      expect(Integrator.source).to eq("registered")
      expect(audits("integrator.link").last.details.to_s).not_to include("ma_inst_novo")

      sent = stub_request(:post, resumo).with(headers: { "Authorization" => "Bearer ma_inst_novo" }).to_return(status: 200, body: "{}")
      IntegratorReportJob.perform_now
      expect(sent).to have_been_requested
      expect(Integrator.state["sent_at"]).to be_present
    end

    it "422, central errada e erro de rede não gravam nada e devolvem a mensagem" do
      stub_registro(status: 422, body: { error: { code: "invalid_code" } })
      expect { Integrator.register!(central, "ABCD-2345") }.to raise_error(Integrator::Error, /inválido, já usado ou vencido/)
      stub_registro(status: 404, body: {})
      expect { Integrator.register!(central, "ABCD-2345") }.to raise_error(Integrator::Error, /não é uma central/)
      stub_request(:post, registro).to_return(status: 404, body: "<html>Not Found</html>", headers: { "Content-Type" => "text/html" })
      expect { Integrator.register!(central, "ABCD-2345") }.to raise_error(Integrator::Error, /não é uma central/)
      stub_request(:post, registro).to_raise(Errno::ECONNREFUSED)
      expect { Integrator.register!(central, "ABCD-2345") }.to raise_error(Integrator::Error, /Não deu para falar com a central/)
      expect { Integrator.register!(central, "curto") }.to raise_error(Integrator::Error)
      allow(SafeHttp).to receive(:lookup).and_return([ "192.168.0.10" ])
      expect { Integrator.register!(central, "ABCD-2345") }.to raise_error(Integrator::Error, /bloqueado/) { |e| expect(e).not_to be_retryable }
      expect(File.exist?(Integrator.state_path)).to be(false)
      expect(Integrator.reporting?).to be(false)
    end

    it "sem empresa ainda (instalador antes da primeira configuração) registra sem AuditEvent; data de envio inválida vira nil" do
      stub_registro
      expect(Tenant.count).to eq(0)
      expect(Rails.logger).not_to receive(:warn)
      expect(Integrator.register!(central, "ABCD-2345")).to eq("Casa do João")
      expect(AuditEvent.count).to eq(0)

      Integrator.save_state!("sent_at" => "não é data")
      expect(Integrator.last_sent_at).to be_nil
      expect(Integrator.technical_to_integrator?).to be(false)
    end

    it "o .env vale primeiro e não deixa registrar nem desligar" do
      ENV["INTEGRATOR_URL"] = "https://outra.exemplo.com"
      ENV["INTEGRATOR_TOKEN"] = "ma_inst_env"
      expect(Integrator.source).to eq("env")
      expect { Integrator.register!(central, "ABCD-2345") }.to raise_error(Integrator::Error, /\.env/)
      expect(Integrator.unlink!).to be(false)
    end

    it "primeira configuração: passo opcional logo depois da conta; erro fica no passo com o digitado; certo segue" do
      post "/primeira-configuracao/account", params: { onboarding: { name: "Ana Dona", email: "ana@ex.com", password: "12345678" } }
      expect(response).to redirect_to("/primeira-configuracao/integrator")
      get "/primeira-configuracao/integrator"
      expect(response.body).to include("Central do integrador", Integrator::DEFAULT_URL, "Agora não")

      stub_registro(status: 422, body: {})
      post "/primeira-configuracao/integrator", params: { onboarding: { code: "abcd-2345", url: central } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("inválido, já usado ou vencido", "abcd-2345", central)

      stub_registro
      post "/primeira-configuracao/integrator", params: { onboarding: { code: "abcd-2345", url: central } }
      expect(response).to redirect_to("/primeira-configuracao/home")
      expect(flash[:notice]).to eq("Ligada à central como Casa do João")
      get "/primeira-configuracao/integrator"
      expect(response.body).to include("Ligada à central como Casa do João")
    end

    it "primeira configuração: pular não registra nada" do
      post "/primeira-configuracao/account", params: { onboarding: { name: "Ana Dona", email: "ana@ex.com", password: "12345678" } }
      post "/primeira-configuracao/integrator/pular"
      expect(response).to redirect_to("/primeira-configuracao/home")
      expect(Integrator.reporting?).to be(false)
    end

    it "Configurações → Sistema: só o dono vê; liga por código, mostra a ligação e desliga (com AuditEvent)" do
      sign_in
      get "/configuracoes/sistema"
      expect(response.body).to include("Central do integrador", "Ligar por código")

      stub_registro(status: 422, body: {})
      post "/configuracoes/sistema/central", params: { code: "WXYZ-2345", url: central }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("WXYZ-2345", "inválido, já usado ou vencido")

      stub_registro
      post "/configuracoes/sistema/central", params: { code: "WXYZ-2345", url: central }
      expect(flash[:notice]).to include("Casa do João")
      get "/configuracoes/sistema"
      expect(response.body).to include("Casa do João", central, "Desligar")
      expect(response.body).not_to include("ma_inst_novo")
      expect(audits("integrator.link").count).to eq(1)

      Integrator.save_state!("max_version" => "v0.9.3", "channel" => "beta")
      delete "/configuracoes/sistema/central"
      expect(Integrator.reporting?).to be(false)
      expect(Integrator.max_version).to be_nil # o freio daquela central sai junto
      expect(Integrator.state).not_to have_key("channel") # e o canal que ela impôs
      expect(audits("integrator.unlink").last.user_id).to eq(owner.id)
      expect(audits("integrator.unlink").last.details.to_s).not_to include("ma_inst")

      ENV["INTEGRATOR_URL"] = "https://outra.exemplo.com"
      ENV["INTEGRATOR_TOKEN"] = "ma_inst_env"
      get "/configuracoes/sistema"
      expect(response.body).to include("Definida no servidor", "https://outra.exemplo.com")
      expect(response.body).not_to include("Ligar por código", "Desligar")

      admin = create(:user, tenant: tenant, role: "admin", email: "adm.integ@ex.com")
      sign_in(admin)
      get "/configuracoes/sistema"
      expect(response.body).not_to include("Central do integrador")
      post "/configuracoes/sistema/central", params: { code: "WXYZ-2345", url: central }
      expect(audits("integrator.link").count).to eq(1)

      create(:user, email: "outra.empresa@ex.com") # VPS com várias empresas: ninguém liga o servidor pela tela
      sign_in
      get "/configuracoes/sistema"
      expect(response.body).not_to include("Central do integrador")
    end

    describe "rake integrador:registrar (install.sh)" do
      before { Rails.application.load_tasks if Rake::Task.tasks.empty? }

      def run_task
        Rake::Task["integrador:registrar"].reenable
        Rake::Task["integrador:registrar"].invoke
      end

      it "registra com MA_CODIGO/MA_CENTRAL e, já ligada, não registra de novo" do
        req = stub_registro
        ENV["MA_CODIGO"] = "ABCD-2345"
        ENV["MA_CENTRAL"] = central
        expect { run_task }.to output(/Registrada na central como Casa do João/).to_stdout
        expect { run_task }.to output(/já está ligada/).to_stdout
        expect(req).to have_been_requested.once
      end

      it "erro do registro sai com mensagem e código de erro" do
        stub_registro(status: 422, body: {})
        ENV["MA_CODIGO"] = "ABCD-2345"
        ENV["MA_CENTRAL"] = central
        expect { run_task }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }.and output(/Não deu para registrar na central/).to_stderr
        expect(Integrator.reporting?).to be(false)
      end

      # Primeiro boot da imagem pronta (issues#156): 75 = tentar de novo (o arquivo do código fica); 1 = recusa de vez.
      it "sem rede ou central fora do ar sai com 75 (tentar de novo); código recusado ou fora do formato sai com 1" do
        ENV["MA_CODIGO"] = "ABCD-2345"
        ENV["MA_CENTRAL"] = central
        stub_request(:post, registro).to_raise(Errno::ECONNREFUSED)
        expect { run_task }.to raise_error(SystemExit) { |e| expect(e.status).to eq(75) }.and output(/Não deu para falar com a central/).to_stderr
        [ 429, 500, 502 ].each do |status|
          stub_registro(status: status, body: {})
          expect { run_task }.to raise_error(SystemExit) { |e| expect(e.status).to eq(75) }.and output.to_stderr
        end
        stub_registro(status: 404, body: {})
        expect { run_task }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }.and output(/não é uma central/).to_stderr
        ENV["MA_CODIGO"] = "curto"
        expect { run_task }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }.and output.to_stderr
        expect(Integrator.reporting?).to be(false)
      end
    end
  end
end
