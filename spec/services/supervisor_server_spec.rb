require "rails_helper"
require Rails.root.join("supervisor/server").to_s

# Supervisor (supervisor/server.rb) com um Docker de mentira: só apps do
# catálogo, só containers com o label, token obrigatório.
RSpec.describe Supervisor::App do
  before { allow(Supervisor).to receive(:log) }

  let(:token) { "t" * 40 }
  let(:docker) { FakeDocker.new }
  let(:app) { described_class.new(docker: docker, token: token, network: "ma-apps", project: "minha-automacao", env: { "MQTT_PASSWORD" => "mq", "DB_PASSWORD" => "nunca" }) }

  def req(method, path, body = nil, auth: token)
    env = Rack::MockRequest.env_for(path, method: method, input: body&.to_json, "HTTP_AUTHORIZATION" => "Bearer #{auth}")
    status, _h, out = app.call(env)
    [ status, JSON.parse(out.join) ]
  end

  def wait_idle(key)
    50.times do
      break unless req("GET", "/apps/#{key}").last.dig("data", "busy")

      sleep 0.02
    end
  end

  it "exige o token (menos /health) e só conhece apps do catálogo" do
    expect(req("GET", "/health", auth: "").first).to eq(200)
    expect(req("GET", "/apps", auth: "errado").first).to eq(401)
    expect(described_class.new(docker: docker, token: "", network: "x", project: "y").call(Rack::MockRequest.env_for("/apps")).first).to eq(401)
    expect(req("GET", "/apps/nao_existe").first).to eq(404)
    expect(req("GET", "/outra").first).to eq(404)
    expect(req("PATCH", "/apps/uptime_kuma/x").first).to eq(404)
  end

  it "lista o catálogo com o estado de cada app; sistema pelo serviço do compose" do
    docker.add(labels: { "com.docker.compose.project" => "minha-automacao", "com.docker.compose.service" => "mosquitto" })
    docker.add(labels: { "com.docker.compose.project" => "outro", "com.docker.compose.service" => "go2rtc" })
    docker.add(labels: { "tunel" => "1" }) # container de fora: nunca aparece
    status, body = req("GET", "/apps")
    expect(status).to eq(200)
    by_key = body["data"].index_by { |s| s["key"] }
    expect(by_key["mosquitto"]).to include("installed" => true, "system" => true, "state" => "running", "version" => "2.0.20", "memory_mb" => 42.5)
    expect(by_key["go2rtc"]["installed"]).to be(false)
    expect(by_key["uptime_kuma"]["installed"]).to be(false)
  end

  it "instala em segundo plano, inicia, para, reinicia, lê o log, reconfigura, atualiza e desinstala" do
    status, body = req("POST", "/apps/uptime_kuma/install", { boot: true })
    expect([ status, body.dig("data", "busy") ]).to eq([ 202, "Instalando" ])
    wait_idle("uptime_kuma")
    st = req("GET", "/apps/uptime_kuma").last["data"]
    expect(st).to include("installed" => true, "state" => "running", "boot" => true, "watchdog" => true, "version" => "1.23.16")
    expect(docker.pulled).to eq([ "louislam/uptime-kuma:1.23.16" ])
    expect(docker.volumes.keys).to eq([ "ma-app-uptime_kuma-data" ])
    create = docker.calls.find { |c| c[1] == "/containers/create" }
    expect(create[3]).to eq(name: "ma-app-uptime_kuma")
    expect(create[2]["Env"].join).not_to include("nunca")
    expect(req("POST", "/apps/uptime_kuma/install").first).to eq(409)

    docker.containers_by_id.values.last["State"]["Health"] = { "Status" => "unhealthy" }
    stopped = req("POST", "/apps/uptime_kuma/stop").last["data"]
    expect(stopped.values_at("state", "health")).to eq([ "exited", nil ])
    expect(req("POST", "/apps/uptime_kuma/start").last.dig("data", "state")).to eq("running")
    expect(req("POST", "/apps/uptime_kuma/restart").first).to eq(200)
    expect(req("POST", "/apps/uptime_kuma/kill").first).to eq(422)
    expect(req("GET", "/apps/uptime_kuma/logs?lines=5000").last.dig("data", "lines")).to include("linha 2 (1000)")

    expect(req("PUT", "/apps/uptime_kuma/config", { boot: false, watchdog: true }).last["data"]).to include("boot" => false, "watchdog" => true)
    expect(req("PUT", "/apps/uptime_kuma/config", { options: {} }).first).to eq(202)
    wait_idle("uptime_kuma")
    expect(req("GET", "/apps/uptime_kuma").last.dig("data", "watchdog")).to be(true)

    allow(AppCatalog.find("uptime_kuma")).to receive(:version).and_return("2.0.0")
    expect(req("POST", "/apps/uptime_kuma/update").first).to eq(202)
    wait_idle("uptime_kuma")
    expect(req("GET", "/apps/uptime_kuma").last.dig("data", "version")).to eq("2.0.0")

    expect(req("DELETE", "/apps/uptime_kuma?keep_data=1").last.dig("data", "installed")).to be(false)
    expect(docker.volumes).not_to be_empty
    req("POST", "/apps/uptime_kuma/install", {})
    wait_idle("uptime_kuma")
    req("DELETE", "/apps/uptime_kuma")
    expect(docker.volumes).to be_empty
    expect(req("DELETE", "/apps/uptime_kuma").first).to eq(404)
  end

  it "valida as opções pelo schema e guarda segredo só no env do container" do
    status, body = req("POST", "/apps/zigbee2mqtt/install", { options: { serial_port: "/etc/shadow" } })
    expect([ status, body["errors"].keys ]).to eq([ 422, [ "serial_port" ] ])

    req("POST", "/apps/code_server/install", { options: { password: "segredo123" } })
    wait_idle("code_server")
    c = docker.containers([ "#{AppCatalog::LABEL}=code_server" ]).first
    expect(c.dig("Config", "Env")).to include("PASSWORD=segredo123")
    expect(c.dig("Config", "Labels", "minha-automacao.options")).not_to include("segredo123")
    req("PUT", "/apps/code_server/config", { options: { password: "" } })
    wait_idle("code_server")
    c = docker.containers([ "#{AppCatalog::LABEL}=code_server" ]).first
    expect(c.dig("Config", "Env")).to include("PASSWORD=segredo123")

    req("POST", "/apps/zigbee2mqtt/install", { options: { serial_port: "/dev/ttyUSB0" } })
    wait_idle("zigbee2mqtt")
    c = docker.containers([ "#{AppCatalog::LABEL}=zigbee2mqtt" ]).first
    expect(c.dig("Config", "Env")).to include("ZIGBEE2MQTT_CONFIG_MQTT_PASSWORD=mq")
    create = docker.calls.reverse.find { |x| x[1] == "/containers/create" }
    expect(create[2].dig("HostConfig", "NetworkMode")).to eq("ma-apps")
  end

  it "app do sistema só reinicia e mostra log; nada de instalar, parar ou desinstalar" do
    docker.add(labels: { "com.docker.compose.project" => "minha-automacao", "com.docker.compose.service" => "go2rtc" })
    expect(req("POST", "/apps/go2rtc/restart").first).to eq(200)
    expect(req("POST", "/apps/go2rtc/stop").first).to eq(422)
    expect(req("POST", "/apps/go2rtc/install").first).to eq(422)
    expect(req("PUT", "/apps/go2rtc/config", {}).first).to eq(422)
    expect(req("POST", "/apps/go2rtc/update").first).to eq(422)
    expect(req("DELETE", "/apps/go2rtc").first).to eq(422)
    expect(req("GET", "/apps/go2rtc/logs").first).to eq(200)
  end

  it "responde 404 para app não instalado e anota a falha da instalação" do
    %w[stop].each { |a| expect(req("POST", "/apps/node_red/#{a}").first).to eq(404) }
    expect(req("PUT", "/apps/node_red/config", {}).first).to eq(404)
    expect(req("POST", "/apps/node_red/update").first).to eq(404)
    expect(req("GET", "/apps/node_red/logs").first).to eq(422)

    allow(docker).to receive(:pull).and_raise(Supervisor::Error, "manifest unknown")
    req("POST", "/apps/node_red/install", {})
    sleep 0.05
    expect(req("GET", "/apps/node_red").last.dig("data", "error")).to eq("manifest unknown")
    allow(docker).to receive(:containers).and_raise(ArgumentError)
    expect(req("GET", "/apps").first).to eq(500)
  end

  it "watchdog reinicia app sem saúde com política de reinício" do
    sick = docker.add(labels: { AppCatalog::LABEL => "node_red" }, health: "unhealthy", policy: "on-failure")
    docker.add(labels: { AppCatalog::LABEL => "esphome" }, health: "unhealthy", policy: "no")
    docker.add(labels: { AppCatalog::LABEL => "frigate" }, health: "unhealthy", policy: "unless-stopped", state: "exited")
    app.watchdog!
    expect(docker.calls.map { |c| c[1] }).to eq([ "/containers/#{sick}/restart" ])
  end

  describe "GET /system/services (issues#154)" do
    let(:meminfo) do
      Rails.root.join("tmp/meminfo-#{SecureRandom.hex(4)}").tap { |f| File.write(f, "MemTotal:        8048640 kB\nMemFree:  100 kB\nMemAvailable:    2048000 kB\n") }
    end
    let(:app) { described_class.new(docker: docker, token: token, network: "ma-apps", project: "minha-automacao", env: {}, meminfo: meminfo.to_s) }

    after { FileUtils.rm_f(meminfo) }

    it "lista compose, apps e túnel com memória e CPU; parado sem números; sonda e atualizador fora; erro só tira os números" do
      compose = ->(svc, **o) { docker.add(labels: { "com.docker.compose.project" => "minha-automacao", "com.docker.compose.service" => svc }, **o) }
      web = compose.("web")
      worker = compose.("worker")
      compose.("go2rtc", state: "exited")
      docker.add(labels: { "com.docker.compose.project" => "outro", "com.docker.compose.service" => "db" })
      kuma = docker.add(labels: { AppCatalog::LABEL => "uptime_kuma" })
      docker.add(labels: { described_class::REMOTE_LABEL => "cloudflare" })
      docker.add(labels: { described_class::PROBE_LABEL => "1" })
      docker.add(labels: { described_class::UPDATER_LABEL => "1" })
      gone = compose.("sumiu")
      allow(docker).to receive(:inspect).and_call_original
      allow(docker).to receive(:inspect).with(gone).and_return("message" => "No such container") # removido entre a lista e o inspect (404)
      docker.usage_by_id = { web => { memory_mb: 412.3, cpu_pct: 3.2 }, kuma => { memory_mb: 80.0, cpu_pct: 0.4 },
                             worker => Supervisor::Error.new("sumiu") }

      status, body = req("GET", "/system/services")
      expect(status).to eq(200)
      expect(body.dig("data", "host")).to eq("memory_mb" => 7860, "memory_free_mb" => 2000)
      rows = body.dig("data", "services").index_by { |r| r["name"] }
      expect(rows.keys).to contain_exactly("web", "worker", "go2rtc", "uptime_kuma", "remote")
      expect(rows["web"]).to eq("name" => "web", "kind" => "system", "state" => "running", "memory_mb" => 412.3, "cpu_pct" => 3.2)
      expect(rows["uptime_kuma"]).to include("kind" => "app", "memory_mb" => 80.0)
      expect(rows["go2rtc"]).to eq("name" => "go2rtc", "kind" => "system", "state" => "exited")
      expect(rows["worker"]).to eq("name" => "worker", "kind" => "system", "state" => "running")
      expect(rows["remote"]).to include("kind" => "system", "memory_mb" => 42.5)
      expect(docker.calls).to be_empty # só leitura
    end

    it "exige o token e não quebra sem /proc/meminfo" do
      expect(req("GET", "/system/services", auth: "errado").first).to eq(401)
      FileUtils.rm_f(meminfo)
      expect(req("GET", "/system/services").last["data"]).to eq("host" => {}, "services" => [])
    end
  end

  # Revisão de segurança, parte 3 (docs/seguranca.md, item 3.9): só o Rails fala com o supervisor e ele
  # só mexe nos containers dos aplicativos.
  describe "segurança (parte 3)" do
    def raw(path, auth = nil, method: "GET", body: nil)
      env = Rack::MockRequest.env_for(path, method: method, input: body&.to_json)
      env["HTTP_AUTHORIZATION"] = auth if auth
      app.call(env).first
    end

    let(:digest) { "sha256:#{'b' * 64}" }
    let(:third) do
      { "name" => "Terceiro", "category" => "Teste", "icon" => "cube", "description" => "Teste", "image" => "ghcr.io/terceiro/app", "version" => "1.0",
        "digest" => digest, "network" => "apps", "ports" => [ { "container" => 8080, "host" => 18_081 } ] }
    end

    it "SUP1 token errado, ausente, só o prefixo ou com o mesmo tamanho = 401; sem SUPERVISOR_TOKEN recusa tudo" do
      expect(raw("/apps")).to eq(401)
      expect(raw("/apps", "Bearer ")).to eq(401)
      expect(raw("/apps", "Bearer #{'t' * 39}u")).to eq(401)
      expect(raw("/apps", "Bearer #{token}x")).to eq(401)
      expect(raw("/apps", "Basic #{token}")).to eq(401)
      expect(raw("/system/update", "Bearer errado", method: "POST", body: { image: "x" })).to eq(401)
      expect(raw("/apps", "Bearer #{token}")).to eq(200)

      allow(Rack::Utils).to receive(:secure_compare).and_call_original
      raw("/apps", "Bearer quase")
      expect(Rack::Utils).to have_received(:secure_compare).with("quase", token) # tempo constante

      open_app = described_class.new(docker: docker, token: nil, network: "x", project: "y")
      [ "", "Bearer ", "Bearer x" ].each do |h|
        expect(open_app.call(Rack::MockRequest.env_for("/system/host/reboot", method: "POST", "HTTP_AUTHORIZATION" => h)).first).to eq(401)
      end
      expect(docker.calls).to be_empty
      expect(File.read(Rails.root.join("supervisor/server.rb"))).to include('abort("[supervisor] SUPERVISOR_TOKEN ausente ou curto") if token.length < 32')
    end

    it "SUP2 :8099 só na rede interna do compose e o token é obrigatório no compose" do
      compose = YAML.safe_load_file(Rails.root.join("docker-compose.local.yml"), aliases: true)
      sup = compose.dig("services", "supervisor")
      expect(sup).not_to have_key("ports")
      expect(sup["network_mode"]).to be_nil
      expect(Array(sup["networks"])).not_to include("apps") # os apps instalados não alcançam o supervisor
      expect(sup.dig("environment", "SUPERVISOR_TOKEN")).to start_with("${SUPERVISOR_TOKEN:?")
      expect(File.read(Rails.root.join("docker-compose.demo.yml"))).not_to include("supervisor") # a demo não tem supervisor
    end

    it "SUP3 container sem o label minha-automacao.app não é tocado, nem com o nome do app" do
      foreign = docker.add(labels: { "com.docker.compose.service" => "web", "name" => "ma-app-uptime_kuma" })
      expect(req("POST", "/apps/uptime_kuma/restart").first).to eq(404)
      expect(req("POST", "/apps/uptime_kuma/stop").first).to eq(404)
      expect(req("DELETE", "/apps/uptime_kuma").first).to eq(404)
      expect(req("GET", "/apps/uptime_kuma/logs").first).to eq(422)
      expect(docker.calls.map { |c| c[1] }.grep(/#{foreign}/)).to be_empty
      expect(docker.containers_by_id).to have_key(foreign)

      docker.add(labels: { "com.docker.compose.project" => "minha-automacao", "com.docker.compose.service" => "mosquitto" })
      expect(req("POST", "/apps/mosquitto/stop")).to match([ 422, include("error" => "Ação não permitida.") ]) # do sistema: só reiniciar
      expect(req("DELETE", "/apps/mosquitto").first).to eq(422)
      expect(req("PUT", "/apps/mosquitto/config", { options: {} }).first).to eq(422)
    end

    it "SUP4 app de terceiro sem cap_add, sysctls, devices nem porta baixa, barrado no supervisor" do
      bad = {
        "cap_add" => third.merge("cap_add" => [ "NET_ADMIN" ]),
        "sysctls" => third.merge("sysctls" => { "net.ipv4.ip_forward" => 1 }),
        "device" => third.merge("options" => [ { "key" => "usb", "label" => "USB", "type" => "device", "path" => "/dev/usb" } ]),
        "porta baixa" => third.merge("ports" => [ { "container" => 53, "host" => 53, "protocol" => "udp" } ]),
        "porta reservada" => third.merge("ports" => [ { "container" => 5432, "host" => 5432 } ]),
        "rede do host" => third.merge("network" => "host"),
        "privileged" => third.merge("privileged" => true),
        "segredo do servidor" => third.merge("server_env" => { "X" => "MQTT_PASSWORD" })
      }
      bad.each do |what, manifest|
        status, body = req("POST", "/apps/terceiro_x/install", { manifest: manifest })
        expect(status).to eq(422), what
        expect(body["error"]).to be_present
      end
      expect(docker.calls.select { |c| c[1] == "/containers/create" }).to be_empty
      expect { AppCatalog.third_party("terceiro_x", bad["device"]) }.to raise_error(AppCatalog::Invalid, /device/) # a loja (AppRepos) barra igual

      expect(req("POST", "/apps/terceiro_x/install", { manifest: third }).first).to eq(202)
      wait_idle("terceiro_x")
      host = docker.calls.find { |c| c[1] == "/containers/create" }[2]["HostConfig"]
      expect(host).to include("Privileged" => false, "NetworkMode" => "ma-apps", "Devices" => [])
      expect(host.keys).not_to include("CapAdd", "Sysctls", "PidMode", "IpcMode")
    end

    it "SUP5 opção do pedido não injeta caminho do host nem parâmetro do Docker" do
      evil = { "serial_port" => "/dev/../etc/shadow", "network_address" => "tcp://h:1\nPrivileged=true" }
      status, body = req("POST", "/apps/zigbee2mqtt/install", { options: evil, Binds: [ "/:/host" ], HostConfig: { "Privileged" => true }, image: "evil:latest" })
      expect(status).to eq(422)
      expect(body["errors"].keys).to include("serial_port", "network_address")

      ok = { "serial_port" => "/dev/ttyUSB0", "network_address" => "", "adapter" => "zstack" }
      expect(req("POST", "/apps/zigbee2mqtt/install", { options: ok, Binds: [ "/:/host" ], HostConfig: { "Privileged" => true }, image: "evil:latest" }).first).to eq(202)
      wait_idle("zigbee2mqtt")
      create = docker.calls.find { |c| c[1] == "/containers/create" }[2]
      expect(create["Image"]).to start_with("koenkk/zigbee2mqtt")
      expect(create.dig("HostConfig", "Binds")).to all(start_with("ma-app-zigbee2mqtt-"))
      expect(create.dig("HostConfig", "Devices")).to eq([ { "PathOnHost" => "/dev/ttyUSB0", "PathInContainer" => "/dev/zigbee", "CgroupPermissions" => "rwm" } ])
      expect(create.dig("HostConfig", "Privileged")).to be(false)

      expect(req("POST", "/system/update", { image: "ghcr.io/outro/imagem:1" }).first).to eq(422)
      expect(req("POST", "/system/restore", { file: "../../etc/passwd.sql.gz", source: "backups" }).first).to eq(422)
      expect(req("GET", "/system/logs?service=db").first).to eq(422)
    end
  end
end

RSpec.describe Supervisor::Docker do
  # Servidor HTTP de mentira num socket unix: responde pelo caminho pedido.
  def serve(responses)
    path = Rails.root.join("tmp/docker-test-#{SecureRandom.hex(4)}.sock").to_s
    server = UNIXServer.new(path)
    thread = Thread.new do
      loop do
        s = server.accept
        line = s.gets
        len = 0
        while (h = s.gets) && h != "\r\n"
          len = h.split(":").last.to_i if h.downcase.start_with?("content-length")
        end
        s.read(len) if len.positive?
        code, body = responses.find { |k, _| line.include?(k) }&.last || [ 200, "{}" ]
        s.write("HTTP/1.1 #{code} OK\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
        s.close
      end
    end
    yield described_class.new(path)
  ensure
    thread&.kill
    server&.close
    FileUtils.rm_f(path)
  end

  it "fala HTTP pelo socket: lista, puxa imagem, lê log multiplexado e memória" do
    frame = ->(text) { [ 1, 0, 0, 0, text.bytesize ].pack("CCCCN") + text }
    serve("/containers/json" => [ 200, '[{"Id":"a"}]' ], "/images/create?fromImage=x&tag=1" => [ 200, "{\"status\":\"ok\"}\n" ],
          "/images/create?fromImage=bad" => [ 200, "{\"error\":\"denied\"}\n" ], "/logs" => [ 200, frame.call("olá\n") + frame.call("fim\n") ],
          "/stats" => [ 200, '{"memory_stats":{"usage":10485760,"stats":{"inactive_file":0}}}' ],
          "/containers/z/json" => [ 404, '{"message":"no such container"}' ], "/containers/e/json" => [ 500, '{"message":"boom"}' ]) do |d|
      expect(d.containers([ "x" ])).to eq([ { "Id" => "a" } ])
      expect { d.pull("x:1") }.not_to raise_error
      expect { d.pull("bad:1") }.to raise_error(Supervisor::Error, "denied")
      expect(d.logs("a", 10)).to eq("olá\nfim\n")
      expect(d.memory_mb("a")).to eq(10.0)
      expect(d.call(:get, "/containers/z/json").first).to eq(404)
      expect { d.inspect("e") }.to raise_error(Supervisor::Error, "boom")
    end
  end

  it "lê memória e CPU sem one-shot (com o precpu do Docker)" do
    stats = { memory_stats: { usage: 524_288_000, stats: { inactive_file: 104_857_600 } },
              cpu_stats: { cpu_usage: { total_usage: 3_000_000 }, system_cpu_usage: 200_000_000, online_cpus: 4 },
              precpu_stats: { cpu_usage: { total_usage: 1_000_000 }, system_cpu_usage: 100_000_000 } }.to_json
    serve("/containers/a/stats?stream=0 " => [ 200, stats ]) do |d|
      expect(d.usage("a")).to eq(memory_mb: 400.0, cpu_pct: 8.0) # 2M/100M × 4 × 100
    end
  end

  it "conta a CPU como o docker stats" do
    base = { "cpu_stats" => { "cpu_usage" => { "total_usage" => 50, "percpu_usage" => [ 1, 2 ] }, "system_cpu_usage" => 1100 },
             "precpu_stats" => { "cpu_usage" => { "total_usage" => 0 }, "system_cpu_usage" => 100 } }
    expect(described_class.cpu_of(base)).to eq(10.0) # 50/1000 × 2 cpus × 100
    expect(described_class.cpu_of(base.merge("precpu_stats" => {}))).to be_nil # one-shot: sem leitura anterior
    expect(described_class.cpu_of(base.deep_merge("cpu_stats" => { "system_cpu_usage" => 100 }))).to eq(0.0)
  end
end
