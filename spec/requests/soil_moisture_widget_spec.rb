require "rails_helper"

# Card de umidade do solo com planta (issues#310): o plugin `soil_moisture` decide a faixa (seco abaixo de `dry`,
# ok a partir de `ok`, atenção entre os dois; padrão 15 e 30), sem leitura = `unknown`, recusa limites inválidos,
# o selo de dado velho vale para `soil_moisture` (6 h) e a web desenha o `ss_soil_moisture` da gem com o toque
# para o ponto.
RSpec.describe "Widget soil_moisture" do
  let(:user) { create(:user) }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let!(:sensor) { within(tenant) { create(:device, site: site, name: "AY-303Z") } }

  def soil(name, value, quality: "good", reported_at: 10.minutes.ago, device_class: "soil_moisture")
    within(tenant) do
      create(:point, device: sensor, name: name, key: "jardim.s#{SecureRandom.hex(3)}", capability: "measure", unit: "%", device_class: device_class,
                     value: value, quality: quality, reported_at: reported_at)
    end
  end

  def plugin = Dashboards::Widgets["soil_moisture"]
  def data(point, w = {}) = plugin.data(nil, { "type" => "soil_moisture", "bind" => point.id }.merge(w), [ point ]).first

  describe "plugin" do
    it "registrado, com rótulo nos três idiomas e o formulário próprio" do
      expect(Dashboards::Widgets.plugins.map(&:type)).to include("soil_moisture")
      expect(Dashboards::Schema.types).to include("soil_moisture" => %w[bind])
      expect(plugin.params).to eq(%w[dry ok])
      expect(plugin.bind?).to be(true)
      expect(plugin.form).to eq("web/dashboards/widget_forms/soil_moisture")
      expect(Dashboards::Schema.labels).to include("soil_moisture" => "Umidade do solo")
      I18n.with_locale(:en) { expect(plugin.label).to eq("Soil moisture") }
      I18n.with_locale(:es) { expect(plugin.label).to eq("Humedad del suelo") }
    end

    it "três faixas pelo padrão, com os limites exatos (15 = atenção, 30 = ok)" do
      { 9 => "dry", 14.9 => "dry", 15 => "warn", 29.9 => "warn", 30 => "ok", 72.4 => "ok" }.each do |v, band|
        p = soil("Vaso #{v}", v)
        expect(data(p)).to include("point_ids" => [ p.id ], "band" => band, "ratio" => (v / 100.0).round(3), "dry" => 15, "ok" => 30)
      end
      expect(data(soil("Cheio", 130))["ratio"]).to eq(1)
    end

    it "faixas do card mandam" do
      p = soil("Samambaia", 35)
      expect(data(p, "dry" => 20, "ok" => 40)).to include("band" => "warn", "dry" => 20, "ok" => 40)
      expect(data(p, "dry" => 40, "ok" => 60)).to include("band" => "dry")
      expect(data(p, "ok" => 35)).to include("band" => "ok")
    end

    it "sem leitura: valor não numérico ou qualidade ≠ good = unknown sem ratio" do
      expect(data(soil("Sem valor", nil))).to include("band" => "unknown", "ratio" => nil)
      expect(data(soil("Texto", "erro"))).to include("band" => "unknown", "ratio" => nil)
      expect(data(soil("Fora", 40, quality: "unavailable"))).to include("band" => "unknown", "ratio" => nil)
    end

    it "limites inválidos: fora de 0–100, não número ou dry >= ok" do
      ok = ->(w) { plugin.errors(w) }
      expect(ok.({})).to eq([])
      expect(ok.({ "dry" => 10, "ok" => 25 })).to eq([])
      expect(ok.({ "dry" => 0, "ok" => 100 })).to eq([])
      [ { "dry" => -1 }, { "ok" => 101 }, { "dry" => 30, "ok" => 30 }, { "dry" => 50, "ok" => 20 }, { "dry" => 31 },
        { "ok" => 15 }, { "dry" => "x" } ].each do |w|
        expect(ok.(w)).to eq([ "“Seco abaixo de” e “Ok a partir de” são números de 0 a 100, com “Seco abaixo de” menor" ]), w.inspect
      end
      expect(plugin.attrs({ bind: "p", dry: "12,5", ok: "35" })).to include("dry" => 12.5, "ok" => 35)
    end
  end

  describe "dado velho" do
    def stale_for(point)
      within(tenant) do
        r = Dashboards::Resolver.new(Dashboard.ensure_for(site).first, role: "owner")
        Dashboards::Staleness.for(r, { "bind" => point.id }, [ point ])
      end
    end

    it "soil_moisture parado há mais de 6 h ganha o selo; moisture (vazamento) não; o do card manda" do
      expect(Dashboards::Staleness::DEFAULTS).to include("soil_moisture" => 360)
      expect(Dashboards::Staleness::DEFAULTS).not_to have_key("moisture")
      expect(stale_for(soil("Velho", 20, reported_at: 7.hours.ago))).to include("point_ids" => [ kind_of(String) ])
      expect(stale_for(soil("Recente", 20, reported_at: 5.hours.ago))).to be_nil
      expect(stale_for(soil("Vazamento", 20, reported_at: 7.hours.ago, device_class: "moisture"))).to be_nil
      expect(stale_for(soil("Sem sinal", 20, reported_at: 7.hours.ago, quality: "unavailable"))).to be_nil
    end
  end

  describe "web" do
    let!(:seco) { soil("Horta", 9) }
    let!(:atencao) { soil("Vaso da varanda", 22) }
    let!(:bom) { soil("Samambaia", 42) }
    let!(:fora) { soil("Orquídea", 30, quality: "unavailable") }
    let!(:velho) { soil("Jabuticabeira", 35, reported_at: 8.hours.ago) }
    let(:defn) do
      ws = { "w-seco" => seco, "w-atencao" => atencao, "w-ok" => bom, "w-fora" => fora, "w-velho" => velho }
      { "schema_version" => 1, "views" => [ { "id" => "jardim", "title" => "Jardim", "sections" => [
        { "id" => "s1", "widgets" => ws.map { |id, p| { "id" => id, "type" => "soil_moisture", "bind" => p.id } } }
      ] } ] }
    end
    let!(:dashboard) { within(tenant) { site.dashboards.create!(name: "Jardim", kind: "custom", definition: defn).tap { _1.publish!(defn, author: user) } } }

    before { post("/entrar", params: { email: user.email, password: "12345678" }) }

    it "o painel desenha a peça nas três faixas, sem leitura e com dado velho, com o toque para o ponto" do
      expect(Dashboards::Schema.errors(defn)).to eq([])
      get "/paineis/#{dashboard.id}"
      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)
      card = ->(p) { doc.at_css(%(a[href="/pontos/#{p.id}"] .ss-soil)) }
      expect(card.(seco)["data-band"]).to eq("dry")
      expect(card.(seco)["aria-label"]).to eq("Horta: 9%, Seco")
      expect(card.(atencao)["data-band"]).to eq("warn")
      expect(card.(atencao)["aria-label"]).to eq("Vaso da varanda: 22%, Atenção")
      expect(card.(bom)["data-band"]).to eq("ok")
      expect(card.(bom).at_css(".ss-soil-art b").text).to eq("42%")
      expect(card.(fora)["data-band"]).to eq("unknown")
      expect(card.(fora).at_css(".ss-soil-art b").text).to eq("—")
      expect(card.(velho).key?("data-stale")).to be(true)
      expect(doc.css("turbo-frame#w_w-velho .ss-badge-warn").text).to include("Sem leitura")
      expect(doc.at_css("turbo-frame#w_w-seco")["data-points"]).to eq(seco.id)
    end

    it "o editor oferece o tipo e salva as faixas pelo formulário" do
      # Editor leve (issues#311): o formulário de adicionar chega pelo frame do novo-widget.
      get "/paineis/#{dashboard.id}/novo-widget", params: { target: "s1", view_id: "jardim" }
      expect(response.body).to include(%(<option value="soil_moisture">Umidade do solo</option>), "Seco abaixo de (%)")
      patch "/paineis/#{dashboard.id}/rascunho", params: { op: "add_widget", target: "s1", view_id: "jardim", widget: { type: "soil_moisture", bind: bom.id, dry: "20", ok: "45" } }
      expect(flash[:alert]).to be_nil
      w = within(tenant) { dashboard.reload.draft["views"][0]["sections"][0]["widgets"].last }
      expect(w).to include("type" => "soil_moisture", "bind" => bom.id, "dry" => 20, "ok" => 45)
      patch "/paineis/#{dashboard.id}/rascunho", params: { op: "add_widget", target: "s1", view_id: "jardim", widget: { type: "soil_moisture", bind: bom.id, dry: "50", ok: "45" } }
      expect(flash[:alert]).to include("“Seco abaixo de” e “Ok a partir de” são números de 0 a 100")
    end
  end
end
