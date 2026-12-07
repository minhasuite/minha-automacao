require "rails_helper"

# issues#154: verificação "Serviços" da Saúde (memória e CPU por container), lida do supervisor
# (`GET /system/services`) com cache de 30 s; sem supervisor, um item de indisponível.
RSpec.describe "Saúde: serviços (issues#154)" do
  let(:user) { create(:user, name: "Teste Dono", email: "dono@ex.com") }
  let(:tenant) { user.tenant }
  let(:base) { "http://supervisor:8099" }
  let(:cache) { ActiveSupport::Cache::MemoryStore.new }
  let(:services) do
    [ { name: "worker", kind: "system", state: "running", memory_mb: 180.2, cpu_pct: 0.4 },
      { name: "go2rtc", kind: "system", state: "exited" },
      { name: "web", kind: "system", state: "running", memory_mb: 412.3, cpu_pct: 3.2 },
      { name: "uptime_kuma", kind: "app", state: "running", memory_mb: 80.0, cpu_pct: 0.0 },
      { name: "mosquitto", kind: "system", state: "exited" } ]
  end

  def stub_services(host: { memory_mb: 8000, memory_free_mb: 4000 }, list: services)
    stub_request(:get, "#{base}/system/services").to_return(body: { data: { host: host, services: list } }.to_json)
  end

  def with_env(vars)
    old = vars.keys.to_h { |k| [ k, ENV[k] ] }
    vars.each { |k, v| ENV[k] = v }
    yield
  ensure
    old.each { |k, v| ENV[k] = v }
  end

  def items = Health::Checks::Services.items(tenant)

  around { |ex| with_env("SUPERVISOR_URL" => base, "SUPERVISOR_TOKEN" => "x" * 40) { ex.run } }

  before { allow(Rails).to receive(:cache).and_return(cache) }

  describe Health::Checks::Services do
    it "total da máquina primeiro, rodando por memória decrescente e parados no fim, sem números" do
      stub_services
      list = items
      expect(list.map(&:key)).to eq(%w[host service:web service:worker service:uptime_kuma service:go2rtc service:mosquitto])
      expect(list.first).to have_attributes(title: "Memória da máquina", detail: "4.000 de 8.000 MB em uso · 4.000 MB livres", status: "ok")
      expect(list[1]).to have_attributes(title: "web", detail: "412 MB · 3,2 % CPU", status: "ok")
      expect(list[3].detail).to eq("80 MB · 0 % CPU")
      expect(list.last(2).map(&:detail)).to eq(%w[Parado Parado])
      expect(list.map(&:status).uniq).to eq(%w[ok])
      expect(described_class.alerts?).to be(false)
    end

    it "atenção (nunca erro) com memória livre abaixo de 15% e com serviço acima de 50% do total" do
      stub_services(host: { memory_mb: 1000, memory_free_mb: 140 }, list: [ { name: "web", state: "running", memory_mb: 501, cpu_pct: 90 },
                                                                            { name: "db", state: "running", memory_mb: 500, cpu_pct: 1 } ])
      expect(items.to_h { |i| [ i.key, i.status ] }).to eq("host" => "warn", "service:web" => "warn", "service:db" => "ok")
      expect(Health.alert!(tenant)).to all(satisfy { |n| !n.title.start_with?("Serviços") })
    end

    it "container sem leitura fica sem números, depois dos que têm" do
      stub_services(list: [ { name: "web", state: "running" }, { name: "worker", state: "running", memory_mb: 10, cpu_pct: 0 } ])
      expect(items.map { |i| [ i.title, i.detail ] }.last(2)).to eq([ [ "worker", "10 MB · 0 % CPU" ], [ "web", "Sem leitura agora" ] ])
    end

    it "guarda a leitura por 30 s; erro não entra no cache" do
      req = stub_services
      2.times { items }
      expect(req).to have_been_requested.once
      travel(31.seconds) { items }
      expect(req).to have_been_requested.twice

      cache.clear
      stub_request(:get, "#{base}/system/services").to_return(status: 500, body: { error: "boom" }.to_json).then.to_return(body: { data: { host: {}, services: [] } }.to_json)
      expect(items.map(&:title)).to eq([ "Não disponível neste servidor" ])
      expect(items).to eq([]) # o 500 não ficou guardado: a segunda chamada foi ao supervisor
    end

    it "sem supervisor ou com ele fora do ar: um item ok de indisponível, sem exceção" do
      with_env("SUPERVISOR_URL" => nil) { expect(items.map { |i| [ i.key, i.status, i.title ] }).to eq([ %w[unavailable ok] + [ "Não disponível neste servidor" ] ]) }
      stub_request(:get, "#{base}/system/services").to_timeout
      expect(items.map(&:key)).to eq(%w[unavailable])
      I18n.with_locale(:en) { expect(items.first.title).to eq("Not available on this server") }
    end
  end

  describe "telas e API" do
    it "GET /api/v1/health devolve a verificação services com os mesmos itens" do
      stub_services
      get "/api/v1/health", headers: auth_headers(user)
      svc = response.parsed_body["data"].find { |r| r["key"] == "services" }
      expect(svc).to include("label" => "Serviços", "status" => "ok")
      expect(svc["items"].map { |i| i["title"] }).to eq(%w[Memória\ da\ máquina web worker uptime_kuma go2rtc mosquitto])
      expect(svc["items"][1]).to include("key" => "service:web", "detail" => "412 MB · 3,2 % CPU")
    end

    it "Configurações → Saúde abre com e sem supervisor; Ignorar vale para o item em atenção" do
      post "/entrar", params: { email: user.email, password: "12345678" }
      stub_services(host: { memory_mb: 1000, memory_free_mb: 100 })
      get "/configuracoes/saude"
      expect(response).to have_http_status(:ok)
      block = Nokogiri::HTML(response.body).at_css('[data-health="services"]')
      expect(block.text).to include("Memória da máquina", "412 MB · 3,2 % CPU", "Parado")
      expect(block.at_css('[data-repair="services:host"]')).to be_present

      with_env("SUPERVISOR_URL" => nil) do
        get "/configuracoes/saude"
        expect(response).to have_http_status(:ok)
        expect(Nokogiri::HTML(response.body).at_css('[data-health="services"]').text).to include("Não disponível neste servidor")
      end
    end

    it "a Saúde no app (AppScreen) traz o bloco Serviços, com e sem supervisor" do
      stub_services
      screen = -> { get("/api/v1/screen", params: { path: "/configuracoes/saude" }, headers: auth_headers(user)) }
      screen.call
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Serviços", "412 MB · 3,2 % CPU", "Parado")
      with_env("SUPERVISOR_URL" => nil) do
        cache.clear
        screen.call
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Não disponível neste servidor")
      end
    end
  end
end
