require "rails_helper"

# Avaliar alertas (issues#128, docs/push.md "Avaliar alertas"): Correto / Falso
# alarme no push (sem sessão), na central, no sino e na API, gravando uma vez no
# próprio aviso e uma linha no conjunto "IA retornos" do local; filtro "A avaliar"
# e a parte do resumo diário. Nenhum push sai para fora.
RSpec.describe "Avaliar alertas" do
  let(:user) { create(:user, name: "Dona") }
  let(:tenant) { user.tenant }
  let(:member) { create(:user, tenant: tenant, role: "member", name: "Morador") }
  let!(:site) { within(tenant) { create(:site, name: "Local") } }
  let(:buttons) { [ { "id" => "abrir", "title" => "Abrir portão" } ] }

  def sign_in(u = user) = post("/entrar", params: { email: u.email, password: "12345678" })

  def aviso(user: nil, title: "Pessoa na calçada", **data)
    within(tenant) do
      Notifier.notify!(kind: "automacao", title: title, body: "Alguém parado no portão", user: user, push: false,
                       data: { "site_id" => site.id, "actions" => buttons, "evaluate" => true }.merge(data.stringify_keys))
    end
  end

  def retornos = within(tenant) { Dataset.find_by(site_id: site.id, key: "ia_retornos") }

  describe "POST /push/resposta" do
    it "Falso alarme grava a avaliação e cria o conjunto; a segunda dá 409 e não duplica" do
      n = aviso
      token = within(tenant) { n.action_token(user) }
      expect(Automations::Triggers).to receive(:event).with(site.id, "notification_action", hash_including("action" => "ma-ia-falso", "user" => "Dona")).once

      post "/push/resposta", params: { token: token, action_id: "ma-ia-falso" }, as: :json
      expect(response).to have_http_status(:no_content)
      n = within(tenant) { n.reload }
      expect(n.data["evaluation"]).to include("result" => "falso", "user_id" => user.id, "user" => "Dona")
      expect(n.read_at).to be_present
      expect(n.responded_at).to be_nil
      ds = retornos
      expect(ds.name).to eq("IA retornos")
      expect(ds.field_names).to include("automation_id", "notification_id", "title", "body", "result", "user", "alerted_at", "answered_at")
      row = within(tenant) { ds.records.sole.data }
      expect(row).to include("notification_id" => n.id.to_s, "title" => "Pessoa na calçada", "body" => "Alguém parado no portão",
                             "result" => "falso_alarme", "user" => "Dona")

      post "/push/resposta", params: { token: token, action_id: "ma-ia-ok" }, as: :json
      expect(response).to have_http_status(:conflict)
      expect(within(tenant) { ds.records.count }).to eq(1)
      expect(within(tenant) { n.reload.data["evaluation"]["result"] }).to eq("falso")
    end

    it "token de outra pessoa dá 404" do
      n = aviso(user: user)
      post "/push/resposta", params: { token: within(tenant) { n.action_token(member) }, action_id: "ma-ia-ok" }, as: :json
      expect(response).to have_http_status(:not_found)
      expect(within(tenant) { n.reload.data["evaluation"] }).to be_nil
    end

    it "botão próprio continua respondível depois da avaliação, e vice-versa" do
      a = aviso
      b = aviso(title: "outro")
      ta = within(tenant) { a.action_token(user) }
      tb = within(tenant) { b.action_token(user) }

      post "/push/resposta", params: { token: ta, action_id: "ma-ia-ok" }, as: :json
      expect(response).to have_http_status(:no_content)
      post "/push/resposta", params: { token: ta, action_id: "abrir" }, as: :json
      expect(response).to have_http_status(:no_content)
      expect(within(tenant) { a.reload.response }).to include("action" => "abrir")

      post "/push/resposta", params: { token: tb, action_id: "abrir" }, as: :json
      expect(response).to have_http_status(:no_content)
      post "/push/resposta", params: { token: tb, action_id: "ma-ia-falso" }, as: :json
      expect(response).to have_http_status(:no_content)
      expect(within(tenant) { b.reload.data["evaluation"]["result"] }).to eq("falso")
      expect(within(tenant) { retornos.records.count }).to eq(2)
    end

    it "aviso sem avaliação pedida recusa ma-ia-*; ma-mute segue funcionando" do
      n = within(tenant) do
        Notifier.notify!(kind: "automacao", title: "Sem avaliação", push: false,
                         data: { "site_id" => site.id, "automation_id" => SecureRandom.uuid })
      end
      token = within(tenant) { n.action_token(user) }
      post "/push/resposta", params: { token: token, action_id: "ma-ia-ok" }, as: :json
      expect(response).to have_http_status(:unprocessable_content)
      post "/push/resposta", params: { token: token, action_id: "ma-mute" }, as: :json
      expect(response).to have_http_status(:no_content)
    end

    it "aviso sem local: a avaliação vale, sem registro" do
      n = aviso("site_id" => nil)
      post "/push/resposta", params: { token: within(tenant) { n.action_token(user) }, action_id: "ma-ia-ok" }, as: :json
      expect(response).to have_http_status(:no_content)
      expect(within(tenant) { n.reload.data["evaluation"]["result"] }).to eq("ok")
      expect(retornos).to be_nil
    end
  end

  describe "web: central, sino, filtro e resumo" do
    before { sign_in }

    it "avalia pela central e pelo sino; depois mostra o resultado e os botões somem" do
      n = aviso
      get "/notificacoes"
      expect(response.body).to include("Correto", "Falso alarme", "Abrir portão")
      get "/notificacoes/recentes"
      expect(response.body).to include("ss-bell-actions", "Falso alarme", "ma-ia-falso")

      patch "/notificacoes/#{n.id}/responder", params: { action_id: "ma-ia-ok", back: 1 }, headers: { "Referer" => "http://www.example.com/paineis" }
      expect(response).to redirect_to("http://www.example.com/paineis")
      expect(flash[:notice]).to eq("Avaliação registrada: Correto.")
      patch "/notificacoes/#{n.id}/responder", params: { action_id: "ma-ia-falso" }
      expect(flash[:alert]).to eq("Este aviso já foi avaliado.")
      expect(within(tenant) { retornos.records.sole.data["result"] }).to eq("correto")

      get "/notificacoes"
      expect(response.body).to include("Avaliado: Correto, por Dona", "Abrir portão")
      expect(response.body).not_to include("ma-ia-falso")
      get "/notificacoes/recentes"
      expect(response.body).to include("Avaliado: Correto, por Dona")
      expect(response.body).not_to include("ss-bell-actions")
    end

    it "filtro A avaliar: opção só com aviso que pede avaliação, lista só os pendentes, vazio com texto e marcar lidas respeita" do
      get "/notificacoes"
      expect(response.body).not_to include("A avaliar")
      pend = aviso(title: "x")
      done = aviso
      within(tenant) { done.evaluate!("ma-ia-ok", user) }
      other = within(tenant) { Notifier.notify!(kind: "automacao", title: "Comum", push: false, data: {}) }

      get "/notificacoes", params: { evaluation: "pending" }
      expect(response.body).to include("A avaliar", "notificacoes-item-#{pend.id}")
      expect(response.body).not_to include("notificacoes-item-#{done.id}", "notificacoes-item-#{other.id}")

      patch "/notificacoes/todas-lidas", params: { evaluation: "pending" }
      expect(within(tenant) { pend.reload.read_at }).to be_present
      expect(within(tenant) { other.reload.read_at }).to be_nil

      within(tenant) { pend.evaluate!("ma-ia-falso", user) }
      get "/notificacoes", params: { evaluation: "pending" }
      expect(response.body).to include("Nada para avaliar")
    end

    it "resumo: a parte com link para a central filtrada" do
      aviso
      get "/notificacoes/resumo"
      expect(response.body).to include("Avalie os alertas de ontem", "1 alerta sem avaliação", 'href="/notificacoes?evaluation=pending"', "Avaliar agora")
    end
  end

  describe "API" do
    let(:headers) { auth_headers(user) }

    it "respond com ma-ia-ok grava igual; evaluation e actions no serializer; filtro e 409" do
      n = aviso
      get "/api/v1/notifications", headers: headers
      item = data.find { |x| x["id"] == n.id }
      expect(item["actions"].pluck("id")).to eq(%w[ma-ia-ok ma-ia-falso abrir])
      expect(item["evaluation"]).to include("pending" => true, "result" => nil)
      expect(json.dig("meta", "filters", "evaluations")).to eq([ { "value" => "pending", "label" => "A avaliar" } ])

      get "/api/v1/notifications", params: { evaluation: "pending" }, headers: headers
      expect(data.pluck("id")).to eq([ n.id ])

      post "/api/v1/notifications/#{n.id}/respond", params: { action_id: "ma-ia-ok" }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(data["evaluation"]).to include("pending" => false, "result" => "ok", "label" => "Correto", "user" => "Dona")
      expect(data["actions"].pluck("id")).to eq(%w[abrir])
      expect(within(tenant) { retornos.records.sole.data["result"] }).to eq("correto")

      post "/api/v1/notifications/#{n.id}/respond", params: { action_id: "ma-ia-falso" }, headers: headers
      expect(response).to have_http_status(:conflict)
      get "/api/v1/notifications", params: { evaluation: "pending" }, headers: headers
      expect(data).to be_empty
    end
  end
end
