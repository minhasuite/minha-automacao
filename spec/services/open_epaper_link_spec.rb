require "rails_helper"

# issues#317: etiquetas e-ink pelo access point OpenEPaperLink, só com HTTP simulado (WebMock).
RSpec.describe "OpenEPaperLink" do
  let(:tenant) { create(:tenant) }
  let(:site) { create(:site) }
  let(:base) { "http://10.0.0.9:80" }
  let(:now) { Time.zone.parse("2026-12-21 10:00") }
  let(:cafe) { { "mac" => "0000021EDE0B3B19", "alias" => "Café 500 g", "hwType" => 1, "pending" => false, "lastseen" => now.to_i - 30, "batteryMv" => 2950,
                 "updatecount" => 4, "updatelast" => now.to_i - 600 } }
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

  # Passa a espera do redesenho e roda o que estiver na fila.
  def redraw
    travel 3.seconds
    perform_enqueued_jobs(only: OpenEpaperLinkRedrawJob, at: Time.current)
  end

  before do
    stub_request(:get, "#{base}/tagtypes/01.json").to_return(json("name" => "M2 2.9\"", "width" => 296, "height" => 128,
                                                                                    "colortable" => { "white" => [ 255, 255, 255 ], "black" => [ 0, 0, 0 ], "red" => [ 255, 0, 0 ] }))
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
    expect(d.address).to include("host" => "10.0.0.9", "mac" => cafe["mac"], "width" => 296, "height" => 128, "accent" => [ 255, 0, 0 ], "offline_after_s" => 3600)
    pts = d.points.index_by(&:name)
    expect(pts.keys).to contain_exactly("Nome", "Preço", "Preço antigo", "Promoção", "Reenviar", "Aplicada", "Bateria")
    expect(pts["Reenviar"]).to have_attributes(capability: "command", writable: true)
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

  it "mudar o Preço manda a imagem com nome e preço; Promoção com Preço antigo leva o selo e o preço riscado" do
    add
    d = site.devices.find_by!(external_id: cafe["mac"])
    pts = d.points.index_by(&:name)
    upload = stub_request(:post, "#{base}/imgupload").to_return(status: 200, body: "Ok, saved")

    run(pts["Preço"], "set", "12,90")
    expect(Command.order(:created_at).last.status).to eq("confirmed") # id é UUID: a ordem vem da hora
    expect(pts["Preço"].reload.value).to eq("12,90")
    expect(pts["Aplicada"].reload.value).to be false
    expect(upload).not_to have_been_requested # espera os outros comandos que chegam juntos
    redraw
    expect(upload.with { |r| r.body.b.include?("name=\"mac\"\r\n\r\n#{cafe['mac']}") && r.body.b.include?("name=\"dither\"\r\n\r\n0") && r.body.b.include?("Content-Type: image/jpeg") }).to have_been_requested.once
    pic = Drivers::OpenEpaperLink.picture(d.reload)
    pic.image
    expect(pic.texts.map(&:text)).to include("Café 500 g", "R$", "12,90")
    expect(pic.texts.map(&:text)).not_to include("Promoção")
    expect(d.address).to include("sent_at" => now.to_i + 3, "sent_count" => 4)
    expect(d.address).not_to have_key("redraw_at")

    # Preço antigo + Promoção seguidos: um redesenho só.
    WebMock::RequestRegistry.instance.reset!
    run(pts["Preço antigo"], "set", "15,90")
    run(pts["Promoção"], "on")
    expect(enqueued_jobs.count { |j| j["job_class"] == "OpenEpaperLinkRedrawJob" }).to eq(1)
    redraw
    expect(upload).to have_been_requested.once
    pic = Drivers::OpenEpaperLink.picture(d.reload)
    pic.image
    texts = pic.texts.index_by(&:text)
    expect(texts.keys).to include("Promoção", "R$ 15,90", "12,90")
    expect(texts["12,90"].color).to eq(2) # preço na cor de destaque
    expect(texts["Promoção"].color).to eq(0) # letra branca no selo
    old = texts["R$ 15,90"]
    expect(pic.lines).to include([ old.x - 1, old.y + old.height / 2, old.x + old.width + 1 ]) # risco no meio do preço antigo

    run(pts["Nome"], "set", "Café torrado 500 g")
    redraw
    pic = Drivers::OpenEpaperLink.picture(d.reload)
    pic.image
    expect(pic.texts.map(&:text)).to include("Café torrado 500 g")
  end

  it "a imagem tem só as cores da etiqueta, com o preço com vírgula e o nome com acento" do
    pic = Drivers::OpenEpaperLink::Picture.new(250, 128, { "name" => "Pão de Açúcar & Cia", "price" => "R$ 12,90", "promo" => true, "old_price" => "15,90" },
                                               accent: [ 255, 0, 0 ])
    img = pic.image
    expect([ img.width, img.height, img.bands ]).to eq([ 250, 128, 3 ])
    pixels = img.write_to_memory.unpack("C*").each_slice(3).to_a.uniq
    expect(pixels).to contain_exactly([ 255, 255, 255 ], [ 0, 0, 0 ], [ 255, 0, 0 ])
    expect(pic.texts.map(&:text)).to include("Pão de Açúcar & Cia", "R$", "12,90", "Promoção", "R$ 15,90")
    expect(pic.texts.all? { |t| t.x >= 0 && t.x + t.width <= 250 && t.y >= 0 && t.y + t.height <= 128 - 8 }).to be true # margem de baixo
    expect(Vips::Image.new_from_buffer(pic.jpeg, "")).to have_attributes(width: 250, height: 128)

    # Só preto e branco: nada de vermelho; "Consulte" vai sem moeda; nome longo cabe com reticências.
    bw = Drivers::OpenEpaperLink::Picture.new(250, 128, { "name" => "Biscoito recheado de chocolate com morango 140 g", "price" => "Consulte" })
    expect(bw.image.write_to_memory.unpack("C*").each_slice(3).to_a.uniq).to contain_exactly([ 255, 255, 255 ], [ 0, 0, 0 ])
    expect(bw.texts.map(&:text)).to include("Consulte")
    expect(bw.texts.map(&:text)).not_to include("R$")
    expect(bw.texts.first.text).to end_with("…")
    expect(bw.texts.first.width).to be <= 250

    # Etiqueta maior: letra maior.
    big = Drivers::OpenEpaperLink::Picture.new(400, 300, { "name" => "Arroz", "price" => "5,49" }, accent: [ 255, 0, 0 ])
    big.image
    small = Drivers::OpenEpaperLink::Picture.new(296, 128, { "name" => "Arroz", "price" => "5,49" }, accent: [ 255, 0, 0 ])
    small.image
    expect(big.texts.find { |t| t.text == "5,49" }.height).to be > small.texts.find { |t| t.text == "5,49" }.height
    expect(big.texts.find { |t| t.text == "Arroz" }.size).to be > small.texts.find { |t| t.text == "Arroz" }.size

    # Etiqueta estreita com preço antigo longo: o preço antigo não passa por cima da data.
    narrow = Drivers::OpenEpaperLink::Picture.new(200, 128, { "name" => "Arroz", "price" => "5,49", "promo" => true, "old_price" => "1.234,90" },
                                                  accent: [ 255, 0, 0 ], date: Date.new(2026, 12, 21))
    narrow.image
    date = narrow.texts.find { |t| t.text == "21/12" }
    old = narrow.texts.find { |t| t.text.start_with?("R$") && t.color == 1 }
    expect(old.x + old.width).to be < date.x
  end

  it "Reenviar pede ao AP para mandar a imagem atual de novo" do
    add
    d = site.devices.find_by!(external_id: cafe["mac"])
    cmd = stub_request(:post, "#{base}/tag_cmd").with(body: { "mac" => cafe["mac"], "cmd" => "refresh" }).to_return(status: 200, body: "OK")
    run(d.points.find_by!(name: "Reenviar"), "press")
    expect(Command.order(:created_at).last.status).to eq("confirmed") # id é UUID: a ordem vem da hora
    expect(cmd).to have_been_requested
    expect(d.points.find_by!(name: "Aplicada").value).to be false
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

    # Depois de um envio: sem pendência mas sem receber (o AP reiniciou no meio) não conta; recebeu depois = aplicada.
    d.update_columns(address: d.address.merge("sent_at" => Time.current.to_i, "sent_count" => 4))
    stub_request(:get, "#{base}/get_db?mac=#{cafe['mac']}").to_return(json("tags" => [ cafe.merge("pending" => 0, "lastseen" => Time.current.to_i) ]))
    Drivers::OpenEpaperLink.poll(d)
    expect(applied.reload.value).to be false
    travel 1.minute
    stub_request(:get, "#{base}/get_db?mac=#{cafe['mac']}").to_return(json("tags" => [ cafe.merge("pending" => 0, "lastseen" => Time.current.to_i,
                                                                                                          "updatelast" => Time.current.to_i, "updatecount" => 5) ]))
    Drivers::OpenEpaperLink.poll(d)
    expect(applied.reload.value).to be true
    # Relógio do AP atrasado: o updatecount maior que o do envio também vale.
    d.update_columns(address: d.address.merge("sent_at" => Time.current.to_i + 900, "sent_count" => 5))
    stub_request(:get, "#{base}/get_db?mac=#{cafe['mac']}").to_return(json("tags" => [ cafe.merge("pending" => 0, "lastseen" => Time.current.to_i, "updatecount" => 6) ]))
    Drivers::OpenEpaperLink.poll(d)
    expect(applied.reload.value).to be true
  end

  it "redesenho agendado que se perdeu na fila vai de novo na leitura" do
    add
    d = site.devices.find_by!(external_id: cafe["mac"])
    d.update_columns(address: d.address.merge("redraw_at" => 5.minutes.ago.iso8601(3)))
    clear_enqueued_jobs
    Drivers::OpenEpaperLink.poll(d)
    expect(d.points.find_by!(name: "Aplicada").value).to be false
    expect(enqueued_jobs.count { |j| j["job_class"] == "OpenEpaperLinkRedrawJob" }).to eq(1)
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
    stub_request(:get, "#{base}/get_db?mac=#{cafe['mac']}").to_raise(Errno::EHOSTUNREACH)
    run(d.points.find_by!(name: "Preço"), "set", "9,99")
    cmd = Command.last
    expect(cmd.status).to eq("pending") # conexão que nem abriu: tenta de novo dentro do prazo (Transient)
    travel 2.minutes
    ExecuteCommandJob.perform_now(cmd.id)
    expect(cmd.reload.status).to eq("failed")
    expect(cmd.error).to include("Sem conexão com 10.0.0.9")
    expect(d.reload.status).to eq("offline")

    # O AP caiu entre o comando e o redesenho: etiqueta fora e o job tenta de novo, sem ReadTimeout repetido no comando.
    stub_db(cafe)
    upload = stub_request(:post, "#{base}/imgupload").to_raise(Net::ReadTimeout)
    run(d.points.find_by!(name: "Preço"), "set", "9,99")
    expect(Command.order(:created_at).last.status).to eq("confirmed") # id é UUID: a ordem vem da hora
    redraw
    expect(upload).to have_been_requested.once
    expect(d.reload.status).to eq("offline")
    expect(enqueued_jobs.count { |j| j["job_class"] == "OpenEpaperLinkRedrawJob" }).to eq(1) # nova tentativa agendada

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
    upload = stub_request(:post, "#{base}/imgupload").to_return(status: 200, body: "Ok, saved")

    Points::Command.call(helper, "set", "7,49", source: "web", user: nil)
    perform_enqueued_jobs(at: Time.current)
    expect(a.runs.sole.status).to eq("done")
    expect(price.reload.value).to eq("7,49")
    redraw
    expect(upload).to have_been_requested.once
    pic = Drivers::OpenEpaperLink.picture(price.device.reload)
    pic.image
    expect(pic.texts.map(&:text)).to include("R$", "7,49")
  end
end
