require "rails_helper"

# issues#317: etiquetas e-ink pelo access point OpenEPaperLink, só com HTTP simulado (WebMock).
RSpec.describe "OpenEPaperLink" do
  let(:tenant) { create(:tenant) }
  let(:site) { create(:site) }
  let(:base) { "http://10.0.0.9:80" }
  let(:now) { Time.zone.parse("2026-12-21 10:00") }
  let(:cafe) { { "mac" => "0000021EDE0B3B19", "alias" => "Café 500 g", "hwType" => 1, "pending" => false, "lastseen" => now.to_i - 30, "batteryMv" => 2950 } }
  let(:leite) { { "mac" => "0000021EDE0B3B20", "alias" => "", "hwType" => 2, "pending" => 0, "lastseen" => now.to_i - 30, "batteryMv" => 0 } }

  around { |ex| travel_to(now) { ActsAsTenant.with_tenant(tenant) { ex.run } } }

  def json(body) = { status: 200, body: body.to_json, headers: { "Content-Type" => "application/json" } }
  def run(point, command, value = nil) = ExecuteCommandJob.perform_now(Points::Command.call(point, command, value, source: "web").id)

  def stub_db(*tags)
    stub_request(:get, "#{base}/get_db?pos=0").to_return(json("tags" => tags))
    tags.each { |t| stub_request(:get, "#{base}/get_db?mac=#{t['mac']}").to_return(json("tags" => [ t ])) }
  end

  def add
    o = Integrations::OpenEpaperLinkPlugin.setup(site, ActionController::Parameters.new(host: "10.0.0.9"))
    expect(o.alert).to be_nil
    Integrations.adopt!(o.integration, o.integration.found.to_h { |e| [ e["id"], "" ] })
    o.integration
  end

  def sent_json(req) = JSON.parse(URI.decode_www_form(req.body).to_h.fetch("json"))
  def texts(list) = list.filter_map { |e| e["text"]&.at(2) }

  before do
    stub_request(:get, "#{base}/tagtypes/01.json").to_return(json("name" => "M2 2.9\"", "width" => 296, "height" => 128))
    stub_request(:get, "#{base}/tagtypes/02.json").to_return(status: 404)
    stub_db(cafe, leite)
  end

  it "está no catálogo, com driver e leitura registrados" do
    expect(Integrations.plugin("open_epaper_link")).to eq(Integrations::OpenEpaperLinkPlugin)
    expect(Drivers::REGISTRY).to include("open_epaper_link" => "Drivers::OpenEpaperLink")
    expect(Polling::DEVICES).to include("open_epaper_link" => "Drivers::OpenEpaperLink")
    expect(I18n.t("integrations.forms.open_epaper_link.note")).to include("OpenEPaperLink")
  end

  it "cada etiqueta do AP vira um aparelho; varrer de novo não duplica e a que sumiu ganha removed_at" do
    integration = add
    devices = site.devices.where(driver: "open_epaper_link").index_by(&:external_id)
    expect(devices.keys).to contain_exactly(cafe["mac"], leite["mac"])

    d = devices[cafe["mac"]]
    expect(d).to have_attributes(name: "Café 500 g", poll_s: 60, manufacturer: "OpenEPaperLink", integration_id: integration.id)
    expect(d.model).to include("M2 2.9")
    expect(d.address).to include("host" => "10.0.0.9", "mac" => cafe["mac"], "width" => 296, "height" => 128, "offline_after_s" => 3600)
    pts = d.points.index_by(&:name)
    expect(pts.keys).to contain_exactly("Nome", "Preço", "Preço antigo", "Promoção", "Aplicada", "Bateria")
    expect(pts.values_at("Nome", "Preço", "Preço antigo").map(&:capability).uniq).to eq([ "text" ])
    expect(pts["Promoção"]).to have_attributes(capability: "onoff", writable: true)
    expect(pts["Aplicada"]).to have_attributes(capability: "onoff", writable: false)
    expect(Points::Command.commands_for(pts["Aplicada"])).to be_empty
    expect(pts["Bateria"]).to have_attributes(capability: "measure", unit: "V", writable: false)
    expect(pts["Bateria"].reload.value.to_f).to eq(2.95) # o refresh da adoção já leu

    # Sem alias = o MAC; tipo sem tagtypes = a tabela (4,2"); sem bateria informada = sem o ponto.
    l = devices[leite["mac"]]
    expect(l.name).to eq(leite["mac"])
    expect(l.address).to include("width" => 400, "height" => 300)
    expect(l.points.pluck(:name)).not_to include("Bateria")

    stub_request(:get, "#{base}/get_db?pos=0").to_return(json("tags" => [ cafe ]))
    Integrations.sync!(integration)
    expect(site.devices.where(driver: "open_epaper_link").count).to eq(2)
    expect(d.reload.removed_at).to be_nil
    expect(l.reload.removed_at).to be_present
  end

  it "lê todas as páginas do /get_db" do
    stub_request(:get, "#{base}/get_db?pos=0").to_return(json("tags" => [ cafe ], "continu" => 1))
    stub_request(:get, "#{base}/get_db?pos=1").to_return(json("tags" => [ leite ]))
    integration = Integrations::OpenEpaperLinkPlugin.new_integration(site, name: "AP").tap { |i| i.settings = { "host" => "10.0.0.9" } }
    expect(Integrations::OpenEpaperLinkPlugin.inventory(integration).map { |e| e["id"] }).to eq([ cafe["mac"], leite["mac"] ])
  end

  it "mudar o Preço manda o desenho com nome e preço; Promoção com Preço antigo leva o selo e o preço riscado" do
    add
    d = site.devices.find_by!(external_id: cafe["mac"])
    pts = d.points.index_by(&:name)
    stub_request(:post, "#{base}/jsonupload").to_return(status: 200, body: "OK")

    run(pts["Preço"], "set", "12,90")
    expect(Command.last.status).to eq("confirmed")
    expect(pts["Preço"].reload.value).to eq("12,90")
    expect(pts["Aplicada"].reload.value).to be false
    req = WebMock::RequestRegistry.instance.requested_signatures.hash.keys.find { |r| r.uri.path == "/jsonupload" }
    expect(URI.decode_www_form(req.body).to_h["mac"]).to eq(cafe["mac"])
    body = sent_json(req)
    expect(texts(body)).to include("Café 500 g", "R$ 12,90")
    expect(texts(body)).not_to include("Promoção")

    run(pts["Preço antigo"], "set", "15,90")
    WebMock::RequestRegistry.instance.reset!
    run(pts["Promoção"], "on")
    expect(pts["Promoção"].reload.value).to be true
    body = sent_json(WebMock::RequestRegistry.instance.requested_signatures.hash.keys.find { |r| r.uri.path == "/jsonupload" })
    expect(texts(body)).to include("Promoção", "R$ 15,90", "R$ 12,90")
    old = body.find { |e| e["text"]&.at(2) == "R$ 15,90" }["text"]
    expect(body).to include(a_hash_including("line" => satisfy { |l| l[1] > old[1] && l[0] == old[0] })) # risco por cima do preço antigo
    expect(body.find { |e| e["text"]&.at(2) == "R$ 12,90" }["text"][4]).to eq(Drivers::OpenEpaperLink::RED)

    run(pts["Nome"], "set", "Café torrado 500 g")
    expect(texts(sent_json(WebMock::RequestRegistry.instance.requested_signatures.hash.keys.reverse.find { |r| r.uri.path == "/jsonupload" }))).to include("Café torrado 500 g")
  end

  it "Promoção sem Preço antigo leva só o selo; etiqueta maior usa o desenho maior" do
    small = Drivers::OpenEpaperLink.draw(296, 128, "name" => "Arroz", "price" => "5,49", "promo" => true)
    expect(texts(small)).to eq([ "Arroz", "R$ 5,49", "Promoção" ])
    expect(small.count { |e| e.key?("line") }).to eq(0)
    big = Drivers::OpenEpaperLink.draw(400, 300, "name" => "Arroz", "price" => "5,49", "promo" => true, "old_price" => "6,99")
    expect(big.find { |e| e["text"]&.at(2) == "Arroz" }["text"][3]).to eq("fonts/bahnschrift30")
    expect(small.find { |e| e["text"]&.at(2) == "Arroz" }["text"][3]).to eq("fonts/bahnschrift20")
    expect(big.find { |e| e["text"]&.at(2) == "R$ 5,49" }["text"][1]).to be > 34
  end

  it "pendente no AP = Aplicada falsa; sem pendência = verdadeira, com a hora da confirmação no texto" do
    add
    d = site.devices.find_by!(external_id: cafe["mac"])
    applied = d.points.find_by!(name: "Aplicada")
    stub_request(:get, "#{base}/get_db?mac=#{cafe['mac']}").to_return(json("tags" => [ cafe.merge("pending" => true, "batteryMv" => 2800) ]))
    Drivers::OpenEpaperLink.poll(d)
    expect(applied.reload.value).to be false
    expect(d.points.find_by!(name: "Bateria").value.to_f).to eq(2.8)
    expect(ApplicationController.helpers.point_value_text(applied)).to start_with("Aguardando a etiqueta · ")

    travel 3.minutes
    stub_request(:get, "#{base}/get_db?mac=#{cafe['mac']}").to_return(json("tags" => [ cafe.merge("pending" => false, "lastseen" => Time.current.to_i) ]))
    Drivers::OpenEpaperLink.poll(d)
    expect(applied.reload).to have_attributes(value: true, changed_at: Time.current)
    expect(d.reload.last_seen_at.to_i).to eq(Time.current.to_i)
    text = ApplicationController.helpers.point_value_text(applied)
    expect(text).to eq("Aplicada · #{I18n.l(Time.current, format: "%H:%M")}")
    expect(Dashboards::Resolver.point_json(applied, "owner")).to include("text" => text, "can_command" => false)
    # Em regra e condição o valor é hipotético: sem a hora da última confirmação.
    expect(ApplicationController.helpers.point_value_label(applied, false)).to eq("Aguardando a etiqueta")
  end

  it "etiqueta que o AP não vê há mais de offline_after_s fica fora" do
    add
    d = site.devices.find_by!(external_id: cafe["mac"])
    stub_request(:get, "#{base}/get_db?mac=#{cafe['mac']}").to_return(json("tags" => [ cafe.merge("lastseen" => now.to_i - 2.hours.to_i) ]))
    Drivers::OpenEpaperLink.poll(d)
    expect(d.reload.status).to eq("offline")
    expect(d.points.map(&:quality).uniq).to eq([ "unavailable" ])

    d.update!(address: d.address.merge("offline_after_s" => 3 * 3600))
    Drivers::OpenEpaperLink.poll(d)
    expect(d.reload.status).to eq("online")
    expect(d.points.find_by!(name: "Aplicada").quality).to eq("good")
  end

  it "AP sem resposta: comando failed, aparelho fora e alerta legível no assistente" do
    add
    d = site.devices.find_by!(external_id: cafe["mac"])
    stub_request(:post, "#{base}/jsonupload").to_raise(Net::ReadTimeout)
    run(d.points.find_by!(name: "Preço"), "set", "9,99")
    cmd = Command.last
    expect(cmd.status).to eq("failed")
    expect(cmd.error).to include("Sem conexão com 10.0.0.9")
    expect(d.reload.status).to eq("offline")

    stub_request(:get, "#{base}/get_db?mac=#{cafe['mac']}").to_raise(Errno::EHOSTUNREACH)
    expect(Polling.poll_device(d.id)).to be false
    expect(d.reload.points.map(&:quality).uniq).to eq([ "unavailable" ])

    stub_request(:get, "#{base}/get_db?pos=0").to_raise(Errno::ECONNREFUSED)
    o = Integrations::OpenEpaperLinkPlugin.setup(site, ActionController::Parameters.new(host: "10.0.0.9", name: "AP 2"))
    expect(o.alert).to eq("Não deu para ler o aparelho: Sem conexão com 10.0.0.9 (ECONNREFUSED).")
    expect(o.alert).not_to include("lib/", ".rb:")

    stub_request(:get, "#{base}/get_db?pos=0").to_return(status: 200, body: "<html>roteador</html>")
    o = Integrations::OpenEpaperLinkPlugin.setup(site, ActionController::Parameters.new(host: "10.0.0.9", name: "AP 3"))
    expect(o.alert).to include("Não deu para ler o aparelho")

    stub_request(:get, "#{base}/get_db?pos=0").to_return(json("ok" => true))
    o = Integrations::OpenEpaperLinkPlugin.setup(site, ActionController::Parameters.new(host: "10.0.0.9", name: "AP 4"))
    expect(o.alert).to include("não respondeu como um access point OpenEPaperLink")
  end

  it "ponto só de leitura não comanda e o AP que esqueceu a etiqueta vira erro de leitura" do
    add
    d = site.devices.find_by!(external_id: cafe["mac"])
    expect { Drivers::OpenEpaperLink.new.execute(d.points.find_by!(name: "Aplicada"), "on", nil) }.to raise_error(Points::Command::Error)
    stub_request(:get, "#{base}/get_db?mac=#{cafe['mac']}").to_return(json("tags" => []))
    stub_request(:get, "#{base}/get_db?pos=0").to_return(json("tags" => [ leite ]))
    expect { Drivers::OpenEpaperLink.poll(d) }.to raise_error(Integrations::Error, /não lista mais/)
  end

  it "automação com gatilho no helper de preço comanda set no Preço da etiqueta com o valor do helper" do
    add
    price = site.devices.find_by!(external_id: cafe["mac"]).points.find_by!(name: "Preço")
    helper = create(:device, site: site, name: "Preços").points.create!(site: site, name: "Preço do café", key: "precos.cafe", capability: "text")
    a = Automation.create!(site: site, name: "Preço na gôndola", mode: "queued")
    a.publish!({ "triggers" => [ { "type" => "state", "point" => helper.id } ],
                 "actions" => [ { "type" => "command", "point" => price.id, "command" => "set", "value" => "{{ trigger.value }}" } ] })
    a.update!(enabled: true)
    upload = stub_request(:post, "#{base}/jsonupload").to_return(status: 200, body: "OK")

    Points::Command.call(helper, "set", "7,49", source: "web", user: nil)
    perform_enqueued_jobs(at: Time.current)
    expect(a.runs.sole.status).to eq("done")
    expect(price.reload.value).to eq("7,49")
    expect(upload.with { |r| texts(sent_json(r)).include?("R$ 7,49") }).to have_been_requested
  end
end
