require "rails_helper"

# issues#370: o balão de valor do Ss::RangeComponent (componentes_ui v1.100.0) nos ranges de linha do web. O controle
# de ponto, o slider do recurso do painel e o tema ligam bubble: true; o range de tile e o de barra (variant: :fill)
# ficam sem, porque a gem não desenha o balão no fill e o valor já vem escrito na barra.
RSpec.describe "Balão de valor do slider no web" do
  let(:user) { create(:user) }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let!(:area) { within(tenant) { create(:area, site: site, name: "Sala") } }
  let!(:device) { within(tenant) { create(:device, site: site, area: area, name: "Luz da sala", driver: "virtual") } }
  let!(:dimmer) do
    within(tenant) do
      create(:point, device: device, site: site, area: area, key: "sala.brilho", name: "Brilho", capability: "dimmer", data_type: "integer",
                     unit: "%", writable: true, value: 40, min: 0, max: 100, step: 1)
    end
  end

  before { post("/entrar", params: { email: user.email, password: "12345678" }) }

  def doc = Nokogiri::HTML5(response.body)

  # O range com balão: o input dentro da trilha, a faixa do balão (aria-hidden) com o mesmo texto do <output> e o
  # envio ao soltar (change->ss-range#commit, uma vez; o input->update só move o balão).
  def expect_bubble(field)
    input = field.at_css("input[type=range]")
    lane = field.at_css(".ss-range-track > .ss-range-bubble-lane")
    expect(lane).to be_present
    expect(lane["aria-hidden"]).to eq("true")
    expect(lane.at_css(".ss-range-bubble[data-ss-range-target=bubble]").text.squish).to eq(field.at_css("output.ss-range-out").text.squish)
    expect(input.ancestors(".ss-range-track")).to be_present
    expect(input["data-action"].split).to eq(%w[input->ss-range#update change->ss-range#commit])
    input
  end

  it "controle de ponto (ajudante número em slider): o range leva o balão com o valor e a unidade e envia ao soltar" do
    post "/locais/#{site.id}/helpers", params: { tipo: "number", helper: { name: "Alvo", min: "0", max: "50", step: "1", mode: "slider", unit: "°C" } }
    alvo = within(tenant) { Point.order(:created_at).last }
    expect(alvo.helper_type).to be_present
    [ "/pontos/#{alvo.id}", "/locais/#{site.id}/helpers" ].each do |path|
      get path
      field = doc.at_css("#v_#{alvo.id}").ancestors(".ss-range-field").first
      input = expect_bubble(field)
      expect(field.at_css(".ss-range-bubble").text.squish).to eq("0 °C")
      expect(field["data-ss-range-submit-value"]).to eq("release")
      expect(input.ancestors("form").first["action"]).to eq("/pontos/#{alvo.id}/comando")
    end
  end

  it "slider do recurso do painel: balão ligado; o range do tile (fill) fica sem" do
    d = within(tenant) do
      Dashboard.ensure_for(site).first.tap do |b|
        b.update!(auto: false, definition: { "schema_version" => 1, "views" => [ { "id" => "v1", "title" => "Início", "sections" => [
          { "id" => "s1", "widgets" => [ { "id" => "w1", "type" => "tile", "bind" => dimmer.id, "features" => %w[brightness] } ] }
        ] } ] })
      end
    end
    get "/", params: { dashboard_id: d.id }
    feature = doc.at_css("#f_w1_brightness")
    expect(feature).to be_present
    field = feature.ancestors(".ss-range-field").first
    expect_bubble(field)
    expect(field.at_css(".ss-range-bubble").text.squish).to eq("40%")
    expect(field["data-ss-range-submit-value"]).to eq("release")
    # Os ranges de barra cheia (variant: :fill) não ganham o balão.
    doc.css(".ss-range-field.is-fill").each { |f| expect(f.at_css(".ss-range-bubble")).to be_nil }
  end

  it "tema do painel: desfoque e escurecer com balão, sem envio automático" do
    d = within(tenant) { Dashboard.ensure_for(site).first }
    get "/paineis/#{d.id}/editar", params: { ajustes: "aparencia" }
    %w[theme[blur] theme[dim]].each do |name|
      input = doc.at_css(%(input[type=range][name="#{name}"]))
      expect(input).to be_present, "falta o range #{name}"
      field = input.ancestors(".ss-range-field").first
      expect_bubble(field)
      expect(field["data-ss-range-submit-value"]).to be_nil
    end
  end
end
