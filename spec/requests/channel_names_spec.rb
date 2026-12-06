require "rails_helper"

# Canal sem nome (issues#121): o reparo "Dar nome" na Saúde dos aparelhos (web e
# app pelo AppScreen) e os nomes por canal na adoção da integração.
RSpec.describe "Nomes dos canais" do
  let(:user) { create(:user, role: "owner") }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Teste Casa") } }
  let!(:sala) { within(tenant) { create(:area, site: site, name: "Sala") } }
  let!(:device) { within(tenant) { create(:device, site: site, area: sala, name: "Interruptor da sala", driver: "tuya_local", status: "online", last_seen_at: Time.current) } }
  let!(:ch) do
    within(tenant) { (1..3).map { |n| create(:point, device: device, site: site, name: "Interruptor #{n}", capability: "onoff", address: { "dps" => n.to_s }) } }
  end

  def sign_in(u = user) = post("/entrar", params: { email: u.email, password: "12345678" })
  def ref(p) = "channel_no_name:#{p.id}"
  def fix!(p, name) = post("/saude-aparelhos/reparar", params: { site_id: site.id, ref: ref(p), fix: "name_point", name: name })

  describe "Saúde dos aparelhos (web)" do
    before { sign_in }

    it "mostra o achado com a pergunta e a sugestão; salvar grava, avisa e o achado some" do
      get "/saude-aparelhos", params: { site_id: site.id }
      expect(response.body).to include("Canal sem nome", 'data-group="channel_no_name"', "data-finding=\"#{ref(ch[2])}\"", 'data-fix="name_point"',
                                       "O que este botão acende?", 'value="Sala 3"', 'maxlength="60"')

      fix!(ch[2], "Lustre")
      expect(response).to redirect_to("/saude-aparelhos?site_id=#{site.id}")
      expect(flash[:notice]).to eq("Nome salvo: Lustre.")
      expect(within(tenant) { ch[2].reload.name }).to eq("Lustre")
      follow_redirect!
      expect(response.body).not_to include("data-finding=\"#{ref(ch[2])}\"")
      expect(response.body).to include("data-finding=\"#{ref(ch[1])}\"")
    end

    it "ponto exposto à Alexa: a mensagem de salvo pede nova descoberta" do
      within(tenant) { ch[0].update!(alexa_exposed: true) }
      fix!(ch[0], "Arandela")
      expect(flash[:notice]).to eq("Nome salvo: Arandela. Peça à Alexa para descobrir aparelhos para ela usar o nome novo.")
    end

    it "erro de validação: volta com a mensagem no campo e o valor digitado" do
      fix!(ch[1], "Interruptor 9")
      expect(response).to have_http_status(:unprocessable_content)
      html = Nokogiri::HTML(response.body)
      field = html.at_css("form[data-fix='name_point'] input[name='name'][value='Interruptor 9']")
      expect(field["aria-invalid"]).to eq("true")
      expect(html.at_css("##{field['id']}_error").text).to include("nome de fábrica")
      expect(field.ancestors(".ss-field").first["class"]).to include("is-invalid")

      long = "a" * 61
      fix!(ch[1], long)
      expect(response.body).to include("Use até 60 caracteres.", "value=\"#{long}\"")
      fix!(ch[1], "")
      expect(response.body).to include("Escreva o que este botão acende.")
      expect(within(tenant) { ch[1].reload.name }).to eq("Interruptor 2")
    end

    it "morador (sem cadastro) não dá nome" do
      member = create(:user, tenant: tenant, role: "member")
      within(tenant) { create(:site_membership, site: site, user: member, role: "resident") }
      sign_in(member)
      fix!(ch[0], "Lustre")
      expect(within(tenant) { ch[0].reload.name }).to eq("Interruptor 1")
    end
  end

  describe "página do aparelho e do ponto" do
    before { sign_in }

    it "canal nomeado mostra o nome dado e o técnico como detalhe" do
      within(tenant) { ch[2].update!(name: "Lustre") }
      get "/dispositivos/#{device.id}"
      expect(response.body).to include("Lustre", "dp 3")
      get "/pontos/#{ch[2].id}"
      expect(response.body).to include("<h1", "Lustre", "Nome técnico: dp 3")
    end
  end

  describe "adoção" do
    let!(:integration) do
      entries = [ { "id" => "d1", "kind" => "tuya_local", "name" => "Interruptor 3 botões", "room" => "Varanda", "secret" => "k",
                    "points" => [ { "name" => "Interruptor 1", "capability" => "onoff", "address" => { "dps" => "1" } },
                                  { "name" => "Interruptor 2", "capability" => "onoff", "address" => { "dps" => "2" } },
                                  { "name" => "Interruptor 3", "capability" => "onoff", "address" => { "dps" => "3" } },
                                  { "name" => "Potência", "capability" => "measure", "address" => { "dps" => "19" } } ] },
                  { "id" => "d2", "kind" => "tuya_local", "name" => "Tomada", "secret" => "k2",
                    "points" => [ { "name" => "Liga/desliga", "capability" => "onoff", "address" => { "dps" => "1" } } ] } ]
      within(tenant) { site.integrations.create!(driver: "tuya", name: "Smart Life", status: "ok", inventory: entries.to_json) }
    end

    before do
      allow(Integrations::TuyaPlugin).to receive(:refresh)
      sign_in
    end

    def names_of(id) = within(tenant) { site.devices.find_by!(external_id: id).points.order(:name).pluck(:name) }

    it "mostra um campo por canal de fábrica, com a sugestão pelo cômodo" do
      get "/integracoes/#{integration.id}/encontrados"
      html = Nokogiri::HTML(response.body)
      fields = html.css("[data-channel-names] input[name^='channel[']")
      expect(fields.map { |f| [ f["name"], f["value"] ] }).to eq([ [ "channel[d1][dps-1]", "Varanda 1" ], [ "channel[d1][dps-2]", "Varanda 2" ], [ "channel[d1][dps-3]", "Varanda 3" ] ])
      expect(html.at_css("label[for='#{fields.first['id']}']").text).to include("Interruptor 1")
      expect(response.body).to include("O que cada botão acende?")
    end

    it "adicionar selecionados com nomes: válido grava, em branco e inválido ficam com o de fábrica" do
      post "/integracoes/#{integration.id}/adicionar",
           params: { pick: [ "d1" ], area: { "d1" => "new:Varanda" }, channel: { "d1" => { "dps-1" => "Lustre", "dps-2" => "", "dps-3" => "x" * 61 } } }
      expect(response).to redirect_to("/locais/#{site.id}/dispositivos?integracao=#{integration.id}")
      expect(names_of("d1")).to eq([ "Interruptor 2", "Interruptor 3", "Lustre", "Potência" ])
      lustre = within(tenant) { site.points.find_by!(name: "Lustre") }
      expect(lustre.address).to eq("dps" => "1")
      expect(within(tenant) { Diagnostics.run(site).count { |f| f.rule.key == "channel_no_name" && f.device.external_id == "d1" } }).to eq(2)
    end

    it "adicionar todos com nomes e sem nomes" do
      post "/integracoes/#{integration.id}/adicionar", params: { all: "1", channel: { "d1" => { "dps-1" => "A", "dps-2" => "B", "dps-3" => "C" } } }
      expect(names_of("d1")).to eq(%w[A B C Potência])
      expect(names_of("d2")).to eq([ "Liga/desliga" ])
    end

    it "sem nomes: tudo com o nome de fábrica" do
      post "/integracoes/#{integration.id}/adicionar", params: { all: "1" }
      expect(names_of("d1")).to eq([ "Interruptor 1", "Interruptor 2", "Interruptor 3", "Potência" ])
    end
  end

  describe "no app (AppScreen)" do
    def screen(path) = get("/api/v1/screen", params: { path: path }, headers: auth_headers(user))
    def submit(path, fields) = post("/api/v1/screen", params: { path: path, method: "post", fields: fields }, headers: auth_headers(user), as: :json)
    def page = response.parsed_body.dig("data", "page")
    def walk(blocks, &) = blocks.each { |b| yield b; walk(Array(b["c"]), &); walk(Array(b["rows"]).flatten, &) if b["rows"] }
    def all_blocks = [].tap { |out| walk(page["blocks"] + page["actions"].to_a) { |b| out << b } }

    it "o reparo vira campo de texto e o envio grava; o erro volta no campo" do
      screen("/saude-aparelhos?site_id=#{site.id}")
      field = all_blocks.find { |b| b["t"] == "field" && b["name"] == "name" && b["value"] == "Sala 3" }
      expect(field).to include("kind" => "text", "label" => "O que este botão acende?", "required" => true)
      form = all_blocks.find { |b| b["t"] == "form" && b["action"].to_s.include?("/saude-aparelhos/reparar") && b.to_s.include?(ref(ch[2])) }
      expect(form).to be_present

      submit("/saude-aparelhos/reparar?site_id=#{site.id}", [ [ "ref", ref(ch[2]) ], [ "fix", "name_point" ], [ "name", "Interruptor 7" ] ])
      bad = all_blocks.find { |b| b["t"] == "field" && b["name"] == "name" && b["value"] == "Interruptor 7" }
      expect(bad["hint"]).to include("nome de fábrica")

      submit("/saude-aparelhos/reparar?site_id=#{site.id}", [ [ "ref", ref(ch[2]) ], [ "fix", "name_point" ], [ "name", "Lustre" ] ])
      expect(page["flash"]).to include(a_hash_including("text" => "Nome salvo: Lustre."))
      expect(within(tenant) { ch[2].reload.name }).to eq("Lustre")
    end

    it "os campos por canal da adoção viram blocos field e o envio adota com os nomes" do
      within(tenant) do
        site.integrations.create!(driver: "tuya", name: "Smart Life", status: "ok", inventory: [
          { "id" => "d9", "kind" => "tuya_local", "name" => "Duplo", "room" => "Sala", "secret" => "k",
            "points" => [ { "name" => "Interruptor 1", "capability" => "onoff", "address" => { "dps" => "1" } },
                          { "name" => "Interruptor 2", "capability" => "onoff", "address" => { "dps" => "2" } } ] }
        ].to_json)
      end
      allow(Integrations::TuyaPlugin).to receive(:refresh)
      integration = within(tenant) { site.integrations.sole }
      screen("/integracoes/#{integration.id}/encontrados")
      fields = all_blocks.select { |b| b["t"] == "field" && b["name"].to_s.start_with?("channel[") }
      expect(fields.map { |f| [ f["name"], f["kind"], f["label"], f["value"] ] }).to eq([ [ "channel[d9][dps-1]", "text", "Interruptor 1", "Sala 1" ],
                                                                                        [ "channel[d9][dps-2]", "text", "Interruptor 2", "Sala 2" ] ])
      submit("/integracoes/#{integration.id}/adicionar", [ [ "all", "1" ], [ "channel[d9][dps-1]", "Pendente" ], [ "channel[d9][dps-2]", "Bancada" ] ])
      expect(within(tenant) { site.devices.find_by!(external_id: "d9").points.order(:name).pluck(:name) }).to eq(%w[Bancada Pendente])
    end
  end
end
