require "rails_helper"

# issues#140: câmeras só sob demanda. Pré-carga opcional, quadro da IA/aviso pelo snapshot HTTP do DVR,
# nada em segundo plano abrindo RTSP sem consumidor e a contagem das conexões abertas (Saúde, Sistema e
# resumo do integrador).
RSpec.describe "Câmeras sob demanda" do
  let(:tenant) { create(:tenant) }
  let(:site) { within(tenant) { create(:site, name: "Casa") } }
  let(:base) { "http://go2rtc:1984" }
  let(:password) { "s3nh@:x/y" }
  let(:cache) { ActiveSupport::Cache::MemoryStore.new }
  let(:digest) { { "WWW-Authenticate" => 'Digest realm="DVR", nonce="abc123", qop="auth"' } }
  let(:jpeg) { "\xFF\xD8\xFF\xE0quadro".b }
  let!(:cameras) do
    import([ { name: "DVR Intelbras", host: "192.168.0.20", username: "admin", password: password,
               streams: [ { "name" => "Garagem", "path" => "/cam/realmonitor?channel=3&subtype=1" } ] },
             { name: "NVR Hikvision", host: "192.168.0.30", username: "admin", password: password,
               streams: [ { "name" => "Portão", "path" => "/Streaming/Channels/1702" } ] },
             { name: "Avulsa", host: "192.168.0.40", streams: [ { "name" => "Quintal", "path" => "/live" } ] } ])
  end

  around do |ex|
    old = ENV.to_h.slice("GO2RTC_URL", "CAMERA_PRELOAD")
    ENV["GO2RTC_URL"] = "http://go2rtc:1984"
    ENV.delete("CAMERA_PRELOAD")
    ActsAsTenant.with_tenant(tenant) { ex.run }
  ensure
    %w[GO2RTC_URL CAMERA_PRELOAD].each { |k| old.key?(k) ? ENV[k] = old[k] : ENV.delete(k) }
    FileUtils.rm_rf(Drivers::Go2rtc::SNAPSHOT_DIR)
  end

  before { allow(Rails).to receive(:cache).and_return(cache) }

  def import(list) = Drivers::Go2rtc.import!(site, list.map(&:stringify_keys))
  def stream(name) = Point.find_by!(name: name)

  describe "pré-carga (critério 1)" do
    it "vem desligada: sem a variável ou com off fica desligada; só on liga" do
      expect(Cameras::Warmer.enabled?).to be(false)
      ENV["CAMERA_PRELOAD"] = "off"
      expect(Cameras::Warmer.enabled?).to be(false)
      ENV["CAMERA_PRELOAD"] = "on"
      expect(Cameras::Warmer.enabled?).to be(true)
    end
  end

  describe "quadro da IA e do aviso (Cameras::Still, critério 2)" do
    it "Dahua/Intelbras: snapshot.cgi do canal com Digest, sem tocar no go2rtc, e guarda no tmp/snapshots" do
      dvr = stub_request(:get, "http://192.168.0.20/cgi-bin/snapshot.cgi?channel=3")
            .to_return({ status: 401, headers: digest }, { status: 200, body: jpeg })
      expect(Cameras::Still.fetch(stream("Garagem"))).to eq(jpeg)
      expect(a_request(:get, "http://192.168.0.20/cgi-bin/snapshot.cgi?channel=3")
               .with { |r| r.headers["Authorization"].to_s.start_with?("Digest ") && r.headers["Authorization"].exclude?(password) }).to have_been_made
      expect(Drivers::Go2rtc::SNAPSHOT_DIR.join("#{stream('Garagem').id}.jpg").binread).to eq(jpeg)
      expect(Cameras::Still.fetch(stream("Garagem"))).to eq(jpeg) # dentro do SNAPSHOT_TTL: mesmo quadro, sem novo pedido
      expect(dvr).to have_been_requested.twice # o desafio e o pedido com Digest, uma vez só
      expect(a_request(:any, /go2rtc/)).not_to have_been_made
    end

    it "Hikvision: ISAPI picture do canal, na porta do aparelho (address.http_port)" do
      d = Device.find_by!(name: "NVR Hikvision")
      d.update!(address: d.address.merge("http_port" => 8080))
      stub_request(:get, "http://192.168.0.30:8080/ISAPI/Streaming/channels/1701/picture").to_return(status: 200, body: jpeg)
      expect(Cameras::Still.fetch(stream("Portão"))).to eq(jpeg)
    end

    it "sem perfil ou com address.snapshot off: go2rtc, como antes" do
      frame = stub_request(:get, "#{base}/api/frame.jpeg").with(query: hash_including({})).to_return(body: jpeg)
      expect(Cameras::Still.fetch(stream("Quintal"))).to eq(jpeg)
      d = Device.find_by!(name: "DVR Intelbras")
      d.update!(address: d.address.merge("snapshot" => "off"))
      expect(Cameras::Still.fetch(stream("Garagem"))).to eq(jpeg)
      expect(frame).to have_been_requested.twice
      expect(a_request(:get, /192\.168\.0\.20/)).not_to have_been_made
    end

    it "falha do DVR (fora do ar, 500 ou resposta que não é JPEG) cai no go2rtc" do
      stub_request(:get, "#{base}/api/frame.jpeg").with(query: hash_including({})).to_return(body: jpeg)
      stub_request(:get, "http://192.168.0.20/cgi-bin/snapshot.cgi?channel=3").to_raise(Errno::EHOSTUNREACH)
      expect(Cameras::Still.fetch(stream("Garagem"))).to eq(jpeg)
      FileUtils.rm_rf(Drivers::Go2rtc::SNAPSHOT_DIR)
      stub_request(:get, "http://192.168.0.30/ISAPI/Streaming/channels/1701/picture").to_return(status: 200, body: "<html>erro</html>")
      expect(Cameras::Still.fetch(stream("Portão"))).to eq(jpeg)
    end

    it "401 (senha errada) põe o aparelho em espera: vai ao go2rtc sem novo pedido ao DVR, e a senha não aparece no log" do
      io = StringIO.new
      allow(Rails).to receive(:logger).and_return(ActiveSupport::Logger.new(io))
      dvr = stub_request(:get, "http://192.168.0.20/cgi-bin/snapshot.cgi?channel=3").to_return(status: 401, headers: digest)
      frame = stub_request(:get, "#{base}/api/frame.jpeg").with(query: hash_including({})).to_return(body: jpeg)

      expect(Cameras::Still.fetch(stream("Garagem"))).to eq(jpeg)
      FileUtils.rm_rf(Drivers::Go2rtc::SNAPSHOT_DIR)
      expect(Cameras::Still.fetch(stream("Garagem"))).to eq(jpeg)
      expect(dvr).to have_been_requested.twice # o desafio e a resposta com Digest da primeira vez; depois, nada
      expect(frame).to have_been_requested.twice
      expect(Cameras::Still.held?(stream("Garagem").device)).to be(true)
      expect(io.string).to include("quadro do DVR")
      expect(io.string).not_to include(password, ERB::Util.url_encode(password), "admin:")

      travel(Cameras::Still::AUTH_HOLD + 1.second) do
        FileUtils.rm_rf(Drivers::Go2rtc::SNAPSHOT_DIR)
        cache.cleanup
        Cameras::Still.fetch(stream("Garagem"))
        expect(dvr).to have_been_requested.times(4) # espera vencida: tenta de novo
      end
    end

    it "a mensagem de erro do DVR nunca leva a senha nem a URL com credencial" do
      stub_request(:get, "http://192.168.0.20/cgi-bin/snapshot.cgi?channel=3").to_return(status: 401, headers: digest)
      d = stream("Garagem").device
      http = Cameras::Http.new(host: "192.168.0.20", port: 80, username: "admin", password: password)
      expect { http.get("/cgi-bin/snapshot.cgi?channel=3") }.to raise_error(Cameras::AuthError) { |e| expect(e.message).not_to include(password, "admin", "192.168.0.20") }
      expect(Cameras::Still.target(stream("Garagem"))).to eq([ "/cgi-bin/snapshot.cgi?channel=3", 80 ])
      expect(Cameras::Still.target(stream("Garagem")).join).not_to include(d.credential)
    end

    it "resposta HTTP malformada do DVR vira Cameras::Error (o Still cai no go2rtc)" do
      stub_request(:get, "http://192.168.0.20/cgi-bin/snapshot.cgi?channel=3").to_raise(Net::HTTPBadResponse)
      http = Cameras::Http.new(host: "192.168.0.20", port: 80, username: "admin", password: password)
      expect { http.get("/cgi-bin/snapshot.cgi?channel=3") }.to raise_error(Cameras::Error)
    end

    it "a IA e o aviso usam o ponto único" do
      stub_request(:get, "http://192.168.0.20/cgi-bin/snapshot.cgi?channel=3").to_return(status: 200, body: jpeg)
      ctx = Struct.new(:points) { def point(id) = points[id] }.new({ stream("Garagem").id => stream("Garagem") })
      images, notes = Ai::Images.collect(ctx, [ stream("Garagem").id ], "")
      expect(images.first[:data]).to eq(Base64.strict_encode64(jpeg))
      expect(notes).to eq([])

      blob, trace = Automations::ActionTypes::NotifyAction.camera_image(Struct.new(:ctx).new(ctx), { "camera" => stream("Garagem").id })
      expect(blob.download).to eq(jpeg)
      expect(trace).to eq("com quadro de Garagem")
      expect(a_request(:any, /go2rtc/)).not_to have_been_made
    end
  end

  describe "nada em segundo plano abre RTSP sem consumidor (critério 3)" do
    it "sem gravação contínua e sem CAMERA_PRELOAD: nem pré-carga nem gravador, e nenhum pedido de vídeo ou quadro" do
      stub_request(:get, "#{base}/api/streams").to_return(body: "{}")
      stub_request(:put, %r{#{base}/api/streams}).to_return(status: 400)

      expect(Cameras::Warmer.enabled?).to be(false)
      expect(Recordings::Recorder.wanted).to eq([])
      Drivers::Go2rtc.sync!
      Recordings::Recorder.scan
      Health.run(tenant, only: "cameras")
      Integrations::SystemPlugin.camera_load(site)

      expect(a_request(:any, %r{/api/stream\.mp4})).not_to have_been_made
      expect(a_request(:any, %r{/api/frame\.jpeg})).not_to have_been_made
    end

    it "pré-carga e gravação se identificam ao go2rtc (User-Agent próprio)" do
      stub_request(:get, %r{#{base}/api/stream\.mp4}).to_return(body: "x" * 32)
      Cameras::Warmer.consume(stream("Quintal").id, limit: 16)
      expect(a_request(:get, %r{/api/stream\.mp4}).with(headers: { "User-Agent" => "MA-Warmer" })).to have_been_made
      Recordings.download(stream("Quintal"), 1, Pathname(Dir.mktmpdir).join("a.mp4"))
      expect(a_request(:get, %r{/api/stream\.mp4}).with(headers: { "User-Agent" => "MA-Recorder" })).to have_been_made
    end
  end

  # Formato real do go2rtc 1.9.9 (conferido em 06/12/2026): produtor parado = só "url"; aberto = a conexão inteira.
  def producer(active)
    return { "url" => "rtsp://admin:#{password}@192.168.0.20:554/x" } unless active

    { "id" => 2, "format_name" => "rtsp", "protocol" => "rtsp+tcp", "remote_addr" => "192.168.0.20:554",
      "url" => "rtsp://admin:#{password}@192.168.0.20:554/x", "user_agent" => "go2rtc/1.9.9", "medias" => [ "video, recvonly, H264" ],
      "receivers" => [ { "id" => 3, "codec" => { "codec_name" => "h264", "codec_type" => "video" }, "bytes" => 58_544, "packets" => 59 } ],
      "bytes_recv" => 59_280 }
  end

  def consumer(agent, format = "mp4")
    { "id" => 1, "format_name" => format, "protocol" => "http", "remote_addr" => "172.18.0.5:37698", "user_agent" => agent,
      "medias" => [ "video, sendonly, H264" ], "bytes_send" => 60_111 }
  end

  def go2rtc_streams(body) = stub_request(:get, "#{base}/api/streams").to_return(body: body.to_json)

  describe "Saúde: conexões abertas (critério 4)" do
    let(:other) { create(:tenant) }

    it "conta por aparelho só os streams do tenant com produtor ativo e diz quem consome, sem IP, URL nem usuário" do
      foreign = within(other) { create(:point, capability: "stream", name: "Alheia", device: create(:device, site: create(:site))) }
      pb = "pb_0123456789abcdef"
      cache.write("go2rtc:pb:#{pb}", { "point" => stream("Garagem").id, "user" => 1 })
      go2rtc_streams(
        stream("Garagem").id => { "producers" => [ producer(true) ], "consumers" => [ consumer("MA-Live", "webrtc/json"), consumer("MA-Recorder") ] },
        pb => { "producers" => [ producer(true) ], "consumers" => [ consumer("Mozilla/5.0", "mse/fmp4") ] },
        stream("Portão").id => { "producers" => [ producer(true) ], "consumers" => [ consumer("MA-Warmer") ] },
        stream("Quintal").id => { "producers" => [ producer(false) ], "consumers" => nil },
        foreign.id => { "producers" => [ producer(true) ], "consumers" => [] },
        "manual" => { "producers" => [ producer(true) ], "consumers" => [] }
      )
      items = Health::Checks::CameraLoad.items(tenant)
      expect(items.map(&:key)).to eq([ "total", "device:#{Device.find_by!(name: 'DVR Intelbras').id}", "device:#{Device.find_by!(name: 'NVR Hikvision').id}" ])
      expect(items.first).to have_attributes(status: "ok", detail: "3 com câmera ou DVR · 0 sem consumidor")
      expect(items[1]).to have_attributes(title: "DVR Intelbras", detail: "2 aberta(s): 2 pessoa(s) ao vivo, 1 gravação(ões)")
      expect(items[2]).to have_attributes(title: "NVR Hikvision", detail: "1 aberta(s): 1 pré-carga(s)")
      text = items.map { |i| "#{i.title} #{i.detail}" }.join(" ")
      expect(text).not_to include("192.168", "admin", "rtsp", password)
    end

    it "stream com produtor e sem consumidor em leituras com 5 min ou mais de distância fica em atenção" do
      go2rtc_streams(stream("Garagem").id => { "producers" => [ producer(true) ], "consumers" => [] })
      first = Health::Checks::CameraLoad.items(tenant)
      expect(first.map(&:status)).to eq(%w[ok ok])
      expect(first.last.detail).to eq("1 aberta(s): 1 sem consumidor")
      travel(4.minutes) { expect(Health::Checks::CameraLoad.items(tenant).map(&:status)).to eq(%w[ok ok]) }
      travel(6.minutes) do
        items = Health::Checks::CameraLoad.items(tenant)
        expect(items.map(&:status)).to eq(%w[warn warn])
        expect(items.last.detail).to eq("1 aberta(s): 1 sem consumidor há 5 min ou mais")
      end

      # Ganhou consumidor: a marca some e a contagem recomeça.
      go2rtc_streams(stream("Garagem").id => { "producers" => [ producer(true) ], "consumers" => [ consumer("MA-Frame") ] })
      travel(7.minutes) { expect(Health::Checks::CameraLoad.items(tenant).map(&:status)).to eq(%w[ok ok]) }
    end

    it "produtor que fechou e reabriu sem consumidor recomeça a contagem de ocioso" do
      go2rtc_streams(stream("Garagem").id => { "producers" => [ producer(true) ], "consumers" => [] })
      expect(Health::Checks::CameraLoad.items(tenant).map(&:status)).to eq(%w[ok ok])

      go2rtc_streams(stream("Garagem").id => { "producers" => [ producer(false) ], "consumers" => nil })
      travel(3.minutes) { Health::Checks::CameraLoad.items(tenant) }

      go2rtc_streams(stream("Garagem").id => { "producers" => [ producer(true) ], "consumers" => [] })
      travel(6.minutes) { expect(Health::Checks::CameraLoad.items(tenant).map(&:status)).to eq(%w[ok ok]) }
    end

    it "sem nada aberto diz que não há conexão; sem GO2RTC_URL não traz item; go2rtc fora do ar é erro curto" do
      go2rtc_streams(stream("Garagem").id => { "producers" => [ producer(false) ], "consumers" => nil })
      expect(Health::Checks::CameraLoad.items(tenant).map(&:detail)).to eq([ "Nenhuma conexão aberta com câmera ou DVR" ])

      stub_request(:get, "#{base}/api/streams").to_raise(Errno::ECONNREFUSED)
      expect(Health::Checks::CameraLoad.items(tenant)).to contain_exactly(have_attributes(status: "error", title: "go2rtc"))

      ENV.delete("GO2RTC_URL")
      expect(Health::Checks::CameraLoad.items(tenant)).to eq([])
    end
  end

  describe "Sistema e resumo do integrador (critério 5)" do
    def metric(field) = Integrations::SystemPlugin::METRICS.fetch(field)[:read].call(site)

    it "produtores ativos e sem consumidor do local viram métrica; sem go2rtc, nil (sem ponto)" do
      go2rtc_streams(stream("Garagem").id => { "producers" => [ producer(true) ], "consumers" => [ consumer("MA-Live", "webrtc/json") ] },
                     stream("Portão").id => { "producers" => [ producer(true) ], "consumers" => [] },
                     stream("Quintal").id => { "producers" => [ producer(false) ] })
      expect(metric("camera_producers")).to eq(2)
      expect(metric("camera_producers_idle")).to eq(1)
      expect(Integrator::Report.cameras([ tenant.id ])).to eq("camera_producers" => 2, "camera_producers_idle" => 1)

      stub_request(:get, "#{base}/api/streams").to_raise(Errno::ECONNREFUSED)
      expect(metric("camera_producers")).to be_nil
      ENV.delete("GO2RTC_URL")
      expect(metric("camera_producers_idle")).to be_nil
    end

    it "o resumo traz os dois totais no bloco house, só números" do
      go2rtc_streams(stream("Portão").id => { "producers" => [ producer(true) ], "consumers" => [] })
      house = Integrator::Report.build["house"]
      expect(house).to include("camera_producers" => 1, "camera_producers_idle" => 1)
      expect(house.values).to all(be_a(Integer).or(be_nil))
    end
  end
end
