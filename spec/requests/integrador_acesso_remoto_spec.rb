require "rails_helper"

# issues#143: a central cria o túnel Cloudflare de cada instalação (Integrator::Tunnel), entrega pelo resumo e a
# página mostra e gerencia. Nenhum pedido sai para a Cloudflare de verdade (WebMock).
RSpec.describe "Integrador: acesso remoto pela central" do
  let(:owner) { create(:user) }
  let(:tenant) { owner.tenant }
  let(:cf) { "https://api.cloudflare.com/client/v4" }
  let(:acc) { "#{cf}/accounts/acc1" }
  let(:zone) { "#{cf}/zones/zone1" }
  let(:tid) { "11111111-2222-3333-4444-555555555555" }
  let(:token) { "eyJhIjoiYWNjMSIsInQiOiJ0dW4xIiwicyI6InNlZ3JlZG8ifQ" }
  let(:cf_env) { { "CF_API_TOKEN" => "cf-token-de-teste", "CF_ACCOUNT_ID" => "acc1", "CF_ZONE_ID" => "zone1", "CF_ZONE_NAME" => "minhasuite.com" } }
  let!(:inst_and_token) { within(tenant) { Installation.create_with_token!(name: "Casa do João") } }
  let(:inst) { inst_and_token.first }

  def with_env(vars)
    old = vars.keys.to_h { |k| [ k, ENV[k] ] }
    vars.each { |k, v| ENV[k] = v }
    yield
  ensure
    old.each { |k, v| ENV[k] = v }
  end

  around { |ex| with_env(cf_env.merge("INTEGRATOR_HUB" => "1")) { ex.run } }

  def ok(result) = { status: 200, body: { success: true, errors: [], result: result }.to_json, headers: { "Content-Type" => "application/json" } }
  def fail(status, msg) = { status: status, body: { success: false, errors: [ { code: 1000, message: msg } ], result: nil }.to_json }

  def stub_create(host: "ma-casa-do-joao.minhasuite.com")
    {
      dns_check: stub_request(:get, "#{zone}/dns_records").with(query: { name: host }).to_return(ok([])),
      tunnel: stub_request(:post, "#{acc}/cfd_tunnel").with(body: { name: host.split(".").first, config_src: "cloudflare" }.to_json).to_return(ok({ id: tid })),
      config: stub_request(:put, "#{acc}/cfd_tunnel/#{tid}/configurations")
                .with(body: { config: { ingress: [ { hostname: host, service: "http://web:3000" }, { service: "http_status:404" } ] } }.to_json).to_return(ok({})),
      cname: stub_request(:post, "#{zone}/dns_records").with(body: hash_including("type" => "CNAME", "name" => host, "content" => "#{tid}.cfargotunnel.com", "proxied" => true))
                .to_return(ok({ id: "dns1" })),
      token: stub_request(:get, "#{acc}/cfd_tunnel/#{tid}/token").to_return(ok(token))
    }
  end

  def stub_delete
    { dns: stub_request(:delete, "#{zone}/dns_records/dns1").to_return(ok({ id: "dns1" })),
      conns: stub_request(:delete, "#{acc}/cfd_tunnel/#{tid}/connections").to_return(ok(nil)),
      tunnel: stub_request(:delete, "#{acc}/cfd_tunnel/#{tid}").to_return(ok({ id: tid })) }
  end

  def give_tunnel!(state: nil)
    within(tenant) do
      inst.update!(tunnel_id: tid, tunnel_hostname: "ma-casa.minhasuite.com", tunnel_dns_record_id: "dns1", tunnel_token: token, tunnel_state: state)
    end
  end

  describe "cliente da Cloudflare (Integrator::Tunnel)" do
    it "cria túnel, entrada, CNAME e guarda o token cifrado" do
      s = stub_create
      expect(Integrator::Tunnel.create!(inst, "casa-do-joao")).to eq("ma-casa-do-joao.minhasuite.com")
      s.each_value { |st| expect(st).to have_been_requested }
      inst.reload
      expect(inst).to have_attributes(tunnel_id: tid, tunnel_hostname: "ma-casa-do-joao.minhasuite.com", tunnel_dns_record_id: "dns1", tunnel_token: token)
      raw = ActiveRecord::Base.connection.select_value("SELECT tunnel_token FROM installations WHERE id = '#{inst.id}'")
      expect(raw).not_to include(token)
      expect(inst.tunnel_payload).to eq("url" => "https://ma-casa-do-joao.minhasuite.com", "token" => token)
    end

    it "erro no meio desfaz o que já criou (sem túnel nem DNS órfão) e vira mensagem legível" do
      s = stub_create
      stub_request(:get, "#{acc}/cfd_tunnel/#{tid}/token").to_return(fail(500, "boom"))
      d = stub_delete
      expect { Integrator::Tunnel.create!(inst, "casa-do-joao") }.to raise_error(Integrator::Tunnel::Error, "A Cloudflare recusou (500): boom")
      expect(s[:cname]).to have_been_requested
      expect(d[:dns]).to have_been_requested
      expect(d[:tunnel]).to have_been_requested
      expect(inst.reload.tunnel?).to be(false)
    end

    it "falha ao apagar o DNS no desfazer ainda tenta apagar o túnel" do
      stub_create
      stub_request(:get, "#{acc}/cfd_tunnel/#{tid}/token").to_return(fail(500, "boom"))
      d = stub_delete
      stub_request(:delete, "#{zone}/dns_records/dns1").to_return(fail(500, "dns fora"))
      expect { Integrator::Tunnel.create!(inst, "casa-do-joao") }.to raise_error(Integrator::Tunnel::Error, "A Cloudflare recusou (500): boom")
      expect(d[:tunnel]).to have_been_requested
    end

    it "erro ao criar o DNS apaga só o túnel; Cloudflare fora do ar vira texto" do
      stub_create
      stub_request(:post, "#{zone}/dns_records").to_return(fail(400, "Record already exists."))
      d = stub_delete
      expect { Integrator::Tunnel.create!(inst, "casa-do-joao") }.to raise_error(Integrator::Tunnel::Error, /Record already exists/)
      expect(d[:tunnel]).to have_been_requested
      expect(d[:dns]).not_to have_been_requested

      stub_request(:get, "#{zone}/dns_records").with(query: hash_including({})).to_raise(Errno::ECONNREFUSED)
      expect { Integrator::Tunnel.create!(inst, "casa-do-joao") }.to raise_error(Integrator::Tunnel::Error, "A Cloudflare não respondeu. Tente de novo em instantes.")
    end

    it "recusa nome fora do formato, reservado, de outra instalação ou com registro DNS na zona (sem criar nada)" do
      create_req = stub_request(:post, "#{acc}/cfd_tunnel")
      %w[ab -casa casa- ca--sa Casa! www api minhasuite].each do |bad|
        expect { Integrator::Tunnel.create!(inst, bad) }.to raise_error(Integrator::Tunnel::Error), bad
      end
      expect { Integrator::Tunnel.create!(inst, "a" * 31) }.to raise_error(Integrator::Tunnel::Error)

      other, = within(tenant) { Installation.create_with_token!(name: "Padaria") }
      within(tenant) { other.update!(tunnel_id: "x", tunnel_hostname: "ma-padaria.minhasuite.com") }
      expect { Integrator::Tunnel.create!(inst, "padaria") }.to raise_error(Integrator::Tunnel::Error, /já é de outra instalação/)

      stub_request(:get, "#{zone}/dns_records").with(query: { name: "ma-existe.minhasuite.com" })
        .to_return(ok([ { id: "r9", type: "A", name: "ma-existe.minhasuite.com" } ]))
      expect { Integrator::Tunnel.create!(inst, "existe") }.to raise_error(Integrator::Tunnel::Error, /nunca sobrescreve/)
      expect(create_req).not_to have_been_requested
      expect(Integrator::Tunnel.suggest(inst)).to eq("casa-do-joao")
    end

    it "gira o segredo e troca o token; remove pelo id gravado (404 conta como removido)" do
      give_tunnel!
      rot = stub_request(:patch, "#{acc}/cfd_tunnel/#{tid}").with(body: hash_including("tunnel_secret")).to_return(ok({ id: tid }))
      stub_request(:get, "#{acc}/cfd_tunnel/#{tid}/token").to_return(ok("novo-token-#{'b' * 30}"))
      Integrator::Tunnel.rotate!(inst)
      expect(rot).to have_been_requested
      expect(inst.reload.tunnel_token).to eq("novo-token-#{'b' * 30}")

      d = stub_delete
      d[:dns] = stub_request(:delete, "#{zone}/dns_records/dns1").to_return(fail(404, "Record not found"))
      Integrator::Tunnel.remove!(inst)
      expect(d[:dns]).to have_been_requested
      expect(d[:conns]).to have_been_requested
      expect(d[:tunnel]).to have_been_requested
      expect(inst.reload).to have_attributes(tunnel_id: nil, tunnel_hostname: nil, tunnel_token: nil)
      expect(WebMock).not_to have_requested(:delete, %r{dns_records\?name})
    end

    it "a exportação de dados (LGPD) não leva o token do túnel" do
      give_tunnel!
      exported = within(tenant) { Accounts::ExportData.call(tenant, owner)[:installations] }
      expect(exported.first.keys).not_to include("tunnel_token", "token_digest")
      expect(exported.to_json).not_to include(token)
    end

    it "situação: conexões ao vivo; Cloudflare fora = o último informado" do
      give_tunnel!(state: "starting")
      stub_request(:get, "#{acc}/cfd_tunnel/#{tid}/connections").to_return(ok([ { id: "c1", conns: [ { id: "a" }, { id: "b" } ] } ]))
      expect(Integrator::Tunnel.situation(inst)).to eq("key" => "connected", "stale" => false)
      stub_request(:get, "#{acc}/cfd_tunnel/#{tid}/connections").to_return(ok([]))
      expect(Integrator::Tunnel.situation(inst)["key"]).to eq("waiting")
      stub_request(:get, "#{acc}/cfd_tunnel/#{tid}/connections").to_timeout
      within(tenant) { inst.update!(tunnel_state: "running") }
      expect(Integrator::Tunnel.situation(inst)).to eq("key" => "connected", "stale" => true)
      within(tenant) { inst.update!(tunnel_state: "manual") }
      expect(Integrator::Tunnel.situation(inst)["key"]).to eq("manual")
    end
  end

  describe "resumo" do
    let(:payload) { { "schema" => 1, "version" => { "tag" => "v1.0.0" }, "server" => { "temp" => 50 }, "remote" => { "state" => "running", "url" => "https://ma-casa.minhasuite.com" } } }

    def report(tok = inst_and_token.last) = post("/api/v1/integrador/resumo", params: payload, as: :json, headers: { "Authorization" => "Bearer #{tok}" })

    it "com túnel leva url e token; grava a situação contada" do
      give_tunnel!
      report
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["tunnel"]).to eq("url" => "https://ma-casa.minhasuite.com", "token" => token)
      expect(inst.reload.tunnel_state).to eq("running")
      expect(inst.tunnel_situation).to eq("connected")
    end

    it "sem túnel responde tunnel null; central sem as CF_* também; token errado continua 404" do
      report
      expect(response.parsed_body).to include("tunnel" => nil, "status" => "ok")
      expect(response.parsed_body).to have_key("tunnel")
      with_env(cf_env.transform_values { nil }) { report }
      expect(response.parsed_body).to include("tunnel" => nil)
      report("errado")
      expect(response).to have_http_status(:not_found)
      expect(response.body).not_to include("tunnel")
    end
  end

  describe "a página da central" do
    def sign_in(u = owner) = post("/entrar", params: { email: u.email, password: "12345678" })

    before { sign_in }

    it "o dono cria, vê, troca o token e remove; nada do token na tela, flash ou auditoria" do
      get "/integrador/#{inst.id}"
      expect(response.body).to include("Criar acesso remoto", "casa-do-joao", "Sem acesso")

      stub_create
      post "/integrador/#{inst.id}/acesso-remoto", params: { tunnel: { name: "casa-do-joao" } }
      expect(response).to redirect_to("/integrador/#{inst.id}")
      expect(flash[:notice]).to include("ma-casa-do-joao.minhasuite.com")

      stub_request(:get, "#{acc}/cfd_tunnel/#{tid}/connections").to_return(ok([]))
      get "/integrador/#{inst.id}"
      expect(response.body).to include("https://ma-casa-do-joao.minhasuite.com", "Aguardando a instalação", "Trocar token", "Remover acesso")
      expect(response.body).not_to include(token)

      stub_request(:patch, "#{acc}/cfd_tunnel/#{tid}").to_return(ok({ id: tid }))
      stub_request(:get, "#{acc}/cfd_tunnel/#{tid}/token").to_return(ok("novo-token-#{'c' * 30}"))
      patch "/integrador/#{inst.id}/acesso-remoto"
      expect(flash[:notice]).to eq("Token trocado. A instalação recebe o novo no próximo resumo.")

      get "/integrador"
      expect(response.body).to include("Acesso remoto", "Aguardando a instalação")

      stub_request(:delete, "#{zone}/dns_records/dns1").to_return(ok({}))
      stub_delete
      delete "/integrador/#{inst.id}/acesso-remoto"
      expect(flash[:notice]).to eq("Acesso remoto removido.")
      expect(inst.reload.tunnel?).to be(false)

      events = AuditEvent.where(auditable_id: inst.id).order(:created_at)
      expect(events.pluck(:action)).to eq(%w[integrator.tunnel.create integrator.tunnel.rotate integrator.tunnel.remove])
      expect(events.map(&:details).to_json).not_to include(token, "novo-token")
    end

    it "erro na criação volta com alerta legível e o nome digitado" do
      stub_request(:get, "#{zone}/dns_records").with(query: { name: "ma-existe.minhasuite.com" }).to_return(ok([ { id: "r9" } ]))
      post "/integrador/#{inst.id}/acesso-remoto", params: { tunnel: { name: "existe" } }
      expect(response).to redirect_to("/integrador/#{inst.id}?tunnel_name=existe")
      expect(flash[:alert]).to include("Já existe um registro ma-existe.minhasuite.com")
    end

    it "apagar a instalação remove túnel e DNS; se a Cloudflare falhar, recusa com a mensagem" do
      give_tunnel!
      stub_request(:delete, "#{zone}/dns_records/dns1").to_return(fail(500, "falhou"))
      delete "/integrador/#{inst.id}"
      expect(flash[:alert]).to include("não foi removida", "falhou")
      expect(ActsAsTenant.without_tenant { Installation.exists?(inst.id) }).to be(true)

      d = stub_delete
      delete "/integrador/#{inst.id}"
      expect(d[:tunnel]).to have_been_requested
      expect(ActsAsTenant.without_tenant { Installation.exists?(inst.id) }).to be(false)
    end

    it "sem as variáveis CF_* o botão some e a página diz por quê" do
      with_env(cf_env.transform_values { nil }) do
        get "/integrador/#{inst.id}"
        expect(response.body).not_to include("Criar acesso remoto")
        expect(response.body).to include("CF_API_TOKEN, CF_ACCOUNT_ID, CF_ZONE_ID e CF_ZONE_NAME")
        post "/integrador/#{inst.id}/acesso-remoto", params: { tunnel: { name: "casa" } }
        expect(flash[:alert]).to eq("A central não tem as variáveis da Cloudflare (CF_*).")
      end
    end

    it "administrador e membro são barrados" do
      %w[admin member].each do |role|
        u = create(:user, tenant: tenant, role: role, email: "#{role}.tunel@ex.com")
        sign_in(u)
        post "/integrador/#{inst.id}/acesso-remoto", params: { tunnel: { name: "casa" } }
        expect(response).to redirect_to("/")
        patch "/integrador/#{inst.id}/acesso-remoto"
        expect(response).to redirect_to("/")
        delete "/integrador/#{inst.id}/acesso-remoto"
        expect(response).to redirect_to("/")
      end
      expect(WebMock).not_to have_requested(:any, /cloudflare/)
    end
  end
end
