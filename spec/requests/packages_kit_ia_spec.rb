require "rails_helper"

# "Sugerir com IA" no de-para do kit (issues#151): Packages::KitSuggest com a
# IA da instalação (provedor falso, sem rede), o botão na prévia da web (e no
# app pela tela do servidor) e o `ai_suggest` da API. A IA só escolhe entre as
# opções de cada papel; nada é gravado.
RSpec.describe "Pacotes: kit com sugestão pela IA" do
  let(:user) { create(:user, role: "owner") }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let(:secret) { { "ip" => "192.168.1.77", "local_key" => "chave-secreta-77", "token" => "tok-123" } }
  # Nomes genéricos: a sugestão pelo nome só acha o "Portão".
  let!(:gate) { within(tenant) { create(:point, site: site, device: create(:device, site: site, name: "Garagem"), name: "Portão", capability: "contact", value: false) } }
  let!(:sensor) do
    within(tenant) do
      create(:point, site: site, device: create(:device, site: site, name: "Sensor 1", address: secret), name: "Contato", key: "sensor_1",
                     capability: "contact", value: true, address: secret)
    end
  end
  let!(:plug3) { within(tenant) { create(:point, site: site, device: create(:device, site: site, name: "Tomada 3 192.168.1.78", address: secret), name: "Tomada 3", key: "tomada_3", capability: "onoff", value: false) } }
  let!(:plug4) { within(tenant) { create(:point, site: site, device: create(:device, site: site, name: "Tomada 4"), name: "Tomada 4", key: "tomada_4", capability: "onoff", value: true) } }
  let(:kit) { JSON.parse(file_fixture("kit_casa_portao_piscina_cameras.json").read) }
  let(:url) { "https://exemplo.com/kit.json" }

  before { stub_request(:get, url).to_return(body: kit.to_json) }

  def sign_in(u = user) = post("/entrar", params: { email: u.email, password: "12345678" })

  # Provedor de IA falso (sem rede), registrado como plugin. O bloco recebe o prompt e devolve a resposta;
  # `seen` guarda o que foi pedido.
  def fake_ai!(capabilities: %i[text structured], error: nil, &reply)
    seen = []
    klass = Class.new(Ai::Providers::Base) do
      describe key: "eco", label: "Eco de teste", default_model: "eco-1", capabilities: capabilities, key_required: false
      define_method(:complete) do |model:, system:, user:, schema:, **opts|
        seen << { system: system, user: user, schema: schema, opts: opts }
        raise error if error

        Ai::Providers::Base::Result.new(data: reply.call(user), usage: { input: 10, output: 5 })
      end
    end
    stub_const("Ai::Providers::Eco", klass)
    stub_const("Ai::PROVIDERS", Ai::PROVIDERS + %w[Eco])
    within(tenant) { AiAccount.find_or_create_by!(provider: "eco") }
    seen
  end

  # A referência curta (p1, p2…) que o pedido deu ao ponto com esse nome.
  def ref(prompt, name) = prompt.lines.find { |l| l.include?(" | #{name}") }.to_s[/\A([pa]\d+) \|/, 1]

  def suggest = within(tenant) { Packages::KitSuggest.call(Packages.kit(site, kit)) }
  def calls = within(tenant) { AiCall.where(source: "kit").pluck(:status) }

  describe "Packages::KitSuggest" do
    around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

    it "aplica a escolha válida com origem ia; null mantém a sugestão por palavras" do
      seen = fake_ai! { |prompt| { "portao" => nil, "bomba" => ref(prompt, "Tomada 3"), "cameras" => nil } }
      k = within(tenant) { Packages.kit(site, kit) }
      expect(k.values["bomba"]).to be_nil # nome genérico: a sugestão pelo nome não acha a bomba
      expect(k.origin(k.roles.first)).to eq("palavras")

      result = within(tenant) { Packages::KitSuggest.call(k) }
      expect(result.picks).to eq("bomba" => plug3.id)
      expect(result.notice).to be_nil
      k.ai = result.picks
      expect(k.values).to include("portao" => gate.id, "bomba" => plug3.id)
      by_key = k.payload.index_by { |f| f["key"] }
      expect(by_key["bomba"]).to include("value" => plug3.id, "origin" => "ia")
      expect(by_key["portao"]).to include("value" => gate.id, "origin" => "palavras")
      expect(by_key["cameras"]["origin"]).to be_nil
      expect(calls).to eq(%w[ok])
      expect(seen.first[:schema]).to include(required: %w[portao bomba]) # cameras sem opção não vai
      expect(seen.first[:opts]).to include(timeout: 30)
      expect(within(tenant) { [ Package.count, Command.count ] }).to eq([ 0, 0 ])
    end

    it "papel points: aceita a lista de refs, descarta o que não é opção e corta em MAX_POINTS" do
      cams = (1..10).map { |i| create(:point, site: site, device: create(:device, site: site, name: "Canal #{i}"), name: "Canal #{i}", key: "canal_#{i}", capability: "stream") }
      seen = fake_ai! { |prompt| { "cameras" => cams.reverse.map { |c| ref(prompt, c.name) } + [ "p999", ref(prompt, "Tomada 3") ] } }
      result = suggest
      expect(result.picks.keys).to eq(%w[cameras])
      expect(result.picks["cameras"]).to eq(cams.reverse.first(Packages::Kit::MAX_POINTS).map(&:id))
      expect(seen.first[:schema][:properties]["cameras"]).to include(type: %w[array null])
    end

    it "descarta ref fora das opções do papel e texto solto; sem escolha válida, avisa" do
      fake_ai! { |prompt| { "portao" => ref(prompt, "Tomada 4"), "bomba" => "p999", "cameras" => [ "x" ] } }
      result = suggest
      expect(result.picks).to eq({})
      expect(result.notice).to include("não achou")
      k = within(tenant) { Packages.kit(site, kit, nil, nil, ai: { "portao" => plug4.id, "bomba" => sensor.id }) } # id cru também passa pelo filtro
      expect(k.values).to include("portao" => gate.id, "bomba" => nil)
    end

    it "o pedido leva papéis e nomes, cada ponto uma vez, sem endereço, IP, chave nem valor" do
      seen = fake_ai! { |_prompt| {} }
      suggest
      prompt = seen.first[:user]
      expect(prompt).to include("Kit: Casa com portão, piscina e câmeras", "papel portao: Portão", "obrigatório", "filtro: capability=contact,gate", "Tomada 3")
      expect(prompt.scan(/^p\d+ \| /).size).to eq(4) # 4 pontos, cada um uma vez (Tomada 3 e 4 só no papel bomba)
      expect(prompt).not_to include("192.168.1.77", "192.168.1.78", "chave-secreta-77", "tok-123", "local_key", "address")
      Sensitive::KEYS.each { |k| expect(prompt).not_to match(/\b#{Regexp.escape(k)}\s*[=:]/) }
      expect(prompt).not_to match(/valor|value/i)
      expect(seen.first[:system]).to include("null")
    end

    it "provedor sem saída estruturada: o formato vai no texto e a resposta em texto é lida" do
      seen = fake_ai!(capabilities: %i[text]) { |prompt| "Claro: {\"bomba\": \"#{ref(prompt, 'Tomada 4')}\"} pronto" }
      expect(suggest.picks).to eq("bomba" => plug4.id)
      expect(seen.first[:schema]).to be_nil
      expect(seen.first[:user]).to include("Formato: {")

      fake_ai!(capabilities: %i[text]) { |_prompt| "não sei" }
      expect(suggest.notice).to include("formato inesperado")
    end

    it "sem conta de IA, limite estourado, falha do provedor e local na sombra: papéis como estavam e aviso" do
      expect(within(tenant) { Packages::KitSuggest.available?(site) }).to be false
      expect(suggest).to have_attributes(picks: {}, notice: include("Sem IA de texto"))
      expect(calls).to eq([])

      fake_ai! { |_prompt| raise "não devia chamar" }
      within(tenant) do
        site.tenant.update!(settings: tenant.settings.to_h.merge("ai" => { "limit_calls" => 1 }))
        AiCall.create!(source: "pergunta", provider: "eco", model: "eco-1", status: "ok")
      end
      expect(suggest.notice).to include("Limite mensal")
      expect(calls).to eq(%w[blocked])

      within(tenant) { site.tenant.update!(settings: tenant.settings.to_h.merge("ai" => {})) }
      fake_ai!(error: Ai::Client::Error.new("caiu", detail: "HTTP 500"))
      expect(suggest.notice).to include("não respondeu")
      expect(calls).to eq(%w[blocked error])

      result = within(tenant) { Shadow.within(site_id: site.id) { Packages::KitSuggest.call(Packages.kit(site, kit)) } }
      expect(result.notice).to include("sombra")
      expect(within(tenant) { [ Package.count, Command.count ] }).to eq([ 0, 0 ])
    end
  end

  describe "web" do
    before { sign_in }

    it "sem IA, a prévia fica como na parte 1 (sem o botão)" do
      post "/locais/#{site.id}/pacotes/previa", params: { url: url }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Refazer o plano")
      expect(response.body).not_to include("Sugerir com IA", "ai_suggest")
    end

    it "com IA: o botão ocupado ao enviar, a sugestão marcada com o selo e nada gravado" do
      fake_ai! { |prompt| { "portao" => ref(prompt, "Contato"), "bomba" => ref(prompt, "Tomada 3"), "cameras" => nil } }
      post "/locais/#{site.id}/pacotes/previa", params: { url: url }
      doc = Nokogiri::HTML(response.body)
      button = doc.at_css("button[name='ai_suggest']")
      expect(button.text.strip).to eq("Sugerir com IA")
      expect(button["data-controller"]).to include("ss-busy")
      expect(button["data-ss-busy-label-value"]).to eq("Pedindo à IA…")
      submits = doc.css("form[action='/locais/#{site.id}/pacotes/previa'] button[type='submit']").map { |b| b.text.strip }
      expect(submits.first).to eq("Refazer o plano") # o Enter aciona o Refazer, nunca a IA
      expect(response.body).not_to include("Sugerido pela IA")

      post "/locais/#{site.id}/pacotes/previa", params: { url: url, fields_sent: "1", fields: { portao: gate.id, bomba: "" }, ai_suggest: "1" }
      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css("select[name='fields[portao]'] option[selected]")["value"]).to eq(sensor.id) # a IA troca o que estava
      expect(doc.at_css("select[name='fields[bomba]'] option[selected]")["value"]).to eq(plug3.id)
      expect(doc.css(".ss-badge").map { |b| b.text.strip }.count("Sugerido pela IA")).to eq(2)
      expect(response.body).to include("A IA sugeriu 2 papéis. Confira os marcados antes de instalar.", "Instalar não aciona nada")
      expect(doc.at_css("input[name='ai_marks[bomba]']")["value"]).to eq(plug3.id)
      expect(within(tenant) { [ Package.count, Command.count ] }).to eq([ 0, 0 ])

      # Refazer o plano sem trocar: o selo continua; trocado pela pessoa, some.
      post "/locais/#{site.id}/pacotes/previa", params: { url: url, fields_sent: "1", fields: { portao: gate.id, bomba: plug3.id },
                                                          ai_marks: { portao: sensor.id, bomba: plug3.id } }
      expect(Nokogiri::HTML(response.body).css(".ss-badge").map { |b| b.text.strip }.count("Sugerido pela IA")).to eq(1)
      expect(calls).to eq(%w[ok])
    end

    it "papel points: o selo continua ao refazer o plano com os checkboxes em outra ordem" do
      cams = within(tenant) { (1..3).map { |i| create(:point, site: site, device: create(:device, site: site, name: "Canal #{i}"), name: "Canal #{i}", key: "canal_#{i}", capability: "stream") } }
      fake_ai! { |prompt| { "cameras" => cams.reverse.map { |c| ref(prompt, c.name) } } }
      post "/locais/#{site.id}/pacotes/previa", params: { url: url, fields_sent: "1", fields: { portao: gate.id, cameras: [ "" ] }, ai_suggest: "1" }
      mark = Nokogiri::HTML(response.body).at_css("input[name='ai_marks[cameras]']")["value"]
      expect(mark).to eq(cams.map(&:id).sort.join(","))

      post "/locais/#{site.id}/pacotes/previa", params: { url: url, fields_sent: "1", fields: { portao: gate.id, cameras: cams.map(&:id) },
                                                          ai_marks: { cameras: cams.reverse.map(&:id).join(",") } }
      expect(Nokogiri::HTML(response.body).css(".ss-badge").map { |b| b.text.strip }).to include("Sugerido pela IA")
    end

    it "falha do provedor: aviso perto do botão, sem erro 500, papéis como estavam" do
      fake_ai!(error: Ai::Client::Error.new("caiu"))
      post "/locais/#{site.id}/pacotes/previa", params: { url: url, fields_sent: "1", fields: { portao: gate.id, bomba: plug4.id }, ai_suggest: "1" }
      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css("#kit-ai").text).to include("A IA não respondeu agora")
      expect(doc.at_css("select[name='fields[bomba]'] option[selected]")["value"]).to eq(plug4.id)
      expect(doc.css(".ss-badge").map(&:text).join).not_to include("Sugerido pela IA")
    end

    it "no app pela tela do servidor: o botão Sugerir com IA vem como envio do formulário" do
      fake_ai! { |prompt| { "bomba" => ref(prompt, "Tomada 4") } }
      app = ->(fields) { post("/api/v1/screen", params: { path: "/locais/#{site.id}/pacotes/previa", method: "post", fields: fields }, headers: auth_headers(user), as: :json) }
      app.([ [ "url", url ] ])
      blocks = response.parsed_body.dig("data", "page").to_json
      expect(blocks).to include("Sugerir com IA", "\"name\":\"ai_suggest\"")
      app.([ [ "url", url ], [ "fields_sent", "1" ], [ "fields[portao]", gate.id ], [ "fields[bomba]", "" ], [ "ai_suggest", "1" ] ])
      expect(response.parsed_body.dig("meta", "status")).to eq(200)
      page = response.parsed_body.dig("data", "page").to_json
      expect(page).to include("Sugerido pela IA", "\"value\":\"#{plug4.id}\"")
    end
  end

  describe "API" do
    let(:headers) { auth_headers(user) }

    it "ai_suggest: o valor já preenchido e a origem de cada papel; sem pedir, origem por palavras e ai_notice nulo" do
      post "/api/v1/sites/#{site.id}/packages/preview", params: { url: url }, headers: headers, as: :json
      expect(data["ai_notice"]).to be_nil
      expect(data["fields"].to_h { |f| [ f["key"], f["origin"] ] }).to eq("portao" => "palavras", "bomba" => nil, "cameras" => nil)
      expect(data["fields"].first.keys).to include("key", "label", "hint", "kind", "required", "suggestion", "value", "attention", "options", "origin")

      fake_ai! { |prompt| { "portao" => nil, "bomba" => ref(prompt, "Tomada 3"), "cameras" => nil } }
      post "/api/v1/sites/#{site.id}/packages/preview", params: { url: url, ai_suggest: true }, headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(data["ai_notice"]).to be_nil
      expect(data["fields"].to_h { |f| [ f["key"], [ f["value"], f["origin"] ] ] }).to eq("portao" => [ gate.id, "palavras" ], "bomba" => [ plug3.id, "ia" ], "cameras" => [ nil, nil ])
      expect(data["errors"]).to eq([])
      expect(within(tenant) { [ Package.count, Command.count ] }).to eq([ 0, 0 ])

      post "/api/v1/sites/#{site.id}/packages/preview", params: { url: url, fields: { portao: gate.id, bomba: plug4.id } }, headers: headers, as: :json
      expect(data["fields"].to_h { |f| [ f["key"], f["origin"] ] }).to include("portao" => nil, "bomba" => nil) # vieram da pessoa
    end

    it "sem conta de IA: 200 com a sugestão por palavras e o aviso" do
      post "/api/v1/sites/#{site.id}/packages/preview", params: { url: url, ai_suggest: true }, headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(data["ai_notice"]).to include("Sem IA de texto")
      expect(data["fields"].find { |f| f["key"] == "portao" }).to include("value" => gate.id, "origin" => "palavras")
    end

    it "limite estourado: 200, AiCall blocked e o aviso" do
      fake_ai! { |_prompt| {} }
      within(tenant) do
        tenant.update!(settings: tenant.settings.to_h.merge("ai" => { "limit_calls" => 1 }))
        AiCall.create!(source: "pergunta", provider: "eco", model: "eco-1", status: "ok")
      end
      post "/api/v1/sites/#{site.id}/packages/preview", params: { url: url, ai_suggest: true }, headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(data["ai_notice"]).to include("Limite mensal")
      expect(calls).to eq(%w[blocked])
    end

    it "permissão como a prévia: sem papel no local 404, abaixo de técnico 403" do
      fake_ai! { |_prompt| raise "não devia chamar" }
      outsider = create(:user, role: "owner")
      post "/api/v1/sites/#{site.id}/packages/preview", params: { url: url, ai_suggest: true }, headers: auth_headers(outsider), as: :json
      expect(response).to have_http_status(:not_found)

      # Fora do modo cliente (issues#126: membro sem técnico em nenhum local vê 404 na API toda).
      resident = within(tenant) { create(:user, tenant: tenant, role: "member").tap { |u| create(:site_membership, site: site, user: u, role: "resident") } }
      modo_completo!(resident)
      post "/api/v1/sites/#{site.id}/packages/preview", params: { url: url, ai_suggest: true }, headers: auth_headers(resident), as: :json
      expect(response).to have_http_status(:forbidden)
      expect(calls).to eq([])
    end
  end
end
