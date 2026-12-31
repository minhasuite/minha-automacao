require "rails_helper"

# Botões de comando do aviso (minha-automacao-app#40): confirm/confirm_title pelo risco do ponto, o botão escondido de
# quem não pode comandar o ponto e o 403 sem gravar a resposta. Só aparelho virtual; nada comanda portão de verdade.
RSpec.describe "Botões de comando do aviso" do
  let(:owner) { create(:user, name: "Dona") }
  let(:tenant) { owner.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let(:device) { within(tenant) { create(:device, site: site, name: "Teste Virtual", driver: "virtual") } }
  let!(:lamp) { within(tenant) { create(:point, device: device, site: site, key: "sala.luz", name: "Luz", capability: "onoff", writable: true, value: false) } }
  let!(:gate) { within(tenant) { create(:point, device: device, site: site, key: "garagem.portao", name: "Portão", capability: "onoff", writable: true, value: false, risk: "critical") } }
  let!(:valve) do
    within(tenant) { create(:point, device: device, site: site, key: "jardim.valvula", name: "Válvula", capability: "onoff", writable: true, value: false, confirm: "Abrir a válvula do jardim?") }
  end

  def sign_in(u) = post("/entrar", params: { email: u.email, password: "12345678" })
  def json = response.parsed_body
  def data = json["data"]

  def member(role)
    user = create(:user, tenant: tenant, role: "member", name: "Visita #{role}")
    within(tenant) { create(:site_membership, site: site, user: user, role: role) }
    user
  end

  def aviso(user = nil, title: "Alguém no portão")
    within(tenant) do
      Notification.create!(kind: "aviso", title: title, user: user,
                           data: { "site_id" => site.id, "evaluate" => true,
                                   "actions" => [ { "id" => "abrir", "title" => "Abrir", "point_id" => gate.id, "command" => "on" },
                                                  { "id" => "luz", "title" => "Acender", "point_id" => lamp.id, "command" => "on" },
                                                  { "id" => "nada", "title" => "Agora não" } ] })
    end
  end

  describe "API: confirm, confirm_title e o filtro por papel" do
    it "o dono vê todos; o de ponto crítico pede confirmação, o normal, o sem ponto e o ma-ia-* não" do
      n = aviso
      get "/api/v1/notifications", headers: auth_headers(owner)
      item = data.find { |x| x["id"] == n.id }
      by = item["actions"].index_by { |a| a["id"] }
      expect(by.keys).to eq(%w[ma-ia-ok ma-ia-falso abrir luz nada])
      expect(by["abrir"]).to eq("id" => "abrir", "title" => "Abrir", "confirm" => "Acionar Portão?", "confirm_title" => "Crítico")
      expect(by["luz"].values_at("confirm", "confirm_title")).to eq([ nil, nil ])
      expect(by["nada"].values_at("confirm", "confirm_title")).to eq([ nil, nil ])
      expect(by["ma-ia-ok"].values_at("confirm", "confirm_title")).to eq([ nil, nil ])
    end

    it "o texto próprio do ponto (point.confirm) vale, também em ponto normal" do
      n = within(tenant) do
        Notification.create!(kind: "aviso", title: "Jardim seco",
                             data: { "site_id" => site.id, "actions" => [ { "id" => "regar", "title" => "Regar", "point_id" => valve.id, "command" => "on" } ] })
      end
      get "/api/v1/notifications", headers: auth_headers(owner)
      item = data.find { |x| x["id"] == n.id }
      expect(item["actions"].sole).to include("confirm" => "Abrir a válvula do jardim?", "confirm_title" => "Normal")
    end

    it "leitor não vê nenhum botão de comando; convidado vê a luz e não o portão crítico; morador vê todos" do
      { "viewer" => %w[ma-ia-ok ma-ia-falso nada], "guest" => %w[ma-ia-ok ma-ia-falso luz nada],
        "resident" => %w[ma-ia-ok ma-ia-falso abrir luz nada] }.each do |role, ids|
        user = member(role)
        n = aviso(user)
        get "/api/v1/notifications", headers: auth_headers(user)
        expect(data.find { |x| x["id"] == n.id }["actions"].pluck("id")).to eq(ids), role
      end
    end

    it "os pontos da página saem numa consulta só" do
      3.times { |i| aviso(title: "Aviso #{i}") }
      queries = []
      cb = ->(*, payload) { queries << payload[:sql] if payload[:sql].match?(/FROM "points"/) }
      ActiveSupport::Notifications.subscribed(cb, "sql.active_record") { get "/api/v1/notifications", headers: auth_headers(owner) }
      expect(response).to have_http_status(:ok)
      expect(queries.size).to eq(1)
    end
  end

  describe "responder sem permissão" do
    it "403 forbidden com papel baixo, nada gravado nem disparado, e o aviso segue respondível" do
      guest = member("guest")
      g = aviso(guest)
      expect(Automations::Triggers).not_to receive(:event)
      post "/api/v1/notifications/#{g.id}/respond", params: { action_id: "abrir" }, headers: auth_headers(guest)
      expect(response).to have_http_status(:forbidden)
      expect(json.dig("error", "code")).to eq("forbidden")
      expect(within(tenant) { [ Command.count, g.reload.responded_at, g.response ] }).to eq([ 0, nil, nil ])
      expect(g.actionable?).to be true
    end

    it "com o papel certo (dono): 200 e o comando sai no aparelho virtual" do
      n = aviso
      post "/api/v1/notifications/#{n.id}/respond", params: { action_id: "abrir" }, headers: auth_headers(owner)
      expect(response).to have_http_status(:ok)
      expect(data).to include("response_title" => "Abrir", "responded_by" => "Dona")
      expect(data["actions"].pluck("id")).to eq(%w[ma-ia-ok ma-ia-falso])
      expect(within(tenant) { [ Command.count, gate.reload.value ] }).to eq([ 1, true ])
    end

    it "depois do 403, quem pode responde com 200; o 409 seguinte traz o aviso relido com quem respondeu" do
      guest = member("guest")
      n = aviso(guest)
      post "/api/v1/notifications/#{n.id}/respond", params: { action_id: "abrir" }, headers: auth_headers(guest)
      expect(response).to have_http_status(:forbidden)

      # O papel sobe para morador: agora pode (o portão é crítico).
      within(tenant) { SiteMembership.find_by!(site: site, user: guest).update!(role: "resident") }
      post "/api/v1/notifications/#{n.id}/respond", params: { action_id: "abrir" }, headers: auth_headers(guest)
      expect(response).to have_http_status(:ok)

      post "/api/v1/notifications/#{n.id}/respond", params: { action_id: "nada" }, headers: auth_headers(guest)
      expect(response).to have_http_status(:conflict)
      expect(json.dig("error", "details", "notification")).to include("response_title" => "Abrir", "responded_by" => guest.name)
    end

    it "pelo push (POST /push/resposta) também não grava: 403" do
      guest = member("guest")
      n = aviso(guest)
      post "/push/resposta", params: { token: n.action_token(guest), action_id: "abrir" }
      expect(response).to have_http_status(:forbidden)
      expect(within(tenant) { n.reload.responded_at }).to be_nil
    end
  end

  describe "web" do
    it "a central esconde o botão de comando do convidado e põe a confirmação no do dono" do
      guest = member("guest")
      aviso(guest, title: "Do convidado")
      sign_in(guest)
      get "/notificacoes"
      html = Nokogiri::HTML(response.body)
      ids = html.css("input[name=action_id]").map { _1["value"] }
      expect(ids).to include("nada", "luz")
      expect(ids).not_to include("abrir")
      delete "/sair"

      aviso(title: "Da casa")
      sign_in(owner)
      get "/notificacoes"
      html = Nokogiri::HTML(response.body)
      form = html.css("form").find { |f| f.at_css("input[name=action_id][value=abrir]") }
      expect(form["data-turbo-confirm"]).to eq("Acionar Portão?")
      expect(form["data-turbo-confirm-title"]).to eq("Crítico")
      sem = html.css("form").find { |f| f.at_css("input[name=action_id][value=nada]") }
      expect(sem["data-turbo-confirm"]).to be_nil
    end

    it "responder sem permissão mostra o alerta e não grava" do
      guest = member("guest")
      n = aviso(guest)
      sign_in(guest)
      patch "/notificacoes/#{n.id}/responder", params: { action_id: "abrir" }
      expect(response).to have_http_status(:redirect)
      expect(flash[:alert]).to eq("Seu papel neste local não permite isso.")
      expect(within(tenant) { n.reload.responded_at }).to be_nil
    end
  end

  # Telegram, WhatsApp e ntfy respondem pelo Messenger.respond: o 403 vira :forbidden, sem 500 no webhook.
  describe "pelos mensageiros" do
    let(:guest) { member("guest") }
    let(:tg_api) { "https://api.telegram.org/bot123:SEGREDO" }

    before { allow(SafeHttp).to receive(:lookup).and_return([ "93.184.216.34" ]) }

    def messenger(driver, settings, credentials)
      within(tenant) do
        site.integrations.create!(driver: driver, name: driver, status: "ok", poll_s: 0, settings: settings.merge("user_id" => guest.id),
                                  credentials: credentials.to_json)
      end
    end

    it "Telegram: sem o papel do ponto avisa 'Sem permissão' no botão, não grava e o aviso segue aberto" do
      i = messenger("telegram", { "chat_id" => "42" }, { "token" => "123:SEGREDO" })
      n = aviso
      ok = { status: 200, body: { ok: true, result: true }.to_json, headers: { "Content-Type" => "application/json" } }
      stub_request(:post, "#{tg_api}/answerCallbackQuery").to_return(ok)
      stub_request(:post, "#{tg_api}/editMessageReplyMarkup").to_return(ok)
      allow(Automations::Triggers).to receive(:event)
      expect(Automations::Triggers).not_to receive(:event).with(anything, "notification_action", anything)
      within(tenant) do
        Integrations::TelegramPlugin.handle_update(i, "callback_query" => { "id" => "c1", "data" => "#{n.id}:0", "message" => { "message_id" => 9, "chat" => { "id" => 42 } } })
      end
      expect(a_request(:post, "#{tg_api}/answerCallbackQuery").with(body: hash_including("text" => "Sem permissão para isso."))).to have_been_made
      expect(a_request(:post, "#{tg_api}/editMessageReplyMarkup")).not_to have_been_made
      expect(within(tenant) { n.reload.responded_at }).to be_nil
    end

    it "ntfy: 403 forbidden e nada gravado; o botão sem ponto segue valendo" do
      i = messenger("ntfy", { "url" => "https://ntfy.sh", "topic" => "casa-teste" }, { "webhook_secret" => "SEGREDO" })
      n = aviso
      req = ->(body) { ActionDispatch::Request.new(Rack::MockRequest.env_for("/mensageiros/x", method: "POST", input: body, "HTTP_X_MA_TOKEN" => "SEGREDO")) }
      within(tenant) do
        expect(Integrations::NtfyPlugin.webhook(i, req.("#{n.id}:0"))).to eq([ 403, "forbidden" ])
        expect(n.reload.responded_at).to be_nil
        expect(Integrations::NtfyPlugin.webhook(i, req.("#{n.id}:2"))).to eq([ 200, "ok" ])
        expect(n.reload.response["action"]).to eq("nada")
      end
    end

    it "WhatsApp: o webhook segue 200 para a Meta e não grava a resposta" do
      i = messenger("whatsapp", { "to" => "5585999990000" }, { "app_secret" => "APPSEC" })
      n = aviso
      body = { entry: [ { changes: [ { value: { messages: [ { from: "5585999990000", interactive: { button_reply: { id: "#{n.id}:0" } } } ] } } ] } ] }.to_json
      sig = "sha256=#{OpenSSL::HMAC.hexdigest('SHA256', 'APPSEC', body)}"
      req = ActionDispatch::TestRequest.create("REQUEST_METHOD" => "POST", "RAW_POST_DATA" => body, "HTTP_X_HUB_SIGNATURE_256" => sig)
      within(tenant) do
        expect(Integrations::WhatsappPlugin.webhook(i, req).first).to eq(200)
        expect(n.reload.responded_at).to be_nil
      end
    end
  end
end
