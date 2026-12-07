require "rails_helper"

# Troca automática dos segredos do servidor (issues#160; docs/segredos.md, "Troca automática"): "Trocar agora" em
# Configurações → Segredos e POST /api/v1/system/secrets/:name/rotate, só o Dono e só com supervisor; o resultado é
# aplicado uma vez só depois do reinício (SecretRotationSyncJob). Nenhum valor na tela, flash, log, AuditEvent ou resposta.
RSpec.describe "Segredos: troca automática" do
  let(:owner) { create(:user, role: "owner") }
  let(:tenant) { owner.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let(:base) { "http://supervisor:8099" }
  let(:status_file) { Rails.root.join("tmp/secrets-status-#{SecureRandom.hex(4)}.json").to_s }
  let(:rotate_url) { "#{base}/system/secrets/rotate" }

  def sign_in(u = owner) = post("/entrar", params: { email: u.email, password: "12345678" })

  def with_env(vars)
    old = vars.keys.to_h { |k| [ k, ENV[k] ] }
    vars.each { |k, v| ENV[k] = v }
    yield
  ensure
    old.each { |k, v| ENV[k] = v }
  end

  def write_status(id, state, step: "done", name: "DB_PASSWORD", apps_failed: [])
    File.write(status_file, { id: id, name: name, user_id: owner.id.to_s, state: state, step: step, at: Time.current.utc.iso8601,
                              message: "", apps_failed: apps_failed }.to_json)
  end

  def operations = Secrets::ServerRotation.operations(tenant.reload)

  around do |ex|
    with_env("SUPERVISOR_URL" => base, "SUPERVISOR_TOKEN" => "x" * 40, "SECRETS_STATUS_FILE" => status_file,
             "DB_PASSWORD" => "senha-do-banco-#{'1' * 20}", "CF_TUNNEL_TOKEN" => "tunel-#{'2' * 20}", "HOMEKIT_BRIDGE_KEY" => nil) { ex.run }
  ensure
    FileUtils.rm_f(status_file)
  end

  describe "tela" do
    it "mostra \"Trocar agora\" só nas automáticas definidas, com a confirmação do reinício" do
      sign_in
      get "/configuracoes/segredos"
      expect(response).to have_http_status(:ok)
      html = Nokogiri::HTML(response.body)
      forms = html.css("form[action^='/configuracoes/segredos/servidor/'][action$='/trocar']")
      expect(forms.map { _1["action"] }).to contain_exactly("/configuracoes/segredos/servidor/DB_PASSWORD/trocar",
                                                            "/configuracoes/segredos/servidor/SUPERVISOR_TOKEN/trocar")
      db = forms.find { _1["action"].include?("DB_PASSWORD") }
      expect(db["data-turbo-confirm"]).to include("cerca de 1 minuto fora do ar")
      expect(db["data-turbo-confirm-button"]).to eq("Trocar")
      expect(response.body).to include("Trocar agora")
      # As manuais e as sem valor continuam com o "Troquei"; SECRET_KEY_BASE sem ação.
      expect(html.css("form[action='/configuracoes/segredos/servidor/CF_TUNNEL_TOKEN']")).to be_present
      expect(html.css("form[action='/configuracoes/segredos/servidor/DB_PASSWORD']")).to be_empty
    end

    it "sem supervisor (VPS de demonstração) não há botão e o pedido explica" do
      with_env("SUPERVISOR_URL" => nil) do
        sign_in
        get "/configuracoes/segredos"
        expect(response.body).not_to include("Trocar agora")
        expect(response.body).to include("/configuracoes/segredos/servidor/DB_PASSWORD\"")
        post "/configuracoes/segredos/servidor/DB_PASSWORD/trocar"
        expect(flash[:alert]).to include("servidor local")
      end
    end

    it "chave de serviço só tem botão ligada a uma chave de integração ativa desta instalação" do
      sign_in
      with_env("HOMEKIT_BRIDGE_KEY" => "svc_#{'z' * 43}") do
        get "/configuracoes/segredos"
        expect(response.body).not_to include("HOMEKIT_BRIDGE_KEY/trocar")
      end
      plain = within(tenant) { ServiceApiKey.issue(owner, name: "HomeKit", scopes: %w[read command], site_ids: [ site.id ]).last }
      with_env("HOMEKIT_BRIDGE_KEY" => plain) do
        get "/configuracoes/segredos"
        expect(response.body).to include("HOMEKIT_BRIDGE_KEY/trocar")
        expect(response.body).not_to include(plain)
      end
    end

    it "pede ao supervisor, mostra o andamento e depois o resultado; só o Dono" do
      stub = stub_request(:post, rotate_url).with(headers: { "Authorization" => "Bearer #{'x' * 40}" }) { |r| JSON.parse(r.body)["names"] == %w[DB_PASSWORD] }
                                            .to_return(status: 202, body: { data: { state: "running" } }.to_json)
      sign_in
      post "/configuracoes/segredos/servidor/DB_PASSWORD/trocar"
      expect(response).to redirect_to("/configuracoes/segredos#servidor")
      expect(flash[:notice]).to include("DB_PASSWORD", "reinicia")
      expect(stub).to have_been_requested.once
      op = operations.values.last
      expect(op).to include("name" => "DB_PASSWORD", "user_id" => owner.id.to_s)

      get "/configuracoes/segredos"
      expect(response.body).to include("Trocando DB_PASSWORD", "ss-reload", "Pedido enviado")
      write_status(op["id"], "running", step: "restart")
      get "/configuracoes/segredos"
      expect(response.body).to include("Reiniciando e esperando responder")
      expect(Nokogiri::HTML(response.body).css("form[action$='/trocar'] button[disabled]")).to be_present

      # Sem esperar o SecretRotationSyncJob: a tela aplica o resultado final na hora (uma vez só).
      write_status(op["id"], "done")
      get "/configuracoes/segredos"
      expect(response.body).to include("DB_PASSWORD trocada.")
      expect(response.body).not_to include("ss-reload")
      expect(Secrets.settings(tenant.reload).dig("server", "DB_PASSWORD")).to be_present
      get "/configuracoes/segredos"
      Secrets::ServerRotation.sync!
      expect(AuditEvent.where(action: "secret.rotated").count).to eq(1)

      admin = create(:user, tenant: tenant, role: "admin")
      sign_in(admin)
      post "/configuracoes/segredos/servidor/DB_PASSWORD/trocar"
      expect(response).to have_http_status(:not_found)
      expect(stub).to have_been_requested.once
    end

    it "nome sem troca automática e 409 do supervisor viram aviso, sem operação pendurada" do
      stub_request(:post, rotate_url).to_return(status: 409, body: { error: "Já existe uma atualização, restauração ou troca em andamento." }.to_json)
      sign_in
      post "/configuracoes/segredos/servidor/SECRET_KEY_BASE/trocar"
      expect(flash[:alert]).to eq("Esta variável não tem troca automática.")
      post "/configuracoes/segredos/servidor/DB_PASSWORD/trocar"
      expect(flash[:alert]).to include("em andamento")
      expect(operations).to be_empty
    end
  end

  describe "API" do
    it "POST só do Dono: 202, 422, 503, 409 repassado e 403 para os outros papéis e para chave de integração" do
      stub_request(:post, rotate_url).to_return(status: 202, body: "{}")
      post "/api/v1/system/secrets/MQTT_PASSWORD/rotate", headers: auth_headers(owner)
      expect(response).to have_http_status(:accepted)
      expect(json["data"]).to include("name" => "MQTT_PASSWORD", "state" => "running", "step" => "queued")
      id = json.dig("data", "id")

      get "/api/v1/system/secrets", headers: auth_headers(owner)
      expect(json.dig("meta", "rotation")).to include("id" => id, "name" => "MQTT_PASSWORD", "state" => "running")
      expect(json.dig("meta", "auto_available")).to be(true)
      expect(json["data"].find { _1["name"] == "DB_PASSWORD" }["auto"]).to be(true)
      expect(json["data"].find { _1["name"] == "CF_TUNNEL_TOKEN" }["auto"]).to be(false)

      post "/api/v1/system/secrets/DB_PASSWORD/rotate", headers: auth_headers(owner) # já há uma em andamento
      expect(response).to have_http_status(:conflict)

      write_status(id, "rolled_back", name: "MQTT_PASSWORD")
      Secrets::ServerRotation.sync!
      get "/api/v1/system/secrets", headers: auth_headers(owner)
      expect(json.dig("meta", "rotation")).to include("state" => "rolled_back")

      post "/api/v1/system/secrets/SECRET_KEY_BASE/rotate", headers: auth_headers(owner)
      expect(response).to have_http_status(:unprocessable_content)
      expect(json.dig("error", "code")).to eq("not_auto")

      stub_request(:post, rotate_url).to_return(status: 409, body: { error: "Já existe uma atualização em andamento." }.to_json)
      post "/api/v1/system/secrets/DB_PASSWORD/rotate", headers: auth_headers(owner)
      expect(response).to have_http_status(:conflict)
      expect(json.dig("error", "message")).to include("em andamento")

      with_env("SUPERVISOR_URL" => nil) do
        post "/api/v1/system/secrets/DB_PASSWORD/rotate", headers: auth_headers(owner)
        expect(response).to have_http_status(:service_unavailable)
        get "/api/v1/system/secrets", headers: auth_headers(owner)
        expect(json.dig("meta", "auto_available")).to be(false)
      end

      [ create(:user, tenant: tenant, role: "admin"), create(:user, tenant: tenant, role: "member") ].each do |u|
        post "/api/v1/system/secrets/DB_PASSWORD/rotate", headers: auth_headers(u)
        expect(response).to have_http_status(:forbidden)
      end
      key = within(tenant) { ServiceApiKey.issue(owner, name: "k", scopes: %w[read command write], site_ids: [ site.id ]).last }
      post "/api/v1/system/secrets/DB_PASSWORD/rotate", headers: { "X-Api-Key" => key }
      expect(response).to have_http_status(:forbidden)
      expect(a_request(:post, rotate_url)).to have_been_made.times(2)
    end
  end

  describe "chave de serviço e aplicação do resultado" do
    let!(:old_plain) do
      within(tenant) { ServiceApiKey.issue(owner, name: "HomeKit (Casa)", scopes: %w[read command], site_ids: [ site.id ]).last }
    end
    let(:old_key) { ServiceApiKey.find_by_token(old_plain) }

    def rotate_homekit
      sent = nil
      stub_request(:post, rotate_url).to_return do |r|
        sent = JSON.parse(r.body)
        { status: 202, body: "{}" }
      end
      io = StringIO.new
      allow(Rails).to receive(:logger).and_return(ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(io)))
      old = ActionController::Base.logger
      ActionController::Base.logger = Rails.logger
      with_env("HOMEKIT_BRIDGE_KEY" => old_plain) do
        sign_in
        post "/configuracoes/segredos/servidor/HOMEKIT_BRIDGE_KEY/trocar"
      end
      [ sent, io.string ]
    ensure
      ActionController::Base.logger = old
    end

    it "done: cria a nova com os mesmos locais e permissões, manda direto ao supervisor e só então revoga a antiga" do
      sent, log = rotate_homekit
      new_plain = sent["value"]
      expect(new_plain).to start_with("svc_")
      new_key = ServiceApiKey.find_by_token(new_plain)
      expect(new_key).to have_attributes(scopes: old_key.scopes, site_ids: old_key.site_ids, name: old_key.name, revoked_at: nil)
      expect(old_key.reload.revoked_at).to be_nil # antiga continua até o sucesso
      [ response.body, flash.to_h.to_json, log, operations.to_json ].each { expect(_1).not_to include(new_plain) }

      id = sent["id"]
      write_status(id, "done", name: "HOMEKIT_BRIDGE_KEY")
      2.times { SecretRotationSyncJob.perform_now } # uma vez só
      expect(old_key.reload.revoked_at).to be_present
      expect(new_key.reload.revoked_at).to be_nil
      events = AuditEvent.where(action: "secret.rotated")
      expect(events.count).to eq(1)
      expect(events.first).to have_attributes(user_id: owner.id, details: { "secret" => "env-HOMEKIT_BRIDGE_KEY" })
      expect(AuditEvent.all.to_json).not_to include(new_plain, old_plain)
      expect(tenant.reload.settings.dig("secrets", "server", "HOMEKIT_BRIDGE_KEY")).to eq(Time.zone.today.iso8601)
      expect(operations[id]).to include("result" => "done")
    end

    it "rolled_back: revoga a nova, mantém a antiga e não grava data" do
      sent, = rotate_homekit
      write_status(sent["id"], "rolled_back", name: "HOMEKIT_BRIDGE_KEY")
      Secrets::ServerRotation.sync!
      expect(ServiceApiKey.find_by(token_digest: ServiceApiKey.digest(sent["value"])).revoked_at).to be_present
      expect(old_key.reload.revoked_at).to be_nil
      expect(tenant.reload.settings.dig("secrets", "server", "HOMEKIT_BRIDGE_KEY")).to be_nil
      expect(AuditEvent.where(action: "secret.rotated")).to be_empty
    end

    it "supervisor fora do ar: revoga a nova na hora" do
      stub_request(:post, rotate_url).to_raise(Errno::ECONNREFUSED)
      with_env("HOMEKIT_BRIDGE_KEY" => old_plain) do
        sign_in
        post "/configuracoes/segredos/servidor/HOMEKIT_BRIDGE_KEY/trocar"
      end
      expect(flash[:alert]).to include("fora do ar")
      expect(ServiceApiKey.active.count).to eq(1)
      expect(operations).to be_empty
    end
  end

  it "done grava a data (situação ok, some da Saúde) e pedido que nunca começou vira falha em 30 minutos" do
    stub_request(:post, rotate_url).to_return(status: 202, body: "{}")
    op = Secrets::ServerRotation.start!(tenant, "DB_PASSWORD", user: owner)
    expect(Secrets.find(tenant, "env-DB_PASSWORD").status).to eq("undated")
    write_status(op["id"], "done")
    Secrets::ServerRotation.sync!
    expect(Secrets.find(tenant.reload, "env-DB_PASSWORD").status).to eq("ok")

    FileUtils.rm_f(status_file)
    op2 = Secrets::ServerRotation.start!(tenant.reload, "MQTT_PASSWORD", user: owner)
    Secrets::ServerRotation.sync!
    expect(operations[op2["id"]]["result"]).to be_nil
    travel_to(31.minutes.from_now) { Secrets::ServerRotation.sync! }
    expect(operations[op2["id"]]).to include("result" => "failed", "step" => "start")
    expect(AuditEvent.where(action: "secret.rotated").count).to eq(1)
  end

  it "pedido novo aplica antes o done que o job ainda não leu (não perde a data nem revoga a chave ativa)" do
    stub_request(:post, rotate_url).to_return(status: 202, body: "{}")
    op = Secrets::ServerRotation.start!(tenant, "DB_PASSWORD", user: owner)
    write_status(op["id"], "done")
    Secrets::ServerRotation.start!(tenant.reload, "MQTT_PASSWORD", user: owner)
    expect(operations[op["id"]]).to include("result" => "done")
    expect(Secrets.find(tenant.reload, "env-DB_PASSWORD").status).to eq("ok")
    expect(AuditEvent.where(action: "secret.rotated").count).to eq(1)
  end
end
