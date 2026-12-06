require "rails_helper"

# Revisão de segurança, parte 3 (docs/seguranca.md, item 3.8): câmeras na web e na API. Quadro, ao vivo
# (WebRTC e MSE), HLS assinado, linha do tempo, reprodução do DVR, falar e ajustes. go2rtc e DVR são
# WebMock: sem papel, nada chega a sair (o WebMock acusaria). Cada `it` é um item C1…C6.
RSpec.describe "Segurança: câmeras" do
  let(:owner) { create(:user) }
  let(:tenant) { owner.tenant }
  let(:stranger) { create(:user, tenant: tenant, role: "member") }
  let(:viewer) { create(:user, tenant: tenant, role: "member") }
  let!(:site) { within(tenant) { create(:site, name: "Casa", timezone: "America/Sao_Paulo") } }
  let!(:loja) { within(tenant) { create(:site, name: "Loja") } }
  let!(:dvr) do
    within(tenant) do
      create(:device, site: site, driver: "go2rtc", name: "DVR", address: { "host" => "192.168.68.115", "username" => "admin" }).tap { |d| d.update!(credential: "s3nhaDVR") }
    end
  end
  let!(:garagem) { within(tenant) { create(:point, device: dvr, name: "Garagem", capability: "stream", address: { "path" => "/cam/realmonitor?channel=1&subtype=1" }) } }
  let(:go) { "http://go2rtc:1984" }
  let(:cache) { ActiveSupport::Cache::MemoryStore.new }
  let(:ws_headers) { { "Upgrade" => "websocket", "Connection" => "Upgrade", "Sec-WebSocket-Key" => "dGhlIHNhbXBsZSBub25jZQ==", "Sec-WebSocket-Version" => "13" } }

  around do |ex|
    old = ENV.fetch("GO2RTC_URL", nil)
    ENV["GO2RTC_URL"] = go
    ex.run
  ensure
    ENV["GO2RTC_URL"] = old
    ENV.delete("CAMERA_STREAMS_PER_USER")
  end

  before do
    allow(Rails).to receive(:cache).and_return(cache)
    Onboarding.finish!(tenant)
    within(tenant) do
      create(:site_membership, site: loja, user: stranger, role: "owner") # dono de outro local, nada na Casa
      create(:site_membership, site: site, user: viewer, role: "viewer")
    end
  end

  def sign_in(u) = post("/entrar", params: { email: u.email, password: "12345678" })
  def audio = Rack::Test::UploadedFile.new(StringIO.new("RIFF....WAVE"), "audio/wav", original_filename: "fala.wav")

  it "C1 sem papel no local = 404 em toda rota da web e da API, sem falar com o go2rtc" do
    sign_in(stranger)
    id = garagem.id
    [ [ :get, "/cameras/#{id}" ], [ :get, "/cameras/#{id}/quadro" ], [ :post, "/cameras/#{id}/ao-vivo" ], [ :get, "/cameras/#{id}/mse" ],
      [ :get, "/cameras/#{id}/hls" ], [ :get, "/cameras/#{id}/linha-do-tempo" ], [ :post, "/cameras/#{id}/reproduzir" ],
      [ :delete, "/cameras/#{id}/reproduzir" ], [ :post, "/cameras/#{id}/falar" ], [ :patch, "/cameras/#{id}/ajustes" ] ].each do |verb, path|
      send(verb, path, params: (verb == :post && path.end_with?("falar") ? { audio: audio } : {}), headers: path.end_with?("mse") ? ws_headers : {})
      expect(response).to have_http_status(:not_found), "#{verb} #{path}"
    end

    headers = auth_headers(stranger)
    [ [ :get, "/api/v1/cameras/#{id}/hls" ], [ :get, "/api/v1/cameras/#{id}/timeline" ], [ :post, "/api/v1/cameras/#{id}/playback" ],
      [ :delete, "/api/v1/cameras/#{id}/playback" ], [ :post, "/api/v1/points/#{id}/talk" ] ].each do |verb, path|
      send(verb, path, params: (path.end_with?("talk") ? { audio: audio } : {}), headers: headers)
      expect(response).to have_http_status(:not_found), "#{verb} #{path}"
    end
    get "/api/v1/sites/#{site.id}/cameras", headers: headers
    expect(response).to have_http_status(:not_found)
  end

  it "C1 leitor vê, mas não fala nem muda os ajustes (web e API)" do
    sign_in(viewer)
    allow(Cameras::Talk).to receive(:call)
    allow(Recordings).to receive(:configure!)
    stub_request(:get, %r{#{go}/api/frame\.jpeg}).to_return(body: "JPEG")
    get "/cameras/#{garagem.id}/quadro"
    expect(response).to have_http_status(:ok)
    post "/cameras/#{garagem.id}/falar", params: { audio: audio }
    expect(response).not_to be_successful # web: volta com "sem permissão"
    patch "/cameras/#{garagem.id}/ajustes", params: { record: "always" }
    expect(response).not_to be_successful
    post "/api/v1/points/#{garagem.id}/talk", params: { audio: audio }, headers: auth_headers(viewer)
    expect(response.status).to be_in([ 403, 404 ])
    expect(Cameras::Talk).not_to have_received(:call)
    expect(Recordings).not_to have_received(:configure!)
  end

  it "C2 token HLS assinado, com validade, conferido de novo (pessoa e papel) e preso ao que assinou" do
    token = Cameras::HlsToken.generate(garagem, viewer, garagem.id)
    stub_request(:get, "#{go}/api/stream.m3u8?src=#{garagem.id}&mp4=").to_return(body: "#EXTM3U\nhls/playlist.m3u8?id=Sess1\n")
    get "/cameras/#{garagem.id}/hls/#{token}/stream.m3u8"
    expect(response).to have_http_status(:ok)

    forged = Cameras::HlsToken.verifier.generate({ "p" => garagem.id, "u" => viewer.id, "s" => garagem.id }, purpose: :outra_coisa)
    tampered = token.sub(/\A(.{10})./) { "#{::Regexp.last_match(1)}#{token[10] == 'A' ? 'B' : 'A'}" }
    [ forged, tampered, "x" * 40 ].each do |tk|
      get "/cameras/#{garagem.id}/hls/#{tk}/stream.m3u8"
      expect(response).to have_http_status(:not_found)
    end

    travel(Cameras::HlsToken::TTL + 1.minute) do
      get "/cameras/#{garagem.id}/hls/#{token}/stream.m3u8"
      expect(response).to have_http_status(:not_found) # venceu
    end

    within(tenant) { SiteMembership.find_by(user: viewer, site: site).destroy! }
    get "/cameras/#{garagem.id}/hls/#{token}/stream.m3u8"
    expect(response).to have_http_status(:not_found) # perdeu o papel
    stranger_token = Cameras::HlsToken.generate(garagem, stranger, garagem.id)
    get "/cameras/#{garagem.id}/hls/#{stranger_token}/stream.m3u8"
    expect(response).to have_http_status(:not_found) # assinado para quem não tem papel
    owner_token = Cameras::HlsToken.generate(garagem, owner, garagem.id)
    owner.disable!
    get "/cameras/#{garagem.id}/hls/#{owner_token}/stream.m3u8"
    expect(response).to have_http_status(:not_found)
  end

  it "C3 :file não sai da pasta do stream (../, codificado, nome fora da lista)" do
    token = Cameras::HlsToken.generate(garagem, owner, garagem.id)
    stub_request(:get, "#{go}/api/stream.m3u8?src=#{garagem.id}&mp4=").to_return(body: "#EXTM3U\nhls/playlist.m3u8?id=Sess1\n")
    get "/cameras/#{garagem.id}/hls/#{token}/stream.m3u8"
    base = "/cameras/#{garagem.id}/hls/#{token}/hls"
    [ "../../api/streams", "..%2F..%2Fapi%2Fstreams", "%2e%2e%2fconfig.m3u8", "..%252f..%252fapi.m3u8", "stream.m3u8", "config.mp4", "playlist.m3u8%00.ts" ].each do |file|
      get "#{base}/#{file}?id=Sess1"
      expect(response).to have_http_status(:not_found), file
    end
    get "#{base}/playlist.m3u8?id=..%2F..%2Fapi"
    expect(response).to have_http_status(:not_found) # sessão só \w
  end

  it "C4 reprodução pb_<hex> só para quem a abriu" do
    sign_in(owner)
    stub_request(:put, %r{#{go}/api/streams\?name=pb_}).to_return(status: 400)
    travel_to(Time.zone.parse("2026-11-13 12:00"))
    stub_request(:get, %r{192\.168\.68\.115}).to_return(status: 200, body: "")
    post "/cameras/#{garagem.id}/reproduzir", params: { inicio: "2026-11-12 14:03:10" }, as: :json
    pb = JSON.parse(response.body)["stream"]
    expect(pb).to match(/\Apb_\h{16}\z/)

    within(tenant) { SiteMembership.find_by(user: viewer, site: site).update!(role: "resident") }
    sign_in(viewer)
    post "/cameras/#{garagem.id}/ao-vivo?pb=#{pb}", params: "v=0 oferta", headers: { "CONTENT_TYPE" => "application/sdp" }
    expect(response).to have_http_status(:not_found)
    get "/cameras/#{garagem.id}/mse?pb=#{pb}", headers: ws_headers, env: { "rack.hijack" => -> { StringIO.new } }
    expect(response).to have_http_status(:not_found)
    get "/cameras/#{garagem.id}/hls?pb=#{pb}"
    expect(response).to have_http_status(:not_found)
    delete "/cameras/#{garagem.id}/reproduzir", params: { pb: pb }
    expect(Drivers::Go2rtc.playback_owner(pb)).to include("user" => owner.id) # não parou a de outra pessoa
    get "/cameras/#{garagem.id}/hls/#{Cameras::HlsToken.generate(garagem, viewer, pb)}/stream.m3u8"
    expect(response).to have_http_status(:not_found)
  ensure
    travel_back
  end

  it "C5 limite de vídeos abertos por pessoa (CAMERA_STREAMS_PER_USER)" do
    ENV["CAMERA_STREAMS_PER_USER"] = "1"
    stub_request(:get, "#{go}/api/stream.m3u8?src=#{garagem.id}&mp4=").to_return(body: "#EXTM3U\nhls/playlist.m3u8?id=Sess1\n")
    get "/cameras/#{garagem.id}/hls/#{Cameras::HlsToken.generate(garagem, owner, garagem.id)}/stream.m3u8"
    expect(response).to have_http_status(:ok)
    stub_request(:get, "#{go}/api/stream.m3u8?src=#{garagem.id}&mp4=").to_return(body: "#EXTM3U\nhls/playlist.m3u8?id=Sess2\n")
    get "/cameras/#{garagem.id}/hls/#{Cameras::HlsToken.generate(garagem, owner, garagem.id)}/stream.m3u8"
    expect(response).to have_http_status(:too_many_requests)
    get "/cameras/#{garagem.id}/hls/#{Cameras::HlsToken.generate(garagem, viewer, garagem.id)}/stream.m3u8"
    expect(response).to have_http_status(:ok) # o limite é por pessoa
  end

  it "C6 senha da câmera não aparece em resposta, mensagem de erro nem log" do
    logged = StringIO.new
    allow(Rails.logger).to receive_messages(warn: nil, info: nil)
    allow(Rails.logger).to receive(:warn) { |m| logged.puts(m) }
    allow(Rails.logger).to receive(:info) { |m| logged.puts(m) }

    sign_in(owner)
    stub_request(:get, %r{#{go}/api/frame\.jpeg}).to_return(body: "JPEG")
    get "/cameras/#{garagem.id}"
    expect(response.body).not_to include("s3nhaDVR")
    get "/api/v1/sites/#{site.id}/cameras", headers: auth_headers(owner)
    expect(response.body).not_to include("s3nhaDVR")
    get "/api/v1/points/#{garagem.id}", headers: auth_headers(owner)
    expect(response.body).not_to include("s3nhaDVR")
    get "/api/v1/sites/#{site.id}/devices", headers: auth_headers(owner)
    expect(response.body).not_to include("s3nhaDVR")

    stub_request(:post, "#{go}/api/webrtc?src=#{garagem.id}").to_return(body: "v=0 resposta")
    post "/cameras/#{garagem.id}/ao-vivo", params: "v=0 oferta", headers: { "CONTENT_TYPE" => "application/sdp" }
    expect(response.body).to eq("v=0 resposta")

    # Câmera de nuvem cujo plugin falha com o endereço na mensagem: a senha não vai para a tela.
    cloud = within(tenant) { create(:point, device: dvr, name: "Nuvem", capability: "stream", address: { "on_demand" => true }) }
    plugin = double(stream_url: nil)
    allow(plugin).to receive(:stream_url).and_raise(URI::InvalidURIError, "bad URI: rtsp://admin:s3nhaDVR@10.0.0.9:554/x")
    allow_any_instance_of(Device).to receive(:integration).and_return(double(plugin: plugin)) # rubocop:disable RSpec/AnyInstance
    expect { Drivers::Go2rtc.on_demand(cloud) }.to raise_error(Drivers::Go2rtc::Error) { |e| expect(e.message).not_to include("s3nhaDVR") }
    expect(Drivers::Go2rtc.redact("rtsp://admin:s3nhaDVR@10.0.0.9/x e http://u:p@h")).to eq("rtsp://***@10.0.0.9/x e http://***@h")
    expect(Drivers::Go2rtc.redact("rtsp://u:p@ss@10.0.0.9/x")).to eq("rtsp://***@10.0.0.9/x")
    expect(logged.string).not_to include("s3nhaDVR")
  end
end
