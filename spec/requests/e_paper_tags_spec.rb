require "rails_helper"

RSpec::Matchers.define_negated_matcher :exclude, :include

# issues#333: tela Etiquetas (web, API e app pelo AppScreen) sobre as etiquetas do driver OpenEPaperLink (issues#317).
# AP falso por WebMock: nada sai para a rede.
RSpec.describe "Etiquetas e-ink" do
  let(:owner) { create(:user, name: "Teste Dono") }
  let(:tenant) { owner.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Teste Loja") } }
  let(:base) { "http://10.0.0.9:80" }
  let(:now) { Time.zone.parse("2026-12-22 10:00") }
  let(:cafe) { { "mac" => "0000021EDE0B3B19", "alias" => "Teste Café 500 g", "hwType" => 1, "pending" => false, "lastseen" => now.to_i - 30, "batteryMv" => 2950, "updatecount" => 4, "updatelast" => now.to_i - 600 } }
  let(:leite) { { "mac" => "0000021EDE0B3B20", "alias" => "", "hwType" => 1, "pending" => false, "lastseen" => now.to_i - 30, "batteryMv" => 2400, "updatecount" => 1, "updatelast" => now.to_i - 600 } }

  let!(:ap) do
    stub_ap(cafe, leite)
    add_ap.tap do
      point(cafe["mac"], "price").report!("12,90")
      point(cafe["mac"], "applied").report!(true)
      point(leite["mac"], "applied").report!(false)
    end
  end
  let!(:upload) { stub_request(:post, "#{base}/imgupload").to_return(body: "Ok, saved") }
  let!(:tag_cmd) { stub_request(:post, "#{base}/tag_cmd").to_return(body: "Ok") }

  around { |ex| travel_to(now) { ActsAsTenant.with_tenant(tenant) { ex.run } } }

  def json_body(body) = { status: 200, body: body.to_json, headers: { "Content-Type" => "application/json" } }

  def stub_ap(*tags)
    stub_request(:get, "#{base}/get_db?pos=0").to_return(json_body("tags" => tags))
    tags.each { |t| stub_request(:get, "#{base}/get_db?mac=#{t['mac']}").to_return(json_body("tags" => [ t ])) }
    stub_request(:get, "#{base}/tagtypes/01.json").to_return(json_body("name" => "M2 2.9\"", "width" => 296, "height" => 128, "colortable" => { "white" => [ 255, 255, 255 ], "black" => [ 0, 0, 0 ], "red" => [ 255, 0, 0 ] }))
  end

  def add_ap(where = site, name: "Teste AP")
    o = Integrations::OpenEpaperLinkPlugin.setup(where, ActionController::Parameters.new(host: "10.0.0.9"))
    o.integration.update!(name: name)
    Integrations.adopt!(o.integration, o.integration.found.to_h { |e| [ e["id"], "" ] })
    o.integration
  end

  def device(mac) = Device.find_by!(external_id: mac)
  def point(mac, field) = device(mac).points.find { |p| p.address["field"] == field }
  def member(role) = create(:user, tenant: tenant, role: "member").tap { |u| within(tenant) { create(:site_membership, site: site, user: u, role: role) } }
  def sign_in(u) = post("/entrar", params: { email: u.email, password: "12345678" })
  def key(scopes, sites = [ site.id ]) = { "X-Api-Key" => ServiceApiKey.issue(owner, name: "Teste chave", scopes: scopes, site_ids: sites).last }

  # Roda os comandos e, passada a espera do debounce, o redesenho.
  def run_jobs
    perform_enqueued_jobs(only: ExecuteCommandJob)
    travel 3.seconds
    perform_enqueued_jobs(only: OpenEpaperLinkRedrawJob, at: Time.current)
  end

  describe "web" do
    it "lista as etiquetas do local com prévia, situação, bateria e MAC para o dono; a entrada fica no menu" do
      sign_in(owner)
      get "/etiquetas"
      expect(response).to have_http_status(:ok)
      body = response.body
      expect(body).to include("Teste Café 500 g", cafe["mac"], leite["mac"], "12,90", "Aplicada", "Aguardando a etiqueta", "2,95 V", "Bateria baixa")
      expect(body).to include(%(href="/etiquetas")) # menu lateral
      doc = Nokogiri::HTML(body)
      expect(doc.css("turbo-frame[id^=etiqueta_] .ss-card img[loading=lazy]").size).to eq(2)
      expect(doc.css("form[action='/etiquetas/#{device(cafe['mac']).id}'] input[name='etiqueta[price]']")).to be_present

      get doc.at_css("img")["src"]
      expect(response.media_type).to eq("image/png")
      expect(response.body.bytes.first(4)).to eq([ 0x89, 0x50, 0x4E, 0x47 ])
    end

    it "operador em modo cliente vê a entrada e a tela, sem MAC e com 'Etiqueta sem nome'" do
      op = member("operator")
      expect(op.client_mode?).to be(true)
      sign_in(op)
      get "/etiquetas"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(%(href="/etiquetas"), "Teste Café 500 g", "Etiqueta sem nome")
      expect(response.body).not_to include(cafe["mac"], leite["mac"])
      get "/etiquetas", params: { q: leite["mac"] } # busca por MAC só para quem vê o MAC
      expect(response.body).to include("Nenhuma etiqueta com esse filtro", "Limpar filtros")
    end

    it "sem AP OpenEPaperLink não há entrada no menu; sem etiqueta, o vazio leva a Integrações só para quem cadastra" do
      Device.where(driver: "open_epaper_link").delete_all
      sign_in(owner)
      get "/etiquetas"
      expect(response.body).to include("Nenhuma etiqueta neste local", "/locais/#{site.id}/integracoes")
      ap.destroy!
      get "/etiquetas"
      expect(response.body).not_to include(%(href="/etiquetas"))
    end

    it "quem não tem papel no local não vê a etiqueta (404)" do
      other = create(:user, tenant: tenant, role: "member")
      within(tenant) { create(:site_membership, site: create(:site, name: "Teste Outra"), user: other, role: "technician") }
      sign_in(other)
      get "/etiquetas"
      expect(response.body).not_to include("Teste Café 500 g")
      get "/etiquetas/#{device(cafe['mac']).id}"
      expect(response).to have_http_status(:not_found)
    end

    it "filtra por nome, MAC, situação e access point, combinados na URL" do
      sign_in(owner)
      get "/etiquetas", params: { q: "café" }
      expect(response.body).to include("Teste Café 500 g").and(exclude(leite["mac"]))
      get "/etiquetas", params: { q: "3B20" }
      expect(response.body).to include(leite["mac"]).and(exclude("Teste Café 500 g"))
      get "/etiquetas", params: { situacao: "waiting" }
      expect(response.body).to include(leite["mac"]).and(exclude("Teste Café 500 g"))
      get "/etiquetas", params: { situacao: "waiting", q: "café" }
      expect(response.body).to include("Nenhuma etiqueta com esse filtro")
      get "/etiquetas", params: { integration_id: SecureRandom.uuid }
      expect(response.body).to include("Nenhuma etiqueta com esse filtro")
      get "/etiquetas", params: { integration_id: ap.id, situacao: "applied" }
      expect(response.body).to include("Teste Café 500 g")
      device(leite["mac"]).update_columns(status: "offline")
      get "/etiquetas", params: { situacao: "offline" }
      expect(response.body).to include(leite["mac"], "Sem sinal").and(exclude("Teste Café 500 g"))
    end

    it "salvar três campos = três comandos e um único POST /imgupload; a linha fica aguardando" do
      sign_in(owner)
      id = device(cafe["mac"]).id
      expect do
        patch "/etiquetas/#{id}", params: { etiqueta: { price: "R$ 9,90", old_price: "1.234,56", promo: "1" } }, headers: { "Turbo-Frame" => "etiqueta_#{id}" }
      end.to change(Command, :count).by(3)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Aguardando a etiqueta", %(id="etiqueta_#{id}"))
      expect(Command.where(source: "web", user: owner).pluck(:value)).to contain_exactly("9,90", "1.234,56", nil)
      run_jobs
      expect(upload).to have_been_requested.once
      expect(point(cafe["mac"], "price").reload.value).to eq("9,90")
      expect(point(cafe["mac"], "promo").reload.value).to be(true)
      expect(point(cafe["mac"], "applied").reload.value).to be(false)

      # Só o que mudou vira comando.
      expect { patch "/etiquetas/#{id}", params: { etiqueta: { price: "9.90", old_price: "1234,56", promo: "1" } } }.not_to change(Command, :count)
      expect(response).to redirect_to("/etiquetas")
    end

    it "valor inválido = erro na própria linha e nenhum comando" do
      sign_in(owner)
      id = device(cafe["mac"]).id
      expect do
        patch "/etiquetas/#{id}", params: { etiqueta: { price: "doze", promo: "1" } }, headers: { "Turbo-Frame" => "etiqueta_#{id}" }
      end.not_to change(Command, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Use o formato 12,90", "doze")
      # Sem frame (app): a tela inteira volta com o erro na linha.
      patch "/etiquetas/#{id}", params: { etiqueta: { old_price: "1,2,3" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Use o formato 12,90", "Teste Café 500 g", leite["mac"])
    end

    it "papel abaixo do risco do ponto é recusado, sem comando" do
      point(cafe["mac"], "price").update!(risk: "sensitive")
      guest = member("guest")
      sign_in(guest)
      id = device(cafe["mac"]).id
      expect { patch "/etiquetas/#{id}", params: { etiqueta: { price: "1,00", promo: "1" } } }.not_to change(Command, :count)
      expect(Command.count).to eq(0)
      get "/etiquetas"
      expect(Nokogiri::HTML(response.body).at_css("form[action='/etiquetas/#{id}'] input[name='etiqueta[price]']")["disabled"]).not_to be_nil
    end

    it "Reenviar manda o comando no ponto Reenviar (POST /tag_cmd) e a linha volta a aguardar" do
      sign_in(owner)
      id = device(cafe["mac"]).id
      expect { post "/etiquetas/#{id}/reenviar", headers: { "Turbo-Frame" => "etiqueta_#{id}" } }.to change(Command, :count).by(1)
      expect(Command.last).to have_attributes(command: "press", point_id: point(cafe["mac"], "refresh").id, source: "web")
      expect(response.body).to include("Aguardando a etiqueta")
      perform_enqueued_jobs(only: ExecuteCommandJob)
      expect(tag_cmd.with(body: hash_including("mac" => cafe["mac"], "cmd" => "refresh"))).to have_been_requested.once
      expect(point(cafe["mac"], "applied").reload.value).to be(false)

      # AP sem resposta: a falha aparece na linha.
      stub_request(:get, "#{base}/get_db?mac=#{cafe['mac']}").to_timeout
      travel 1.second
      post "/etiquetas/#{id}/reenviar"
      perform_enqueued_jobs(only: ExecuteCommandJob)
      get "/etiquetas/#{id}"
      expect(response.body).to include("Não deu certo")

      # Com redesenho agendado, o botão fica desligado.
      device(cafe["mac"]).update_columns(address: device(cafe["mac"]).address.merge("redraw_at" => Time.current.iso8601))
      get "/etiquetas/#{id}"
      expect(Nokogiri::HTML(response.body).at_css("form[action^='/etiquetas/#{id}/reenviar'] button")["disabled"]).not_to be_nil
    end
  end

  describe "API" do
    let(:h) { auth_headers(owner) }

    it "lista com filtros e paginação; MAC só para quem cadastra" do
      get "/api/v1/e_paper_tags", headers: h
      expect(response).to have_http_status(:ok)
      cafe_json = data.find { |t| t["mac"] == cafe["mac"] }
      expect(cafe_json).to include("name" => "Teste Café 500 g", "price" => "12,90", "situation" => "applied", "battery_v" => 2.95, "low_battery" => false,
                                   "access_point" => "Teste AP", "integration_id" => ap.id)
      expect(cafe_json["preview_url"]).to start_with("/api/v1/e_paper_tags/#{cafe_json['id']}/preview.png")
      expect(json["meta"]).to include("count" => 2, "page" => 1)

      get "/api/v1/e_paper_tags", params: { situacao: "waiting" }, headers: h
      expect(data.pluck("mac")).to eq([ leite["mac"] ])
      get "/api/v1/e_paper_tags", params: { q: "café", integration_id: ap.id }, headers: h
      expect(data.size).to eq(1)

      get cafe_json["preview_url"], headers: h
      expect(response.media_type).to eq("image/png")

      op = member("operator")
      get "/api/v1/e_paper_tags", headers: auth_headers(op)
      expect(response).to have_http_status(:ok)
      expect(data.pluck("mac").compact).to be_empty
      expect(data.find { |t| t["situation"] == "waiting" }["name"]).to be_nil
      get "/api/v1/e_paper_tags", params: { q: cafe["mac"] }, headers: auth_headers(op)
      expect(data).to be_empty
    end

    it "PATCH: um comando por campo alterado e um envio só; inválido = 422 sem comando" do
      id = device(cafe["mac"]).id
      expect { patch "/api/v1/e_paper_tags/#{id}", params: { price: "7.5", old_price: "", promo: true }, headers: h, as: :json }.to change(Command, :count).by(2)
      expect(response).to have_http_status(:accepted)
      expect(data).to include("situation" => "waiting")
      expect(data["commands"].size).to eq(2)
      run_jobs
      expect(upload).to have_been_requested.once
      expect(point(cafe["mac"], "price").reload.value).to eq("7,50")

      expect { patch "/api/v1/e_paper_tags/#{id}", params: { price: "abc" }, headers: h, as: :json }.not_to change(Command, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(json.dig("error", "details", "price")).to include("12,90")
    end

    it "POST refresh = comando no ponto Reenviar e POST /tag_cmd" do
      id = device(cafe["mac"]).id
      post "/api/v1/e_paper_tags/#{id}/refresh", headers: h
      expect(response).to have_http_status(:accepted)
      expect(Command.last).to have_attributes(command: "press", source: "api", point_id: point(cafe["mac"], "refresh").id)
      perform_enqueued_jobs(only: ExecuteCommandJob)
      expect(tag_cmd).to have_been_requested.once
    end

    it "pessoa sem papel = 404; papel abaixo do risco = 403" do
      id = device(cafe["mac"]).id
      outsider = create(:user)
      get "/api/v1/e_paper_tags/#{id}", headers: auth_headers(outsider)
      expect(response).to have_http_status(:not_found)
      get "/api/v1/e_paper_tags", headers: auth_headers(outsider)
      expect(data).to be_empty

      point(cafe["mac"], "refresh").update!(risk: "critical")
      post "/api/v1/e_paper_tags/#{id}/refresh", headers: auth_headers(member("operator"))
      expect(response).to have_http_status(:forbidden)
      expect(Command.count).to eq(0)
    end

    it "chave: read lista e não edita; command edita; chave de outro local = 404" do
      id = device(cafe["mac"]).id
      read = key(%w[read])
      get "/api/v1/e_paper_tags", headers: read
      expect(data.size).to eq(2)
      patch "/api/v1/e_paper_tags/#{id}", params: { price: "1,00" }, headers: read, as: :json
      expect(response).to have_http_status(:forbidden)
      post "/api/v1/e_paper_tags/#{id}/refresh", headers: read
      expect(response).to have_http_status(:forbidden)

      cmd = key(%w[read command])
      patch "/api/v1/e_paper_tags/#{id}", params: { price: "1,00" }, headers: cmd, as: :json
      expect(response).to have_http_status(:accepted)

      other = within(tenant) { create(:site, name: "Teste Filial") }
      elsewhere = key(%w[read command], [ other.id ])
      get "/api/v1/e_paper_tags/#{id}", headers: elsewhere
      expect(response).to have_http_status(:not_found)
      patch "/api/v1/e_paper_tags/#{id}", params: { price: "2,00" }, headers: elsewhere, as: :json
      expect(response).to have_http_status(:not_found)
      get "/api/v1/e_paper_tags", headers: elsewhere
      expect(data).to be_empty
    end
  end

  describe "app (AppScreen)" do
    def screen(path) = get("/api/v1/screen", params: { path: path }, headers: auth_headers(owner))
    def submit(path, fields, method: "post") = post("/api/v1/screen", params: { path: path, method: method, fields: fields }, headers: auth_headers(owner), as: :json)
    def page = response.parsed_body.dig("data", "page")
    def walk(blocks, &) = blocks.each { |b| yield b; walk(Array(b["c"]), &) }
    def all(blocks) = [].tap { |out| walk(blocks) { |b| out << b } }

    it "/etiquetas vira um card por etiqueta com imagem, formulário e envio; o POST salva e reenvia" do
      screen("/etiquetas")
      expect(response).to have_http_status(:ok)
      expect(page["title"]).to eq("Etiquetas")
      cards = all(page["blocks"]).select { |b| b["t"] == "card" }
      expect(cards.size).to eq(2)
      cards.each do |card|
        kids = all(card["c"])
        expect(kids.find { |b| b["t"] == "image" }["src"]).to match(%r{\A/e_paper_tags/\h{8}-.+/preview\.png\?v=\h+\z})
        forms = kids.select { |b| b["t"] == "form" }
        edit = forms.find { |f| f["method"] == "patch" }
        expect(all(edit["c"]).select { |b| b["t"] == "field" }.map { |f| [ f["name"], f["label"] ] }).to include([ "etiqueta[price]", "Preço" ], [ "etiqueta[old_price]", "Preço antigo" ])
        expect(all(edit["c"]).find { |b| b["t"] == "submit" }["s"]).to eq("Salvar")
        expect(all(forms.find { |f| f["action"].include?("/reenviar") }["c"]).find { |b| b["t"] == "submit" }["s"]).to eq("Reenviar")
      end
      # A prévia do app vem pela API (o mesmo token).
      src = all(cards.first["c"]).find { |b| b["t"] == "image" }["src"]
      get "/api/v1#{src}", headers: auth_headers(owner)
      expect(response.media_type).to eq("image/png")

      id = device(cafe["mac"]).id
      expect { submit("/etiquetas/#{id}", [ [ "etiqueta[price]", "5,00" ], [ "etiqueta[old_price]", "" ], [ "etiqueta[promo]", "0" ] ], method: "patch") }.to change(Command, :count).by(1)
      expect(response).to have_http_status(:ok)
      expect(page["flash"].first["text"]).to include("Enviado à etiqueta")
      # Aguardando: a tela recarrega sozinha no app (bloco reload).
      expect(all(page["blocks"]).map { |b| b["t"] }).to include("reload")

      expect { submit("/etiquetas/#{id}/reenviar", []) }.to change(Command, :count).by(1)
      expect(Command.where(command: "press").sole.point_id).to eq(point(cafe["mac"], "refresh").id)
      run_jobs
      expect(upload).to have_been_requested.once
      expect(tag_cmd).to have_been_requested.once
    end

    it "operador em modo cliente abre /etiquetas pelo app" do
      op = member("operator")
      get "/api/v1/screen", params: { path: "/etiquetas" }, headers: auth_headers(op)
      expect(response).to have_http_status(:ok)
    end
  end

  describe "EPaperTags.money" do
    it "normaliza para o formato do desenho" do
      { "12,90" => "12,90", "12.90" => "12,90", "R$ 12,90" => "12,90", "1.234,56" => "1.234,56", "" => "", "7" => "7,00", "1.234" => "1.234,00",
        "1234567,8" => "1.234.567,80" }.each { |i, o| expect(EPaperTags.money(i)).to eq(o), i }
      %w[abc 12,345 1,2,3 -5].each { |i| expect(EPaperTags.money(i)).to be_nil, i }
      expect(Drivers::OpenEpaperLink::Picture.money(EPaperTags.money("1.234,56"))).to eq([ "R$", "1.234,56" ])
    end
  end
end
