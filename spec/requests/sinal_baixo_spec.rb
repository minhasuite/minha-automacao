require "rails_helper"

# issues#400: lista do painel por sinal fraco do aparelho (`signal_below` em %, LQI × 100 / 255), um ponto por
# aparelho (`per_device`), ordem por sinal e por área (até duas chaves) e o modo sinal da lista automática.
RSpec.describe "Sinal baixo nas consultas do painel" do
  let(:user) { create(:user) }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let!(:varanda) { within(tenant) { Area.create!(site: site, name: "Varanda") } }
  let!(:sala) { within(tenant) { Area.create!(site: site, name: "Sala") } }
  let!(:roma) { zigbee("Roma", 33, area: varanda, points: 3) }       # 13%
  let!(:caliandra) { zigbee("Caliandra", 56, area: varanda) }        # 22%
  let!(:sofa) { zigbee("Sofá", 90, area: sala) }                      # 35%
  let!(:forte) { zigbee("Forte", 200, area: sala) }                   # 78%
  let!(:sem_mesh) { zigbee("Wi-Fi", nil, area: sala) }
  let!(:solto) { zigbee("Solto", 20) }                                 # 8%, sem área

  def zigbee(name, lqi, area: nil, points: 1)
    within(tenant) do
      address = lqi.nil? ? { "topic" => "zigbee2mqtt/#{name}" } : { "topic" => "zigbee2mqtt/#{name}", "mesh" => { "lqi" => lqi, "lqi_at" => 3.days.ago.iso8601 } }
      d = create(:device, site: site, area: area, name: name, driver: "mqtt", address: address)
      Array.new(points) { |i| create(:point, device: d, name: "#{name} #{i}", key: "sinal_#{d.id.to_s.delete("-")}.p#{i}", capability: "measure", value: i) }
    end
  end

  def query(q) = within(tenant) { Points::Query.new(site).call(q) }
  def devices(list) = list.map { |p| p.device.name }

  describe "Points::Query" do
    it "signal_below: entra o aparelho abaixo de N%; sem LQI, oculto e removido ficam de fora" do
      expect(Points::Query.signal(roma.first)).to eq(13)
      expect(devices(query("signal_below" => 50)).uniq).to contain_exactly("Roma", "Caliandra", "Sofá", "Solto")
      expect(devices(query("signal_below=14")).uniq).to contain_exactly("Roma", "Solto")
      expect(query("signal_below" => "abc")).to be_empty
      within(tenant) do
        roma.first.update!(hidden: true)
        caliandra.first.device.update!(removed_at: Time.current)
      end
      expect(devices(query("signal_below" => 50))).to contain_exactly("Roma", "Roma", "Sofá", "Solto")
      expect(within(tenant) { Points::Query.new(site).match?(forte.first, { "signal_below" => 50 }) }).to be(false)
      expect(within(tenant) { Points::Query.new(site).match?(sofa.first, { "signal_below" => 50 }) }).to be(true)
    end

    it "per_device: um ponto por aparelho, antes do limit; outro valor = desligado" do
      expect(devices(query("signal_below" => 50, "per_device" => true))).to contain_exactly("Roma", "Caliandra", "Sofá", "Solto")
      expect(devices(query("signal_below" => 50, "per_device" => "1", "sort" => "signal", "limit" => 2))).to eq(%w[Solto Roma])
      expect(query("signal_below" => 50, "per_device" => "não").size).to eq(6)
      expect(query("signal_below" => 50).size).to eq(6)
    end

    it "ordem por sinal (sem sinal no fim, também no -signal), por área e com duas chaves" do
      all = { "per_device" => true }
      expect(devices(query(all.merge("sort" => "signal")))).to eq(%w[Solto Roma Caliandra Sofá Forte Wi-Fi])
      expect(devices(query(all.merge("sort" => "-signal")))).to eq(%w[Forte Sofá Caliandra Roma Solto Wi-Fi])
      expect(devices(query(all.merge("sort" => "area,signal")))).to eq(%w[Sofá Forte Wi-Fi Roma Caliandra Solto])
      expect(devices(query(all.merge("sort" => "-area,signal")))).to eq(%w[Roma Caliandra Sofá Forte Wi-Fi Solto])
      # Chave desconhecida é ignorada; as ordens antigas seguem iguais.
      expect(devices(query(all.merge("sort" => "xyz,signal")))).to eq(%w[Solto Roma Caliandra Sofá Forte Wi-Fi])
      names = query("sort" => "name").map(&:name)
      expect(names).to eq(names.sort_by(&:downcase))
      expect(query("sort" => "-name").map(&:name)).to eq(names.reverse)
      expect(query("sort" => "-value").first.value).to eq(2)
    end
  end

  describe "lista automática em modo sinal" do
    let(:dashboard) { within(tenant) { Dashboard.ensure_for(site).first } }
    let(:widget) { { "id" => "sb", "type" => "query_list", "query" => { "signal_below" => 50, "per_device" => true, "sort" => "area,signal" } } }

    def defn(*widgets) = { "schema_version" => 1, "views" => [ { "id" => "m", "title" => "Manutenção", "sections" => [ { "id" => "s", "widgets" => widgets } ] } ] }
    def resolved(*widgets) = within(tenant) { Dashboards::Resolver.new(dashboard, role: "owner", definition: defn(*widgets)).call }
    def data(w) = resolved(w).dig("views", 0, "sections", 0, "widgets", 0, "data")

    it "manda %, tom e área de cada linha; sem o modo o data fica igual" do
      d = data(widget)
      expect(d["point_ids"].map { |id| within(tenant) { Point.find(id).device.name } }).to eq(%w[Sofá Roma Caliandra Solto])
      expect(d["signal"][roma.first.id]).to eq("pct" => 13, "tone" => "danger", "area" => "Varanda")
      expect(d["signal"][sofa.first.id]).to eq("pct" => 35, "tone" => "warn", "area" => "Sala")
      expect(d["signal"][solto.first.id]).to eq("pct" => 8, "tone" => "danger", "area" => nil)

      ordered = data(widget.merge("query" => { "capability" => "measure", "sort" => "-signal", "per_device" => true }))
      expect(ordered["signal"][forte.first.id]).to eq("pct" => 78, "tone" => "success", "area" => "Sala")
      expect(ordered["signal"]).not_to have_key(sem_mesh.first.id)

      plain = data(widget.merge("query" => { "capability" => "measure" }))
      expect(plain.keys).to contain_exactly("point_ids", "count")
      expect(resolved(widget)["points"][roma.first.id].keys).not_to include("signal", "pct")
    end

    it "com `or`: o modo vale pela consulta extra e o per_device da primeira vale para a soma" do
      w = { "id" => "sb", "type" => "query_list", "query" => { "quality" => "unavailable", "per_device" => true }, "or" => [ { "signal_below" => 50 } ] }
      d = data(w)
      expect(d["point_ids"].size).to eq(4)
      expect(d["signal"].keys).to match_array(d["point_ids"])
    end

    it "schema e lint aceitam signal_below e per_device; o painel publica sem erro nem aviso" do
      definition = defn({ "id" => "ss", "type" => "query_list", "query" => { "quality" => "unavailable,error" } },
                        { "id" => "sb", "type" => "query_list", "query" => { "signal_below" => 50, "per_device" => true, "sort" => "area,signal" } })
      within(tenant) { site.points.first.update!(quality: "unavailable") }
      expect(Dashboards::Schema.errors(definition)).to eq([])
      props = Dashboards::JsonSchema.call.dig("$defs", "query", "properties")
      expect(props.keys).to include("signal_below", "per_device")
      expect(within(tenant) { Dashboards::Lint.call(site, definition) }).to eq([])
      expect { within(tenant) { dashboard.publish!(definition) } }.not_to raise_error
      expect(within(tenant) { dashboard.reload.published.dig("views", 0, "sections", 0, "widgets", 1, "query") }).to include("signal_below" => 50)
    end
  end

  describe "web" do
    def sign_in(u = user) = post("/entrar", params: { email: u.email, password: "12345678" })
    before { sign_in }

    it "editor grava sinal abaixo, um por aparelho e a ordem; desmarcar remove; a linha mostra área e Sinal 13%" do
      d = within(tenant) { Dashboard.ensure_for(site).first }
      patch "/paineis/#{d.id}/rascunho", params: { op: "add_view", title: "Manutenção" }
      v = within(tenant) { d.reload.draft["views"].last["id"] }
      patch "/paineis/#{d.id}/rascunho", params: { op: "add_section", view_id: v, title: "Sinal baixo" }
      s = within(tenant) { d.reload.draft["views"].last["sections"].last["id"] }
      patch "/paineis/#{d.id}/rascunho", params: { op: "add_widget", target: s, view_id: v,
                                                   widget: { type: "query_list", query: { signal_below: "50", per_device: "true", sort: "area,signal" } } }
      w = within(tenant) { d.reload.draft["views"].last["sections"].last["widgets"].last }
      expect(w["query"]).to eq("signal_below" => "50", "per_device" => "true", "sort" => "area,signal")

      body = editor_page_with_forms(d, view: v)
      expect(body).to include("Sinal abaixo de (%)", "Um por aparelho", "Sinal (pior primeiro)", "Área e sinal")

      post "/paineis/#{d.id}/publicar"
      get "/paineis/#{d.id}", params: { view: v }
      expect(response.body).to include("Sinal 13%", "Roma · Varanda", "ss-badge-danger", "ss-badge-warn")
      expect(response.body).to include(">Solto<")

      patch "/paineis/#{d.id}/rascunho", params: { op: "update_widget", target: w["id"], view_id: v,
                                                   widget: { type: "query_list", query: { signal_below: "", sort: "name" } } }
      w = within(tenant) { d.reload.draft["views"].last["sections"].last["widgets"].last }
      expect(w["query"]).to eq("sort" => "name")
    end

    it "os textos novos existem nos três idiomas" do
      %i[pt-BR en es].each do |l|
        expect(I18n.t("dashboards.w.signal", n: 13, locale: l)).to match(/13%/)
        %w[signal_below per_device sorts.signal sorts.area_signal].each { |k| expect(I18n.exists?("dashboards.wf.q.#{k}", l)).to be(true) }
      end
    end
  end
end
