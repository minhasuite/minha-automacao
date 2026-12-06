require "rails_helper"

# Movimento do DVR em tempo real (DvrEvents, 23/11/2026): o fluxo do eventManager do Intelbras/Dahua acende e
# apaga o ponto "Movimento" de cada câmera do DVR. Nada sai para a rede (WebMock).
RSpec.describe DvrEvents do
  let(:tenant) { create(:tenant) }
  let(:site) { create(:site) }
  let(:frente) { create(:area, site: site, name: "Externo") }
  let(:dvr) do
    create(:device, site: site, driver: "go2rtc", name: "DVR Intelbras",
                    address: { "host" => "192.168.0.10", "username" => "admin", "events" => "dahua" }, credential: "s3nha")
  end
  let!(:cam1) { create(:point, device: dvr, area: frente, name: "Câmera Frente Esquerda", capability: "stream", address: { "path" => "/cam/realmonitor?channel=1&subtype=1" }) }
  let!(:cam2) { create(:point, device: dvr, area: frente, name: "Câmera Frente Direita", capability: "stream", address: { "path" => "/cam/realmonitor?channel=2&subtype=1" }) }
  let(:url) { %r{http://192\.168\.0\.10/cgi-bin/eventManager\.cgi\?action=attach} }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  def event_point(kind, ch) = dvr.points.where(capability: "motion").find { |p| p.address["dvr_event"] == kind && p.address["channel"] == ch }
  def motion(ch) = event_point("motion", ch)
  def person(ch) = event_point("person", ch)
  def vehicle(ch) = event_point("vehicle", ch)

  it "lê as linhas do Dahua: Start liga, Stop desliga, código fora da lista e batimento ignorados" do
    text = "--myboundary\r\nContent-Type: text/plain\r\n\r\nCode=VideoMotion;action=Start;index=0;data={\"SmartMotionEnable\" : true}\r\n" \
           "Code=SmartMotionHuman;action=Stop;index=1\r\nCode=HeartBeat;action=Pulse;index=0\r\nCode=VideoBlind;action=Start;index=2\r\n"
    expect(DvrEvents::Dahua.parse(text)).to eq([ [ "motion", 1, true ], [ "person", 2, false ] ])
    expect(DvrEvents::Dahua.channel(cam2)).to eq(2)
  end

  it "lê o tipo pelo código: VideoMotion, SmartMotionHuman e SmartMotionVehicle" do
    text = "Code=VideoMotion;action=Start;index=0\r\nCode=SmartMotionHuman;action=Start;index=0\r\nCode=SmartMotionVehicle;action=Stop;index=2\r\n"
    expect(DvrEvents::Dahua.parse(text)).to eq([ [ "motion", 1, true ], [ "person", 1, true ], [ "vehicle", 3, false ] ])
  end

  it "Movimento, Pessoa e Veículo por câmera, na área dela, sem duplicar" do
    pts = described_class.ensure_points!(dvr)
    expect(pts.map(&:name)).to contain_exactly("Movimento · Câmera Frente Esquerda", "Movimento · Câmera Frente Direita",
                                               "Pessoa · Câmera Frente Esquerda", "Pessoa · Câmera Frente Direita",
                                               "Veículo · Câmera Frente Esquerda", "Veículo · Câmera Frente Direita")
    expect(pts.map(&:area)).to all(eq(frente))
    expect(pts.map(&:device_class)).to all(eq("motion"))
    expect(person(2).address).to eq("dvr_event" => "person", "channel" => 2)
    expect { described_class.ensure_points!(dvr) }.not_to(change { Point.count })
    dvr.update!(address: dvr.address.except("events"))
    expect(described_class.ensure_points!(dvr)).to eq([])
  end

  it "o ouvinte acende e apaga o movimento pelo fluxo; caiu = indisponível" do
    body = "Code=VideoMotion;action=Start;index=0\r\nCode=VideoMotion;action=Start;index=1\r\nCode=VideoMotion;action=Stop;index=1\r\n"
    stub_request(:get, url).to_return(status: 200, body: body)
    expect(DvrEvents::Listener.run_once(dvr.id, limit: 3)).to be(true)
    expect(motion(1).reload.value).to be(true)
    expect(motion(2).reload.value).to be(false)
    expect(motion(1).quality).to eq("good")

    stub_request(:get, url).to_raise(Errno::EHOSTUNREACH)
    expect(DvrEvents::Listener.run_once(dvr.id)).to be(false)
    expect(motion(1).reload.quality).to eq("unavailable")
    expect(described_class.devices).to include(dvr)
  end

  it "ao reabrir o fluxo o movimento volta a good com o mesmo valor, sem disparar automação" do
    stub_request(:get, url).to_return(status: 200, body: "Code=VideoMotion;action=Start;index=0\r\n")
    DvrEvents::Listener.run_once(dvr.id, limit: 1)
    stub_request(:get, url).to_raise(Errno::ECONNREFUSED)
    DvrEvents::Listener.run_once(dvr.id)
    expect(motion(1).reload).to have_attributes(quality: "unavailable", value: true)

    allow(Automations).to receive(:on_change)
    stub_request(:get, url).to_return(status: 200, body: "")
    expect(DvrEvents::Listener.run_once(dvr.id)).to be(true)
    expect(motion(1).reload).to have_attributes(quality: "good", value: true)
    expect(motion(2).reload.quality).to eq("good")
    moves = Event.where(point_id: motion(1).id, kind: "quality").order(:at).map { |e| e.payload.values_at("from", "to") }
    expect(moves.last(2)).to eq([ %w[good unavailable], %w[unavailable good] ])
    expect(Automations).not_to have_received(:on_change)
  end

  it "instalação antiga: o Movimento que já existia fica com o mesmo id e endereço; só Pessoa e Veículo nascem" do
    old = create(:point, device: dvr, area: frente, name: "Movimento · Câmera Frente Esquerda", capability: "motion", device_class: "motion",
                         address: { "dvr_event" => "motion", "channel" => 1 })
    expect { described_class.ensure_points!(dvr) }.to change { Point.count }.by(5)
    expect(motion(1).id).to eq(old.id)
    expect(motion(1).address).to eq("dvr_event" => "motion", "channel" => 1)
  end

  it "Pessoa e Veículo seguem o próprio código; o Movimento junta os três e só apaga no último Stop" do
    body = "Code=SmartMotionHuman;action=Start;index=0\r\n"
    stub_request(:get, url).to_return(status: 200, body: body)
    DvrEvents::Listener.run_once(dvr.id, limit: 1)
    expect([ motion(1), person(1), vehicle(1) ].map { |p| p.reload.value }).to eq([ true, true, false ])

    tracker = DvrEvents::Tracker.new
    expect(tracker.apply([ [ "person", 1, true ], [ "vehicle", 1, true ] ]))
      .to eq([ "person", 1 ] => true, [ "vehicle", 1 ] => true, [ "motion", 1 ] => true)
    expect(tracker.apply([ [ "person", 1, false ] ])).to eq([ "person", 1 ] => false, [ "motion", 1 ] => true)
    expect(tracker.apply([ [ "vehicle", 1, false ] ])).to eq([ "vehicle", 1 ] => false, [ "motion", 1 ] => false)
    expect(tracker.apply([ [ "motion", 2, true ], [ "person", 2, true ], [ "motion", 2, false ] ]))
      .to eq([ "motion", 2 ] => true, [ "person", 2 ] => true)

    body = "Code=SmartMotionHuman;action=Start;index=0\r\nCode=SmartMotionVehicle;action=Start;index=0\r\n" \
           "Code=SmartMotionHuman;action=Stop;index=0\r\n"
    stub_request(:get, url).to_return(status: 200, body: body)
    DvrEvents::Listener.run_once(dvr.id, limit: 3)
    expect([ motion(1), person(1), vehicle(1) ].map { |p| p.reload.value }).to eq([ true, false, true ])

    stub_request(:get, url).to_return(status: 200, body: "Code=SmartMotionVehicle;action=Start;index=0\r\nCode=SmartMotionVehicle;action=Stop;index=0\r\n")
    DvrEvents::Listener.run_once(dvr.id, limit: 2)
    expect([ motion(1), person(1), vehicle(1) ].map { |p| p.reload.value }).to eq([ false, false, false ])

    stub_request(:get, url).to_raise(Errno::EHOSTUNREACH)
    DvrEvents::Listener.run_once(dvr.id)
    expect([ motion(1), person(1), vehicle(1), motion(2) ].map { |p| p.reload.quality }).to all(eq("unavailable"))
  end

  it "Digest: responde ao desafio do DVR" do
    challenge = 'Digest realm="Login to DVR", qop="auth", nonce="abc", opaque="xyz"'
    stub_request(:get, url).with { |r| r.headers["Authorization"].nil? }.to_return(status: 401, headers: { "WWW-Authenticate" => challenge })
    ok = stub_request(:get, url).with { |r| r.headers["Authorization"].to_s.start_with?("Digest") }
                                .to_return(status: 200, body: "Code=VideoMotion;action=Start;index=0\r\n")
    expect(DvrEvents::Listener.run_once(dvr.id, limit: 1)).to be(true)
    expect(ok).to have_been_requested
    expect(motion(1).reload.value).to be(true)
  end
end
