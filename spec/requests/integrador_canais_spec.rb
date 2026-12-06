require "rails_helper"

# Canais beta e estável na central do integrador (issues#144): o canal imposto na resposta do resumo, o resumo de
# schema 1 aceito, o GET da promoção com token próprio e a tela /integrador (grupo, canal, bloco "Canais").
RSpec.describe "Integrador: canais beta e estável" do
  let(:owner) { create(:user) }
  let(:tenant) { owner.tenant }
  let(:payload) do
    { "schema" => 2, "version" => { "tag" => "v0.9.3", "channel" => "stable" }, "server" => { "temp" => 50, "online" => true, "queue_late" => 0 },
      "backup" => { "offsite_configured" => true, "offsite_at" => 1.hour.ago.iso8601 }, "health" => {}, "house" => {},
      "update" => { "state" => "done", "tag" => "v0.9.3", "at" => 1.day.ago.iso8601 } }
  end

  around do |ex|
    old = ENV.to_h.slice("INTEGRATOR_HUB", "INTEGRATOR_PROMOTION_TOKEN")
    ENV["INTEGRATOR_HUB"] = "1"
    ex.run
  ensure
    %w[INTEGRATOR_HUB INTEGRATOR_PROMOTION_TOKEN].each { |k| ENV[k] = old[k] }
  end

  def sign_in(u = owner) = post("/entrar", params: { email: u.email, password: "12345678" })
  def report(token, body = payload) = post("/api/v1/integrador/resumo", params: body, as: :json, headers: { "Authorization" => "Bearer #{token}" })
  def install(name, **attrs) = within(tenant) { Installation.create_with_token!(name: name, **attrs) }
  def promotion(token = "tok-promocao") = get("/api/v1/integrador/promocao", headers: token ? { "Authorization" => "Bearer #{token}" } : {})

  describe "POST resumo" do
    it "responde o canal pelo grupo: Cliente no estável, Piloto no beta" do
      inst, token = install("Casa do João")
      report(token)
      expect(response.parsed_body).to include("channel" => "stable", "status" => "ok")
      within(tenant) { inst.update!(wave: "pilot") }
      report(token)
      expect(response.parsed_body["channel"]).to eq("beta")
    end

    it "aceita o resumo de schema 1, sem o bloco update, sem erro" do
      inst, token = install("Casa antiga", wave: "pilot")
      report(token, payload.except("update").merge("schema" => 1, "version" => { "tag" => "v0.9.4-beta.2" }))
      expect(response).to have_http_status(:ok)
      expect(inst.reload.beta_runs.keys).to eq([ "v0.9.4-beta.2" ])
    end
  end

  describe "GET promoção" do
    before { ENV["INTEGRATOR_PROMOTION_TOKEN"] = "tok-promocao" }

    it "fora da central = 404; sem token, token errado ou a variável vazia = 401" do
      ENV["INTEGRATOR_HUB"] = nil
      promotion
      expect(response).to have_http_status(:not_found)
      ENV["INTEGRATOR_HUB"] = "1"
      promotion(nil)
      expect(response).to have_http_status(:unauthorized)
      promotion("errado")
      expect(response).to have_http_status(:unauthorized)
      get "/api/v1/integrador/promocao", headers: { "Authorization" => "tok-promocao" }
      expect(response).to have_http_status(:unauthorized)
      ENV["INTEGRATOR_PROMOTION_TOKEN"] = ""
      promotion("")
      expect(response).to have_http_status(:unauthorized)
    end

    it "sem piloto" do
      install("Cliente")
      promotion
      expect(response.parsed_body).to include("beta" => nil, "reason" => "sem_piloto")
    end

    it "curta demais, com a data em que fica apta; depois de N dias, apta; com falha, falhou" do
      inst, token = install("Piloto", wave: "pilot")
      t0 = Time.current.change(usec: 0)
      beta = payload.deep_merge("version" => { "tag" => "v0.9.4-beta.2", "channel" => "beta" })
      travel_to(t0) { report(token, beta) }
      travel_to(t0 + 1.day) do
        report(token, beta)
        promotion
      end
      body = response.parsed_body
      expect(body).to include("beta" => nil, "reason" => "curta")
      expect(body["detalhes"]).to include("dias" => 3, "em_teste" => "v0.9.4-beta.2", "apta_em" => (t0 + 3.days).iso8601, "falhas" => [])
      expect(body["detalhes"]["rodando"].first).to include("instalacao" => inst.id, "dias" => 1.0, "com_sinal" => true)
      expect(response.body).not_to include("Piloto") # sem nome de cliente no log do GitHub

      travel_to(t0 + 3.days) do
        report(token, beta)
        promotion
      end
      expect(response.parsed_body).to include("beta" => "v0.9.4-beta.2", "reason" => "apta")

      travel_to(t0 + 3.days + 5.minutes) do
        report(token, beta.merge("update" => { "state" => "rolled_back", "tag" => "v0.9.4-beta.2", "at" => (t0 + 3.days).iso8601 }))
        promotion
      end
      body = response.parsed_body
      expect(body).to include("beta" => nil, "reason" => "falhou")
      expect(body["detalhes"]["falhas"]).to eq([ { "instalacao" => inst.id, "motivo" => "rolled_back", "em" => (t0 + 3.days).iso8601 } ])
    end
  end

  describe "a tela /integrador" do
    before { sign_in }

    it "o dono edita o grupo na página da instalação; a lista mostra Grupo e Canal" do
      inst, token = install("Casa do João")
      report(token)
      patch "/integrador/#{inst.id}", params: { installation: { name: "Casa do João", wave: "pilot" } }
      expect(inst.reload.wave).to eq("pilot")
      get "/integrador/#{inst.id}"
      expect(response.body).to include("Grupo", "Canal: Beta")
      get "/integrador"
      table = Nokogiri::HTML(response.body).at_css("#instalacoes")
      expect(table.text).to include("Grupo", "Canal", "Piloto", "Estável")
    end

    it "quem não é dono recebe 404 ao trocar o grupo" do
      inst, = install("Casa do João")
      sign_in(create(:user, email: "outro.canais@ex.com"))
      patch "/integrador/#{inst.id}", params: { installation: { wave: "pilot" } }
      expect(response).to have_http_status(:not_found)
      expect(inst.reload.wave).to eq("all")
    end

    it "bloco Canais: sem piloto, sem beta, em contagem, apta e com falha; os dias ficam salvos (1 a 30)" do
      _c, tc = install("Cliente A")
      report(tc)
      get "/integrador"
      expect(response.body).to include("Canais beta e estável", "Nenhum piloto marcado")

      inst, token = install("Piloto", wave: "pilot")
      report(token)
      get "/integrador"
      expect(response.body).to include("Nenhuma beta em teste", "O piloto não roda uma beta agora")

      beta = payload.deep_merge("version" => { "tag" => "v0.9.4-beta.2", "channel" => "beta" })
      report(token, beta)
      get "/integrador"
      expect(response.body).to include("v0.9.4-beta.2 em teste nos pilotos", "fica apta em", "em teste")
      expect(Nokogiri::HTML(response.body).at_css("#canais").text).to match(/Clientes no estável\s*1/)

      travel(3.days + 1.minute) do
        report(token, beta)
        get "/integrador"
        expect(response.body).to include("v0.9.4-beta.2 está apta à estável")

        report(token, beta.merge("server" => { "queue_late" => 9 }))
        get "/integrador"
        expect(response.body).to include("v0.9.4-beta.2 falhou nos pilotos", "fila parada")
      end

      patch "/integrador/canais", params: { channels: { beta_days: "5" } }
      expect(response).to redirect_to("/integrador")
      expect(Integrator::Promotion.days(tenant.reload)).to eq(5)
      expect(AuditEvent.where(action: "integrador.dias_beta").last.details).to eq("from" => 3, "to" => 5)
      patch "/integrador/canais", params: { channels: { beta_days: "0" } }
      expect(flash[:alert]).to be_present
      expect(Integrator::Promotion.days(tenant.reload)).to eq(5)
      expect(inst.reload.wave).to eq("pilot")
    end
  end
end
