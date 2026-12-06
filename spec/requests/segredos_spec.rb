require "rails_helper"

# Cofre de segredos (issues#146; docs/segredos.md): Configurações → Segredos, GET /api/v1/system/secrets, troca
# guiada com teste só de leitura e a varredura de vazamento (nenhum valor na tela, API, log, flash, AuditEvent,
# exportação ou resumo do integrador).
RSpec.describe "Segredos" do
  let(:owner) { create(:user, role: "owner") }
  let(:tenant) { owner.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let(:secret) { "SenhaDvrSecreta#{'9' * 8}" } # conhecido, para a varredura
  let(:ai_key) { "sk-ant-chave-antiga-#{'7' * 12}" }
  let(:new_key) { "sk-ant-chave-nova-#{'5' * 12}" }

  def sign_in(u = owner) = post("/entrar", params: { email: u.email, password: "12345678" })

  def dvr!(credential: secret, username: "admin", name: "DVR")
    within(tenant) do
      d = create(:device, site: site, name: name, driver: "go2rtc", manufacturer: "Hikvision",
                          address: { "host" => "10.0.0.50", "username" => username }, credential: credential)
      create(:point, device: d, site: site, name: "Portão", capability: "stream", address: { "path" => "/Streaming/Channels/102" })
      d
    end
  end

  def log_of
    io = StringIO.new
    logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(io))
    allow(Rails).to receive(:logger).and_return(logger)
    old = ActionController::Base.logger
    ActionController::Base.logger = logger
    yield
    io.string
  ensure
    ActionController::Base.logger = old
  end

  describe "quem acessa" do
    it "só o dono vê a tela, o menu e a API; administrador e membro recebem a resposta da Fila" do
      admin = create(:user, tenant: tenant, role: "admin")
      member = create(:user, tenant: tenant, role: "member")

      sign_in
      get "/configuracoes/segredos"
      expect(response).to have_http_status(:ok)
      get "/configuracoes/conta"
      expect(response.body).to include("/configuracoes/segredos")

      [ admin, member ].each do |u|
        sign_in(u)
        get "/configuracoes/segredos"
        expect(response).to have_http_status(:not_found)
        get "/configuracoes/fila"
        expect(response).to have_http_status(:not_found) # a mesma resposta da Fila
        get "/configuracoes/conta"
        expect(response.body).not_to include("/configuracoes/segredos")
        get "/api/v1/system/secrets", headers: auth_headers(u)
        expect(response).to have_http_status(:forbidden)
        expect(json.dig("error", "code")).to eq("forbidden")
      end

      key = within(tenant) { ServiceApiKey.issue(owner, name: "k", scopes: %w[read command write], site_ids: [ site.id ]).last }
      get "/api/v1/system/secrets", headers: { "X-Api-Key" => key }
      expect(response.status).to be_in([ 401, 403 ])
    end
  end

  describe "inventário" do
    let!(:dvr) { dvr! }
    let!(:camera) { dvr!(credential: "12345", name: "Câmera velha") } # admin/12345 = padrão de fábrica
    let!(:tuya) { within(tenant) { create(:device, site: site, name: "Tomada", driver: "tuya_local", external_id: "bf01", address: { "host" => "127.0.0.1" }, credential: "0123456789abcdef") } }
    let!(:sem_teste) { within(tenant) { create(:device, site: site, name: "Shelly", driver: "shelly", credential: "senha-do-shelly-123") } }
    let!(:ai) { within(tenant) { AiAccount.create!(provider: "anthropic", api_key: ai_key) } }
    let(:reconf_driver) { Integrations.drivers.find { |d| Integrations.for_driver(d)&.reconfigurable? } }
    let(:fixed_driver) { Integrations.drivers.find { |d| !Integrations.for_driver(d)&.reconfigurable? } }

    before do
      within(tenant) do
        Integration.create!(site: site, name: "Conta Tuya", driver: reconf_driver, credentials: "cookie-da-conta-#{'1' * 10}")
        Integration.create!(site: site, name: "Sistema", driver: fixed_driver) if fixed_driver
        a = Automation.create!(site: site, name: "Avisar vendas")
        a.publish!({ "triggers" => [ { "type" => "manual" } ],
                     "actions" => [ { "type" => "http", "method" => "POST", "url" => "https://vendas.exemplo.com/h", "secret" => "tok-http-#{'3' * 10}" } ] })
        a.regenerate_webhook_token!
      end
    end

    it "lista uma linha por segredo com origem, dono, idade, situação e ação, sem valor" do
      sign_in
      get "/configuracoes/segredos"
      body = response.body
      expect(body).to include("Senha da câmera/DVR", "DVR · Casa", "Câmera velha · Casa", "Padrão de fábrica", "Chave local (Tuya)", "Tomada · Casa",
                              "Credencial da conta", "Conta Tuya", "Chave de API", "Anthropic", "Segredo da ação HTTP 1",
                              "Token do webhook", "Avisar vendas", "DB_PASSWORD", "SECRET_KEY_BASE", "Não trocar à mão")
      # Troca guiada só nos que têm teste de leitura; o resto vai à página do aparelho, ao Reconfigurar ou ao editor.
      expect(body).to include("/configuracoes/segredos/device-#{tuya.id}/trocar", "/configuracoes/segredos/device-#{dvr.id}/trocar",
                              "/configuracoes/segredos/ai-anthropic/trocar", "/dispositivos/#{sem_teste.id}")
      expect(body).not_to include("/configuracoes/segredos/device-#{sem_teste.id}/trocar")
      expect(body).to include("/integracoes/") # Reconfigurar
      expect(body).to include("…#{ai_key[-4..]}") # só o final, com 12+ caracteres
      expect(body).to include("…cdef") # local_key com 16 caracteres: só o final

      get "/api/v1/system/secrets", headers: auth_headers(owner)
      expect(response).to have_http_status(:ok)
      row = data.find { |e| e["key"] == "device-#{dvr.id}" }
      expect(row).to include("name" => "Senha da câmera/DVR", "source" => "device", "owner" => "DVR · Casa", "status" => "ok", "guided" => true)
      expect(data.find { |e| e["key"] == "device-#{camera.id}" }).to include("status" => "factory")
      expect(row.keys).to include("age_days", "rotated_at", "status_label")
      expect(data.map { _1["source"] }.uniq).to include("device", "integration", "ai", "http", "webhook", "server")
      expect(json["meta"]).to include("max_age_days" => 365, "expiring_days" => 30)
    end

    it "nenhum valor aparece na tela, na API, no log, no flash, no AuditEvent, na exportação nem no resumo do integrador" do
      values = [ secret, ai_key, "0123456789abcdef", "senha-do-shelly-123", "tok-http-#{'3' * 10}", "cookie-da-conta-#{'1' * 10}",
                 within(tenant) { Automation.first.webhook_token } ]
      sign_in
      log = log_of do
        get "/configuracoes/segredos"
        values.each { |v| expect(response.body).not_to include(v) }
        get "/api/v1/system/secrets", headers: auth_headers(owner)
        values.each { |v| expect(response.body).not_to include(v) }

        # Troca com teste que falha (DVR responde 401 trazendo a senha tentada): erro saneado, valor antigo mantido.
        stub_request(:get, "http://10.0.0.50/ISAPI/System/deviceInfo").to_return(status: 401, body: "senha #{new_key} recusada")
        post "/configuracoes/segredos/device-#{dvr.id}/trocar", params: { secret: { value: new_key } }
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).not_to include(new_key)
        expect(response.body).to include("O teste com o valor novo falhou")
        expect(dvr.reload.credential).to eq(secret)

        # IA: o provedor devolve a chave na mensagem; o erro sai com [filtrado].
        stub_request(:post, "https://api.anthropic.com/v1/messages").to_return(
          status: 401, headers: { "Content-Type" => "application/json" },
          body: { type: "error", error: { type: "authentication_error", message: "invalid x-api-key #{new_key}" } }.to_json
        )
        post "/configuracoes/segredos/ai-anthropic/trocar", params: { secret: { value: new_key } }
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).not_to include(new_key)
        expect(ai.reload.api_key).to eq(ai_key)

        # Passou: grava, flash sem valor.
        stub_request(:get, "http://10.0.0.50/ISAPI/System/deviceInfo").to_return(status: 200, body: "<DeviceInfo/>")
        post "/configuracoes/segredos/device-#{dvr.id}/trocar", params: { secret: { value: new_key } }
        expect(response).to redirect_to("/configuracoes/segredos")
        expect(flash[:notice]).to include("DVR")
        expect(flash.to_h.to_s).not_to include(new_key)
      end
      (values + [ new_key ]).each { |v| expect(log.lines.grep(/#{Regexp.escape(v)}/)).to eq([]) }

      events = AuditEvent.where(tenant_id: tenant.id).to_a
      expect(events.map(&:action)).to include("secret.rotated")
      (values + [ new_key ]).each { |v| expect(events.to_json).not_to include(v) }
      export = Accounts::ExportData.call(tenant, owner).to_json
      (values + [ new_key ]).each { |v| expect(export).not_to include(v) }
      report = Integrator::Report.build.to_json
      (values + [ new_key ]).each { |v| expect(report).not_to include(v) }
      expect(report).not_to include("DB_PASSWORD", "Senha da câmera")
      expect(Integrator::Report.build.dig("health", "secrets").keys).to contain_exactly("status", "problems")
    end
  end

  describe "troca guiada" do
    it "Tuya: lê o estado com a chave nova e só então grava, com o AuditEvent sem valor" do
      fake = FakeTuyaDevice.new(version: "3.3")
      device = within(tenant) do
        create(:device, site: site, name: "Tomada", driver: "tuya_local", external_id: "bf01",
                        address: { "host" => "127.0.0.1", "port" => fake.port, "version" => "3.3" }, credential: "chave-antiga-0000")
      end
      sign_in
      get "/configuracoes/segredos/device-#{device.id}/trocar"
      expect(response.body).to include("Smart Life", 'type="password"', 'autocomplete="off"', "Testar e gravar")
      expect(response.body).not_to include("chave-antiga-0000")

      post "/configuracoes/segredos/device-#{device.id}/trocar", params: { secret: { value: FakeTuyaDevice::KEY } }
      expect(response).to redirect_to("/configuracoes/segredos")
      expect(device.reload.credential).to eq(FakeTuyaDevice::KEY)
      expect(device.secret_rotated_at).to be_present
      ev = AuditEvent.find_by!(action: "secret.rotated")
      expect(ev).to have_attributes(user_id: owner.id, auditable_type: "Device", auditable_id: device.id)
      expect(ev.details).to eq("secret" => "device-#{device.id}")
      cmds = Array.new(fake.received.size) { fake.received.pop }
      expect(cmds).not_to include(Tuya::Protocol::CONTROL, Tuya::Protocol::CONTROL_NEW) # nenhum comando: só o pedido de estado
    ensure
      fake&.stop
    end

    it "Xiaomi: uma leitura miIO só, sem nova tentativa; falhou, o token antigo fica" do
      fake = FakeMiioDevice.new
      device = within(tenant) do
        create(:device, site: site, name: "Robô", driver: "xiaomi_miot", address: { "host" => "127.0.0.1", "port" => fake.port }, credential: "1" * 32)
      end
      sign_in
      post "/configuracoes/segredos/device-#{device.id}/trocar", params: { secret: { value: FakeMiioDevice::TOKEN } }
      expect(response).to redirect_to("/configuracoes/segredos")
      expect(device.reload.credential).to eq(FakeMiioDevice::TOKEN)
      expect(fake.calls.map { _1["method"] }).to eq([ "miIO.info" ])

      fake.silent = true
      post "/configuracoes/segredos/device-#{device.id}/trocar", params: { secret: { value: "2" * 32 } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(device.reload.credential).to eq(FakeMiioDevice::TOKEN)
    ensure
      fake&.stop
    end

    it "DVR: um pedido só (sem repetir com senha errada) e sem troca guiada quando não há leitura de teste" do
      dvr = dvr!(credential: "senha-antiga-dvr-1")
      stub = stub_request(:get, "http://10.0.0.50/ISAPI/System/deviceInfo").to_return(status: 401, body: "")
      sign_in
      post "/configuracoes/segredos/device-#{dvr.id}/trocar", params: { secret: { value: "senha-nova-dvr-22" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(stub).to have_been_requested.once
      expect(dvr.reload.credential).to eq("senha-antiga-dvr-1")

      sem = within(tenant) { create(:device, site: site, name: "Shelly", driver: "shelly", credential: "x" * 12) }
      get "/configuracoes/segredos/device-#{sem.id}/trocar"
      expect(response).to have_http_status(:not_found)
    end

    it "IA: o teste da tela de IA com a chave nova, sem gravar antes" do
      ai = within(tenant) { AiAccount.create!(provider: "anthropic", api_key: ai_key) }
      sign_in
      get "/configuracoes/segredos/ai-anthropic/trocar"
      expect(response.body).to include("Anthropic")
      stub_request(:post, "https://api.anthropic.com/v1/messages").with(headers: { "x-api-key" => new_key }).to_return(
        headers: { "Content-Type" => "application/json" },
        body: { id: "m", type: "message", role: "assistant", model: "claude-sonnet-5-5", stop_reason: "end_turn",
                content: [ { type: "text", text: "OK" } ], usage: { input_tokens: 1, output_tokens: 1 } }.to_json
      )
      post "/configuracoes/segredos/ai-anthropic/trocar", params: { secret: { value: new_key } }
      expect(response).to redirect_to("/configuracoes/segredos")
      expect(ai.reload.api_key).to eq(new_key)
      expect(ai.secret_rotated_at).to be_present

      post "/configuracoes/segredos/ai-anthropic/trocar", params: { secret: { value: "" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Informe o valor novo.")
    end
  end

  describe "servidor e prazo" do
    it "marca a troca de uma variável do .env (sem escrever nele) e ajusta o prazo" do
      sign_in
      post "/configuracoes/segredos/servidor/DB_PASSWORD", params: { secret: { changed_on: "2026-01-10" } }
      expect(response).to redirect_to("/configuracoes/segredos#servidor")
      expect(tenant.reload.settings.dig("secrets", "server", "DB_PASSWORD")).to eq("2026-01-10")
      expect(AuditEvent.find_by!(action: "secret.marked").details).to eq("secret" => "env-DB_PASSWORD")

      post "/configuracoes/segredos/servidor/DB_PASSWORD", params: { secret: { changed_on: (Time.zone.today + 1).iso8601 } }
      expect(flash[:alert]).to eq("Informe uma data até hoje.")
      post "/configuracoes/segredos/servidor/NAO_EXISTE", params: { secret: { changed_on: "2026-01-10" } }
      expect(flash[:alert]).to eq("Variável desconhecida.")

      patch "/configuracoes/segredos", params: { secrets: { max_age_days: "90" } }
      expect(Secrets.max_age_days(tenant.reload)).to eq(90)
      patch "/configuracoes/segredos", params: { secrets: { max_age_days: "5" } }
      expect(flash[:alert]).to include("30 a 3650")
    end

    it "estado vazio sem segredo de aparelho, integração ou IA" do
      sign_in
      get "/configuracoes/segredos"
      expect(response.body).to include("Nenhum segredo de aparelho, conta ou IA", "DB_PASSWORD")
    end
  end
end
