require "rails_helper"

# "Por que isso aconteceu?" (issues#125) na página do ponto (web) e em
# GET /api/v1/points/:id/why: só leitura, qualquer papel que vê o ponto
# (inclusive leitor); sem papel no local ou chave fora do local = 404.
RSpec.describe "Por que isso aconteceu? (web e API)" do # rubocop:disable RSpec/DescribeClass
  let(:dono) { create(:user, role: "owner", name: "Ana") }
  let(:tenant) { dono.tenant }
  let!(:casa) { within(tenant) { create(:site, name: "Casa Why") } }
  let!(:loja) { within(tenant) { create(:site, name: "Loja Why") } }
  let!(:luz) do
    within(tenant) { create(:point, device: create(:device, site: casa, name: "Interruptor"), site: casa, name: "Luz da sala", writable: true, data_type: "bool") }
  end
  let(:leitor) { member("viewer") }
  let(:sem_papel) { member(nil) }

  def member(papel)
    create(:user, tenant: tenant, role: "member").tap do |u|
      within(tenant) { create(:site_membership, site: casa, user: u, role: papel) } if papel
    end
  end

  def key(scopes, sites) = ServiceApiKey.issue(dono, name: "Integração", scopes: scopes, site_ids: sites.map(&:id)).last
  def sign_in(user) = post("/entrar", params: { email: user.email, password: "12345678" })

  before do
    within(tenant) do
      run = AutomationRun.create!(automation: Automation.create!(site: casa, name: "Boa noite"), site: casa, status: "done", started_at: 2.minutes.ago)
      Command.create!(site: casa, point: luz, command: "on", source: "automation", status: "sent", automation_run_id: run.id,
                      created_at: 61.seconds.ago, sent_at: 61.seconds.ago)
      travel_to(5.minutes.ago) { luz.report!(false) }
      travel_to(1.minute.ago) { luz.report!(true) }
    end
  end

  describe "web" do
    it "o leitor vê o botão na página do ponto e o painel com a causa e o link da execução" do
      sign_in(leitor)
      get "/pontos/#{luz.id}"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Por que isso aconteceu?", %(data-turbo-frame="point-why-frame"), %(id="point-why"))

      get "/pontos/#{luz.id}/por-que", headers: { "Turbo-Frame" => "point-why-frame" }
      expect(response).to have_http_status(:ok)
      run = within(tenant) { AutomationRun.last }
      expect(response.body).to include(%(<turbo-frame id="point-why-frame"), "Automação Boa noite", "Concluída", "Desligado → Ligado",
                                       "/execucoes/#{run.id}")
    end

    it "sem mudança registrada mostra o vazio; falha mostra o erro com tentar de novo" do
      sign_in(dono)
      outra = within(tenant) { create(:point, device: luz.device, site: casa, name: "Luz nova") }
      get "/pontos/#{outra.id}/por-que", headers: { "Turbo-Frame" => "point-why-frame" }
      expect(response.body).to include("Ainda não há mudança registrada")

      allow(Points::Why).to receive(:call).and_raise(ActiveRecord::StatementInvalid, "boom")
      get "/pontos/#{luz.id}/por-que"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Não foi possível carregar as mudanças.", "Tentar de novo", "/pontos/#{luz.id}/por-que")
    end

    it "sem papel no local não vê" do
      sign_in(sem_papel)
      get "/pontos/#{luz.id}/por-que"
      expect(response).not_to have_http_status(:ok)
    end
  end

  describe "API" do
    it "com papel = 200 com os itens prontos (texto de valor e rótulo da causa)" do
      [ dono, leitor ].each do |u|
        get "/api/v1/points/#{luz.id}/why", headers: auth_headers(u)
        expect(response).to have_http_status(:ok)
        item = data["items"].first
        expect(item).to include("from" => "Desligado", "to" => "Ligado", "cause" => "automation", "label" => "Automação Boa noite",
                                "user" => nil, "scene" => nil, "schedule" => nil, "helper" => nil, "origin_point" => nil)
        expect(item["automation"]).to include("name" => "Boa noite", "status" => "done", "status_label" => "Concluída")
        expect(item.keys).to include("at")
        expect(response.body).not_to include("token", "ip_address")
      end
    end

    it "as horas saem no fuso do local (o app lê o fuso pelo offset)" do
      within(tenant) { casa.update!(timezone: "Asia/Tokyo") }
      get "/api/v1/points/#{luz.id}/why", headers: auth_headers(dono)
      item = data["items"].first
      expect(item["at"]).to end_with("+09:00")
      expect(item["automation"]["started_at"]).to end_with("+09:00")
    end

    it "sem papel no local = 404" do
      get "/api/v1/points/#{luz.id}/why", headers: auth_headers(sem_papel)
      expect(response).to have_http_status(:not_found)
    end

    it "chave com read no local = 200; chave sem o local = 404; chave só de comando = 403" do
      get "/api/v1/points/#{luz.id}/why", headers: { "X-Api-Key" => key(%w[read], [ casa ]) }
      expect(response).to have_http_status(:ok)
      expect(data["items"].size).to eq(2)

      get "/api/v1/points/#{luz.id}/why", headers: { "X-Api-Key" => key(%w[read], [ loja ]) }
      expect(response).to have_http_status(:not_found)

      get "/api/v1/points/#{luz.id}/why", headers: { "X-Api-Key" => key(%w[command], [ casa ]) }
      expect(response).to have_http_status(:forbidden)
    end
  end
end
