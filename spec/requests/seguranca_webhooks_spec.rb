require "rails_helper"

# Revisão de segurança, parte 3 (docs/seguranca.md, itens 3.4 e 3.5): o que chega sem sessão de fora
# para dentro. Webhook das automações, webhooks dos mensageiros (Telegram, WhatsApp Cloud API, ntfy,
# gateway HTTP, estação Ecowitt) e a resposta do botão do push. Cada `it` é um item W1…W7.
# Nenhuma mensagem real sai: o Telegram é WebMock.
RSpec.describe "Segurança: webhooks" do
  let(:owner) { create(:user) }
  let(:tenant) { owner.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let!(:luz) { within(tenant) { create(:point, site: site, device: create(:device, site: site, driver: "virtual"), name: "Luz", value: false, writable: true) } }
  let!(:portao) { within(tenant) { create(:point, site: site, device: luz.device, name: "Portão", value: false, writable: true, risk: "critical") } }

  def automation(enabled: true)
    within(tenant) do
      Automation.create!(site: site, name: "Hook #{SecureRandom.hex(3)}").tap do |a|
        a.publish!({ "triggers" => [ { "type" => "webhook" } ], "actions" => [ { "type" => "command", "point" => luz.key, "command" => "on" } ] })
        a.update!(enabled: enabled)
        a.regenerate_webhook_token!
      end
    end
  end

  def notification(user: owner, actions: [ { "id" => "abrir", "title" => "Abrir", "point_id" => luz.id, "command" => "on" } ])
    within(tenant) { Notification.create!(kind: "aviso", title: "Alguém no portão", user: user, data: { "actions" => actions }) }
  end

  describe "webhook das automações" do
    it "W1 token forte e 404 igual para token inexistente e automação desligada" do
      on = automation
      off = automation(enabled: false)
      expect(on.webhook_token.size).to be >= 32

      bodies = [ "nao-existe-#{'x' * 30}", off.webhook_token, on.webhook_token.chop ].map do |tk|
        post "/api/v1/hooks/automations/#{tk}", params: { a: 1 }, as: :json
        expect(response).to have_http_status(:not_found)
        response.body
      end
      expect(bodies.uniq.size).to eq(1)
      expect(within(tenant) { AutomationRun.count }).to eq(0)
    end

    it "W2 corpo acima de 10 KB recusado, inclusive em chunked (sem Content-Length)" do
      a = automation
      post "/api/v1/hooks/automations/#{a.webhook_token}", params: { x: "a" * 11_000 }.to_json, headers: { "CONTENT_TYPE" => "application/json" }
      expect(response).to have_http_status(:content_too_large)
      post "/api/v1/hooks/automations/#{a.webhook_token}", params: { x: "a" * 11_000 }.to_json,
                                                          headers: { "CONTENT_TYPE" => "application/json", "Transfer-Encoding" => "chunked" }
      expect(response).to have_http_status(:content_too_large) # o Rails mede o corpo lido quando é chunked
      expect(within(tenant) { AutomationRun.count }).to eq(0)
    end

    it "W3 o corpo só vira trigger.data: não troca instalação, local, ponto nem papel" do
      other = create(:user)
      a = automation
      post "/api/v1/hooks/automations/#{a.webhook_token}",
           params: { tenant_id: other.tenant_id, site_id: SecureRandom.uuid, point: portao.id, type: "manual", user_id: other.id, role: "owner", skip_conditions: true }, as: :json
      expect(response).to have_http_status(:accepted)
      run = within(tenant) { AutomationRun.find(json.dig("data", "run_id")) }
      expect(run.tenant_id).to eq(tenant.id)
      expect(run.automation_id).to eq(a.id)
      trigger = run.trigger
      expect(trigger).to include("type" => "webhook")
      expect(trigger).not_to include("skip_conditions", "user_id", "role")
      expect(trigger["data"]).to include("role" => "owner", "point" => portao.id) # só dado, dentro de trigger.data
      expect(within(tenant) { portao.reload.value }).to be(false)
    end

    it "W4 rate_limit por token" do
      a = automation
      memory = ActiveSupport::Cache::MemoryStore.new
      store = Api::V1::AutomationHooksController.cache_store
      allow(store).to receive(:increment) { |key, amount = 1, **opts| memory.increment(key, amount, **opts) }
      statuses = Array.new(61) do
        post "/api/v1/hooks/automations/#{a.webhook_token}", params: {}, as: :json
        response.status
      end
      expect(statuses.first(60).uniq).to eq([ 202 ])
      expect(statuses.last).to eq(429)
    end
  end

  describe "webhooks dos mensageiros" do
    def integration(driver, settings: {}, secrets: {})
      within(tenant) do
        Integration.create!(site: site, driver: driver, name: "Teste #{driver}", settings: settings).tap { |i| i.merge_secrets!(secrets) if secrets.any? }
      end
    end

    it "W5 Telegram só com o cabeçalho secreto do setWebhook; sem segredo configurado, recusa" do
      stub_request(:post, %r{\Ahttps://api\.telegram\.org/}).to_return(body: { ok: true, result: true }.to_json)
      n = notification
      i = integration("telegram", settings: { "chat_id" => "42", "webhook" => true, "user_id" => owner.id }, secrets: { "token" => "1:abc", "webhook_secret" => "s" * 48 })
      update = { callback_query: { id: "q", data: "#{n.id}:0", message: { message_id: 1, chat: { id: 42 } } } }.to_json
      [ {}, { "X-Telegram-Bot-Api-Secret-Token" => "errado" }, { "X-Telegram-Bot-Api-Secret-Token" => "s" * 47 } ].each do |h|
        post "/mensageiros/#{i.id}", params: update, headers: h.merge("CONTENT_TYPE" => "application/json")
        expect(response).to have_http_status(:forbidden)
      end
      expect(within(tenant) { n.reload.responded_at }).to be_nil

      bare = integration("telegram", settings: { "chat_id" => "42" })
      post "/mensageiros/#{bare.id}", params: update, headers: { "X-Telegram-Bot-Api-Secret-Token" => "", "CONTENT_TYPE" => "application/json" }
      expect(response).to have_http_status(:forbidden)

      post "/mensageiros/#{i.id}", params: update, headers: { "X-Telegram-Bot-Api-Secret-Token" => "s" * 48, "CONTENT_TYPE" => "application/json" }
      expect(response).to have_http_status(:ok)
      expect(within(tenant) { n.reload.responded_at }).to be_present
    end

    it "W6 WhatsApp pela assinatura do app (POST) e pelo verify token (GET); ntfy pelo segredo; gateway HTTP não recebe" do
      n = notification
      wa = integration("whatsapp", settings: { "to" => "5585999990000" }, secrets: { "app_secret" => "APPSEC", "verify_token" => "VT-123" })
      body = { entry: [ { changes: [ { value: { messages: [ { from: "5585999990000", interactive: { button_reply: { id: "#{n.id}:0" } } } ] } } ] } ] }.to_json
      post "/mensageiros/#{wa.id}", params: body, headers: { "CONTENT_TYPE" => "application/json" }
      expect(response).to have_http_status(:forbidden)
      post "/mensageiros/#{wa.id}", params: body, headers: { "X-Hub-Signature-256" => "sha256=#{OpenSSL::HMAC.hexdigest('SHA256', 'outro', body)}", "CONTENT_TYPE" => "application/json" }
      expect(response).to have_http_status(:forbidden)
      expect(within(tenant) { n.reload.responded_at }).to be_nil
      get "/mensageiros/#{wa.id}", params: { "hub.mode" => "subscribe", "hub.verify_token" => "errado", "hub.challenge" => "c" }
      expect(response).to have_http_status(:forbidden)
      get "/mensageiros/#{wa.id}", params: { "hub.mode" => "subscribe", "hub.verify_token" => "VT-123", "hub.challenge" => "c" }
      expect([ response.status, response.body ]).to eq([ 200, "c" ])
      post "/mensageiros/#{wa.id}", params: body, headers: { "X-Hub-Signature-256" => "sha256=#{OpenSSL::HMAC.hexdigest('SHA256', 'APPSEC', body)}", "CONTENT_TYPE" => "application/json" }
      expect(response).to have_http_status(:ok)
      expect(within(tenant) { n.reload.responded_at }).to be_present

      nowa = integration("whatsapp", settings: { "to" => "5585999990000" })
      post "/mensageiros/#{nowa.id}", params: body, headers: { "X-Hub-Signature-256" => "sha256=#{OpenSSL::HMAC.hexdigest('SHA256', '', body)}", "CONTENT_TYPE" => "application/json" }
      expect(response).to have_http_status(:forbidden) # sem app_secret, nenhuma assinatura vale

      n2 = notification
      ntfy = integration("ntfy", secrets: { "webhook_secret" => "N" * 32 })
      post "/mensageiros/#{ntfy.id}", params: "#{n2.id}:0", headers: { "X-MA-Token" => "errado" }
      expect(response).to have_http_status(:forbidden)
      post "/mensageiros/#{integration('ntfy').id}", params: "#{n2.id}:0", headers: { "X-MA-Token" => "" }
      expect(response).to have_http_status(:forbidden)
      expect(within(tenant) { n2.reload.responded_at }).to be_nil

      gw = integration("http_messenger")
      post "/mensageiros/#{gw.id}", params: "#{n2.id}:0"
      expect(response).to have_http_status(:not_found)
      post "/mensageiros/#{SecureRandom.uuid}", params: "x"
      expect(response).to have_http_status(:not_found)
    end

    it "W6 estação Ecowitt: depois da primeira chave, outra chave é recusada" do
      i = integration("ecowitt", settings: { "passkey" => "A" * 32 })
      post "/mensageiros/#{i.id}", params: { PASSKEY: "B" * 32, stationtype: "GW1000", tempf: "77" }
      expect(response).to have_http_status(:forbidden)
      post "/mensageiros/#{i.id}", params: { stationtype: "GW1000" }
      expect(response).to have_http_status(:bad_request)
    end
  end

  describe "resposta do botão do push" do
    it "W7 token assinado por notificação e pessoa, uma resposta só (inclusive em paralelo)" do
      n = notification
      other = create(:user, tenant: tenant, role: "member")
      post "/push/resposta", params: { token: "forjado", action_id: "abrir" }
      expect(response).to have_http_status(:not_found)
      post "/push/resposta", params: { token: n.action_token(other), action_id: "abrir" }
      expect(response).to have_http_status(:not_found) # aviso de outra pessoa
      n2 = notification
      post "/push/resposta", params: { token: n2.action_token(owner), action_id: "abrir" }.merge(id: n.id)
      expect(within(tenant) { n.reload.responded_at }).to be_nil # o token diz o aviso, não o corpo

      token = n.action_token(owner)
      travel Notification::TOKEN_TTL + 1.minute do
        post "/push/resposta", params: { token: token, action_id: "abrir" }
        expect(response).to have_http_status(:not_found) # vencido
      end

      # Corrida: dois toques ao mesmo tempo, o segundo acha o aviso ainda sem resposta.
      results = []
      allow_any_instance_of(Notification).to receive(:run_command).and_wrap_original do |m, *args| # rubocop:disable RSpec/AnyInstance
        results << :comando
        m.call(*args)
      end
      stale = within(tenant) { Notification.find(n.id) }
      post "/push/resposta", params: { token: token, action_id: "abrir" }
      expect(response).to have_http_status(:no_content)
      expect(within(tenant) { stale.respond!("abrir", owner) }).to be(false) # cópia velha não responde de novo
      post "/push/resposta", params: { token: token, action_id: "abrir" }
      expect(response).to have_http_status(:conflict)
      expect(results).to eq([ :comando ])
    end
  end
end
