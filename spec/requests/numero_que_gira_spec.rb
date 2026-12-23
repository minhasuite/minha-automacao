require "rails_helper"

# Número que gira com desfoque (componentes_ui v1.86.0+, minhasuite/issues#377): os KPIs do painel, da Energia e
# da Presença e o total do widget de energia saem como Ss::OdometerComponent (.ss-odo), que gira ao mudar e fica
# nítido parado. Valor sem dígito ("—") continua texto parado. Reduzir movimento é da gem (prefers-reduced-motion).
RSpec.describe "Número que gira nos painéis" do
  let(:user) { create(:user) }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa Teste") } }
  let(:now) { Time.find_zone("America/Sao_Paulo").parse("2026-10-28 22:30") }

  before { post("/entrar", params: { email: user.email, password: "12345678" }) }

  def power(device, unit: "W")
    within(tenant) do
      create(:point, device: create(:device, site: site, name: device), name: "Consumo", key: "#{device.parameterize}.consumo",
                     capability: "measure", data_type: "decimal", unit: unit, value: 0, device_class: "power")
    end
  end

  def render_widget(type, w)
    d = within(tenant) { Dashboard.ensure_for(site).first }
    within(tenant) { ApplicationController.render(partial: "web/dashboards/widgets/#{type}", locals: { w: w, points: [], dashboard: d, live: false }) }
  end

  it "total do widget de energia gira (ss_amount animate:) e sem número fica texto" do
    p = power("TV")
    ReadingRollup.insert_all!([ { point_id: p.id, bucket: "1h", starts_at: now.change(hour: 10).utc, min: 400, max: 400, avg: 400, last: 400, count: 1 } ])
    defn = { "schema_version" => 1, "views" => [ { "id" => "v", "title" => "V", "sections" => [
      { "id" => "s", "title" => "S", "widgets" => [ { "id" => "e", "type" => "energy", "binds" => [ p.id ], "period" => "today", "tariff" => 0.8 } ] }
    ] } ] }
    d = within(tenant) { site.dashboards.create!(name: "Energia Teste", kind: "custom", site_default: true, definition: defn).tap { _1.publish!(defn) } }
    travel_to(now) { get "/paineis/#{d.id}" }
    expect(response).to have_http_status(:ok)
    total = response.body[/<p class="mt-2 text-ink">.*?<\/p>/m]
    expect(total).to include('<span class="ss-amount"><span class="ss-odo ss-amount-odo"', 'data-controller="ss-odometer"')
    # Um espaço só depois do "R$": no odômetro cada espaço é uma casa (o "%u %n" do pt-BR + "R$ " dava dois).
    expect(total).to include('data-ss-odometer-text-value="R$ 0,32"')
    expect(total).to include('<small class="ss-odo-cents">') # centavos menores, como no ss_amount parado

    html = render_widget("energy", { "type" => "energy", "data" => { "kwh" => nil, "unit" => "kWh", "bars" => [] } })
    parado = html[/<p class="mt-2 text-ink">.*?<\/p>/m]
    expect(parado).to include('class="ss-amount"')
    expect(parado).not_to include("ss-odo")
  end

  it "KPI do painel (stat) gira; '—' fica parado" do
    expect(render_widget("stat", { "type" => "stat", "label" => "Potência", "data" => { "text" => "1.250 W" } })).to include("ss-odo", "ss-kpi-odo")
    expect(render_widget("stat", { "type" => "stat", "label" => "Potência", "data" => { "text" => "—" } })).not_to include("ss-odo")
  end

  it "KPIs da Energia e da Presença giram" do
    p = power("TV")
    ReadingRollup.insert_all!([ { point_id: p.id, bucket: "1h", starts_at: now.change(hour: 10).utc, min: 400, max: 400, avg: 400, last: 400, count: 1 } ])
    within(tenant) { site.update!(settings: { "energy" => { "tariff" => 0.5 } }) }
    travel_to(now) { get "/energia", params: { site_id: site.id, periodo: "today" } }
    expect(response).to have_http_status(:ok)
    expect(response.body.scan("ss-kpi-odo").size).to be >= 2 # consumo e custo
    expect(response.body).to include('data-ss-odometer-text-value="R$ 0,20"')
    get "/pessoas", params: { site_id: site.id }
    expect(response).to have_http_status(:ok)
    expect(response.body.scan("ss-kpi-odo").size).to eq(3) # em casa, fora agora e sem sinal
  end

  it "o produto não religa a animação com Reduzir movimento ligado" do
    css = Rails.root.glob("app/assets/{tailwind,stylesheets}/**/*.css").map(&:read).join
    expect(css).not_to include("ss-odo")
  end
end
