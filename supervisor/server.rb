# Supervisor dos aplicativos (F8g): o ÚNICO serviço que monta o socket do
# Docker. Ruby na própria imagem do app (zero imagem nova para enviar ao Dell e
# o catálogo vem versionado junto), só stdlib + puma/rack já instalados.
#
# API HTTP na rede interna do compose (porta 8099, sem publicar no host),
# com `Authorization: Bearer $SUPERVISOR_TOKEN`. Só opera apps do catálogo
# (lib/app_catalog.rb): imagem, portas, volumes, rede e devices vêm do
# manifesto; do pedido só as opções do schema. Só mexe em container com o
# label `minha-automacao.app`; apps "do sistema" (serviços do compose) só
# status, log e reiniciar.
require "json"
require "net/http"
require "socket"
require "rack"
require "securerandom"
require_relative "../lib/app_catalog"
require_relative "../lib/server_env_list"

module Supervisor
  Error = Class.new(StandardError)
  LOG = $stdout.tap { |io| io.sync = true }

  def self.log(msg) = LOG.puts("[supervisor] #{msg}")

  # Cliente mínimo da API do Docker pelo socket unix.
  class Docker
    class UnixHTTP < Net::HTTP
      def initialize(path, _port = nil) # Net::HTTP.new repassa (endereço, porta)
        super("localhost", 80)
        @sock_path = path
      end

      def connect
        @socket = Net::BufferedIO.new(UNIXSocket.new(@sock_path), read_timeout: @read_timeout)
        on_connect
      end
    end

    def initialize(path = "/var/run/docker.sock") = @path = path

    # → [status, corpo] (JSON quando der); erro do Docker (>= 400, fora 404/304) levanta.
    def call(method, path, body: nil, query: {}, timeout: 30)
      q = query.empty? ? "" : "?#{URI.encode_www_form(query)}"
      req = Net::HTTP.const_get(method.to_s.capitalize).new("#{path}#{q}", "Content-Type" => "application/json")
      req.body = JSON.generate(body) if body
      http = UnixHTTP.new(@path)
      http.read_timeout = timeout
      res = http.start { |h| h.request(req) }
      data = parse(res.body.to_s)
      code = res.code.to_i
      raise Error, (data.is_a?(Hash) && data["message"]) || "docker #{code}" if code >= 400 && code != 404

      [ code, data ]
    end

    def containers(labels) = call(:get, "/containers/json", query: { all: 1, filters: JSON.generate(label: labels) }).last
    def inspect(id) = call(:get, "/containers/#{id}/json").last

    def pull(ref)
      image, tag = ref.split(/:(?=[^:\/]+\z)/)
      _, body = call(:post, "/images/create", query: { fromImage: image, tag: tag }, timeout: 1800)
      events = body.is_a?(String) ? body.lines.map { |l| parse(l) } : [ body ] # progresso: um JSON por linha
      err = events.filter_map { |e| e["error"] if e.is_a?(Hash) }.first
      raise Error, err if err
    end

    def logs(id, lines, timestamps: true)
      _, body = call(:get, "/containers/#{id}/logs", query: { stdout: 1, stderr: 1, timestamps: timestamps ? 1 : 0, tail: lines })
      demux(body.to_s.b).force_encoding("UTF-8").scrub
    end

    def memory_mb(id)
      s = call(:get, "/containers/#{id}/stats", query: { stream: 0, "one-shot": 1 }).last
      m = s.is_a?(Hash) ? s["memory_stats"].to_h : {}
      return nil unless m["usage"]

      self.class.memory_of(s)
    end

    # Memória e CPU de uma leitura só (GET /system/services). Sem `one-shot`: o Docker espera
    # um ciclo (~1 s) e preenche o `precpu_stats`, senão a CPU sai zero.
    def usage(id)
      s = call(:get, "/containers/#{id}/stats", query: { stream: 0 }, timeout: 10).last
      s.is_a?(Hash) ? { memory_mb: self.class.memory_of(s), cpu_pct: self.class.cpu_of(s) } : {}
    end

    # usage − inactive_file (o que o `docker stats` mostra), em MB.
    def self.memory_of(stats)
      m = stats["memory_stats"].to_h
      return nil unless m["usage"]

      ((m["usage"] - m.dig("stats", "inactive_file").to_i) / 1_048_576.0).round(1)
    end

    # (cpu_delta / system_delta) × online_cpus × 100, como o `docker stats`; nil sem a leitura anterior.
    def self.cpu_of(stats)
      cpu, pre = stats["cpu_stats"].to_h, stats["precpu_stats"].to_h
      return nil unless cpu["system_cpu_usage"] && pre["system_cpu_usage"]

      sys = cpu["system_cpu_usage"].to_f - pre["system_cpu_usage"].to_f
      used = cpu.dig("cpu_usage", "total_usage").to_f - pre.dig("cpu_usage", "total_usage").to_f
      return 0.0 unless sys.positive? && used.positive?

      cpus = cpu["online_cpus"].to_i.nonzero? || Array(cpu.dig("cpu_usage", "percpu_usage")).size.nonzero? || 1
      (used / sys * cpus * 100).round(1)
    end

    private

    def parse(str)
      JSON.parse(str)
    rescue JSON::ParserError
      str
    end

    # Log sem TTY vem multiplexado: quadros de 8 bytes (fluxo, 0, 0, 0, tamanho).
    def demux(raw)
      out = +""
      i = 0
      while i + 8 <= raw.bytesize && raw.getbyte(i) <= 2 && raw.byteslice(i + 1, 3) == "\0\0\0"
        len = raw.byteslice(i + 4, 4).unpack1("N")
        out << raw.byteslice(i + 8, len)
        i += 8 + len
      end
      i.zero? ? raw : out
    end
  end

  class App
    ACTIONS = %w[start stop restart].freeze
    SYSTEM_ACTIONS = %w[restart].freeze
    PATH = %r{\A/apps(?:/([a-z0-9_]+)(?:/([a-z]+))?)?\z}

    def initialize(docker:, token:, network:, project:, env: ENV, meminfo: "/proc/meminfo")
      @meminfo = meminfo
      @web_port = env["WEB_PORT"].to_s.match?(/\A\d{1,5}\z/) ? env["WEB_PORT"].to_s : "80"
      @release_tag = env["RELEASE_TAG"].to_s
      @docker = docker
      @token = token.to_s
      @network = network
      @project = project
      @server_env = env.to_h.slice(*AppCatalog::SERVER_ENV)
      @jobs = {}
      @lock = Mutex.new
    end

    def call(rack_env)
      req = Rack::Request.new(rack_env)
      return json(200, ok: true) if req.path_info == "/health"
      return json(401, error: "Não autorizado.") unless authorized?(req)
      return system_route(req) if req.path_info.start_with?("/system/")

      route(req)
    rescue AppCatalog::Invalid, Error => e
      json(422, error: e.message)
    rescue StandardError => e
      Supervisor.log("erro #{e.class}: #{e.message}")
      json(500, error: "Erro no supervisor.")
    end

    # Usado pela thread do watchdog: reinicia app instalado que ficou
    # "unhealthy" com política de reinício (o Docker não faz isso sozinho).
    def watchdog!
      @docker.containers([ AppCatalog::LABEL ]).each do |c|
        info = @docker.inspect(c["Id"])
        # Saúde só vale rodando: parado pelo usuário guarda o último "unhealthy".
        next unless info.dig("State", "Running") && info.dig("State", "Health", "Status") == "unhealthy" &&
                    info.dig("HostConfig", "RestartPolicy", "Name") != "no"

        Supervisor.log("watchdog: reiniciando #{info.dig('Config', 'Labels', AppCatalog::LABEL)}")
        @docker.call(:post, "/containers/#{c['Id']}/restart")
      end
    end

    # ---- Produto: atualização do servidor e acesso remoto ----------------
    UPDATER_IMAGE = "docker:27.5-cli".freeze # docker + compose; roda o bin/ma-update fora deste container
    IMAGE_REF = %r{\A#{Regexp.escape(ENV.fetch("UPDATE_IMAGE_REPO", "ghcr.io/minhasuite/minha-automacao"))}:[\w][\w.-]{0,63}\z}
    UPDATER_LABEL = "minha-automacao.updater".freeze
    REMOTE_LABEL = "minha-automacao.remote".freeze
    REMOTE_IMAGES = { "cloudflare" => "cloudflare/cloudflared:2025.10.0" }.freeze

    def system_route(req)
      body = req.post? ? (JSON.parse(req.body.read.to_s.then { |x| x.empty? ? "{}" : x }) rescue {}) : {}
      case "#{req.request_method} #{req.path_info}"
      when "POST /system/update" then update_server(body["image"].to_s)
      when "POST /system/restore" then restore_db(body["file"].to_s, body["source"].to_s)
      when "POST /system/secrets/rotate" then rotate_secret(body)
      when "GET /system/remote" then json(200, data: remote_status)
      when "POST /system/remote" then remote_on(body["provider"].to_s, body["token"].to_s)
      when "DELETE /system/remote" then remote_off
      when "GET /system/matter-bridge" then json(200, data: matter_status)
      when "POST /system/matter-bridge" then matter_on(body["key"].to_s)
      when "DELETE /system/matter-bridge" then matter_off
      when "GET /system/host" then json(200, data: host_probe)
      when "GET /system/services" then json(200, data: services_usage)
      when "POST /system/host/reboot" then host_power("reboot")
      when "POST /system/host/shutdown" then host_power("poweroff")
      when "POST /system/host/network" then host_network(body)
      when "GET /system/host/wifi" then host_wifi_scan
      when "POST /system/host/wifi" then host_wifi(body)
      when "POST /system/radio/probe" then radio(body, "probe")
      when "POST /system/radio/flash" then radio(body, "flash")
      when "GET /system/logs" then json(200, data: { lines: service_logs(req.params["service"].to_s, req.params["lines"]) })
      else json(404, error: "Não encontrado.")
      end
    end

    # ---- ondaA2: host (hardware, rede, USB), desligar/reiniciar e logs do servidor ----
    PROBE_LABEL = "minha-automacao.probe".freeze
    LOG_SERVICES = %w[web worker supervisor].freeze

    def compose_service(name) = @docker.containers([ "com.docker.compose.project=#{@project}", "com.docker.compose.service=#{name}" ]).first

    def own_image
      me = compose_service("supervisor") or raise(Error, "Supervisor fora do compose.")
      @docker.inspect(me["Id"]).dig("Config", "Image")
    end

    # Container de uma vez com a imagem do produto: cria, roda, espera, lê a saída e apaga.
    def run_once(cmd, host_config, timeout: 60, image: own_image)
      _, created = @docker.call(:post, "/containers/create", query: { name: "minha-automacao-probe-#{Time.now.to_i}-#{rand(1000)}" },
                                                             body: { "Image" => image, "Cmd" => cmd, "Labels" => { PROBE_LABEL => "1" }, "HostConfig" => host_config })
      id = created["Id"]
      @docker.call(:post, "/containers/#{id}/start")
      @docker.call(:post, "/containers/#{id}/wait", timeout: timeout)
      @docker.logs(id, 1000, timestamps: false)
    ensure
      @docker.call(:delete, "/containers/#{id}", query: { force: 1 }) if id
    end

    # Só leitura: rede do host e /dev, /sys e /etc do host montados em /host.
    def host_probe
      out = run_once(%w[ruby supervisor/host_probe.rb], { "NetworkMode" => "host", "Binds" => %w[/dev:/host/dev:ro /sys:/host/sys:ro /etc:/host/etc:ro /usr/lib/os-release:/host/usr/lib/os-release:ro] })
      JSON.parse(out[/\{.*\}/m] || raise(Error, "Sonda do host sem resposta."))
    end

    # Reiniciar/desligar a máquina: nsenter no PID 1 do host (container privilegiado de uma vez).
    def host_power(action)
      Supervisor.log("host #{action}")
      run_once([ "nsenter", "-t", "1", "-m", "-u", "-i", "-n", "-p", "--", "systemctl", action ], { "Privileged" => true, "PidMode" => "host" }, timeout: 30)
      json(202, data: { action: action })
    end

    # ---- resto (7.3): IP e Wi-Fi do host pelo NetworkManager (nmcli no PID 1) ----
    IFACE = /\A[a-z][a-z0-9._-]{0,14}\z/
    IPV4 = /\A(25[0-5]|2[0-4]\d|1?\d?\d)(\.(25[0-5]|2[0-4]\d|1?\d?\d)){3}\z/

    def nmcli(*args, timeout: 40)
      out = run_once([ "nsenter", "-t", "1", "-m", "-u", "-i", "-n", "-p", "--", "nmcli", *args ], { "Privileged" => true, "PidMode" => "host" }, timeout: timeout)
      raise Error, "Este sistema não usa o NetworkManager (nmcli)." if out.match?(/executable file not found|No such file|nmcli: not found/i)
      raise Error, "nmcli: #{out.lines.last.to_s.strip[0, 200]}" if out.match?(/\AError:|^Error:/)

      out
    end

    # {interface, mode: dhcp|static, address: "192.168.0.10/24", gateway, dns: ["1.1.1.1"]}
    def host_network(body)
      iface = body["interface"].to_s
      raise Error, "Interface inválida." unless iface.match?(IFACE)

      conn = nmcli("-g", "GENERAL.CONNECTION", "device", "show", iface).lines.map(&:strip).reject(&:empty?).last.to_s
      raise Error, "A interface #{iface} não tem conexão no NetworkManager." if conn.empty? || conn.match?(/\A--\z/)

      args = if body["mode"] == "static"
        ip, prefix = body["address"].to_s.split("/", 2)
        dns = Array(body["dns"]).map(&:to_s).reject(&:empty?)
        ok = ip.to_s.match?(IPV4) && prefix.to_i.between?(8, 32) && body["gateway"].to_s.match?(IPV4) && dns.all? { |d| d.match?(IPV4) } && dns.size <= 3
        raise Error, "Endereço, gateway ou DNS inválido." unless ok

        [ "ipv4.method", "manual", "ipv4.addresses", "#{ip}/#{prefix.to_i}", "ipv4.gateway", body["gateway"].to_s, "ipv4.dns", dns.join(" ") ]
      else
        [ "ipv4.method", "auto", "ipv4.addresses", "", "ipv4.gateway", "", "ipv4.dns", "" ]
      end
      Supervisor.log("rede #{iface}: #{body['mode']}")
      nmcli("connection", "modify", conn, *args)
      nmcli("connection", "up", conn, timeout: 60)
      json(202, data: { interface: iface, mode: body["mode"] == "static" ? "static" : "dhcp" })
    end

    def host_wifi_scan
      rows = nmcli("-t", "-f", "SSID,SIGNAL,SECURITY", "device", "wifi", "list", "--rescan", "auto").lines.filter_map do |l|
        ssid, signal, sec = l.strip.split(/(?<!\\):/, 3)
        { ssid: ssid.to_s.gsub("\\:", ":"), signal: signal.to_i, secure: !sec.to_s.strip.empty? && sec.strip != "--" } unless ssid.to_s.empty?
      end
      json(200, data: rows.uniq { |r| r[:ssid] }.sort_by { |r| -r[:signal] }.first(40))
    end

    def host_wifi(body)
      ssid = body["ssid"].to_s
      pass = body["password"].to_s
      iface = body["interface"].to_s
      raise Error, "Rede Wi-Fi inválida." unless ssid.bytesize.between?(1, 32) && !ssid.match?(/[[:cntrl:]]/)
      raise Error, "A senha do Wi-Fi tem de 8 a 63 caracteres." unless pass.empty? || (pass.length.between?(8, 63) && !pass.match?(/[[:cntrl:]]/))
      raise Error, "Interface inválida." unless iface.empty? || iface.match?(IFACE)

      Supervisor.log("wi-fi: conectar")
      nmcli("device", "wifi", "connect", ssid, *(pass.empty? ? [] : [ "password", pass ]), *(iface.empty? ? [] : [ "ifname", iface ]), timeout: 60)
      json(202, data: { ssid: ssid })
    end

    # ---- resto2 (grupo 9 #47/#55): firmware do SkyConnect/ZBT-1/ZBT-2 ----
    # Container de uma vez da imagem do perfil `flasher` (flasher/) com só a
    # porta serial; o firmware vem só dos releases da Nabu Casa no GitHub.
    FLASHER_IMAGE = ENV.fetch("FLASHER_IMAGE", "minha-automacao-flasher:local")
    SERIAL = %r{\A/dev/(serial/by-id/[\w.:+-]+|tty(USB|ACM)\d{1,2})\z}
    FIRMWARE_URL = %r{\Ahttps://github\.com/NabuCasa/[\w.-]+/releases/download/[\w.%+-]+/[\w.%+-]+\.gbl\z}

    def radio(body, action)
      dev = body["device"].to_s
      raise Error, "Porta serial inválida." unless dev.match?(SERIAL) && !dev.include?("..")
      raise Error, "Firmware só dos releases da Nabu Casa no GitHub." if action == "flash" && !body["url"].to_s.match?(FIRMWARE_URL)
      raise Error, "Hash do firmware inválido." unless body["sha256"].to_s.match?(/\A(\h{64})?\z/)
      raise Error, "Gravador desligado: rode `docker compose --profile flasher build flasher`." unless @docker.call(:get, "/images/#{FLASHER_IMAGE}/json").first == 200
      raise Error, "A porta #{dev} está em uso (pare o Zigbee2MQTT/OTBR antes)." if port_busy?(dev)

      Supervisor.log("rádio #{action} #{dev}")
      cmd = [ action, dev, *([ body["url"].to_s, body["sha256"].to_s ].reject(&:empty?) if action == "flash") ]
      out = run_once(cmd, { "Devices" => [ { "PathOnHost" => dev, "PathInContainer" => dev, "CgroupPermissions" => "rwm" } ] }, timeout: 900, image: FLASHER_IMAGE)
      data = JSON.parse(out.lines.reverse.find { |l| l.start_with?("{") } || raise(Error, "Gravador sem resposta."))
      raise Error, "Gravador: #{data['error']}" if data["error"]

      json(200, data: data)
    end

    def port_busy?(dev)
      @docker.containers([]).any? do |c|
        info = @docker.inspect(c["Id"])
        info.dig("State", "Running") && Array(info.dig("HostConfig", "Devices")).any? { |d| d["PathOnHost"] == dev }
      end
    end

    # ---- issues#154: memória e CPU por serviço (Configurações → Saúde → Serviços) ----
    # Só leitura. Containers do compose, apps (`minha-automacao.app`), túnel e ponte Matter da tela;
    # nunca a sonda, o atualizador nem a restauração. Stats em paralelo (no máximo 4 de uma vez):
    # cada leitura leva ~1 s pelo precpu, a chamada inteira fica em ~2 s.
    SERVICE_SKIP = [ PROBE_LABEL, UPDATER_LABEL ].freeze
    STATS_THREADS = 4

    def services_usage
      seen = {}
      [ [ "com.docker.compose.project=#{@project}" ], [ AppCatalog::LABEL ], [ REMOTE_LABEL ], [ MATTER_LABEL ] ].each do |f|
        @docker.containers(f).each { |c| seen[c["Id"]] ||= @docker.inspect(c["Id"]) }
      end
      list = seen.values.filter_map { |info| service_row(info) }
      stats_in_parallel(list.select { |r| r[:state] == "running" })
      { host: host_memory, services: list.map { |r| r.except(:id) } }
    end

    # Container removido entre a listagem e o inspect: o Docker devolve o 404 sem State; fica de fora.
    def service_row(info)
      return nil unless info.is_a?(Hash) && info["State"]

      labels = info.dig("Config", "Labels") || {}
      return nil if SERVICE_SKIP.any? { |l| labels.key?(l) }

      name = labels[AppCatalog::LABEL] || labels["com.docker.compose.service"] ||
             (labels.key?(REMOTE_LABEL) && "remote") || (labels.key?(MATTER_LABEL) && "matter-bridge") ||
             info["Name"].to_s.delete_prefix("/")
      { id: info["Id"], name: name, kind: labels.key?(AppCatalog::LABEL) ? "app" : "system", state: info.dig("State", "Status") }
    end

    # Erro num container só deixa ele sem números.
    def stats_in_parallel(rows)
      queue = Queue.new
      rows.each { |r| queue << r }
      Array.new([ STATS_THREADS, rows.size ].min) do
        Thread.new do
          while (r = (queue.pop(true) rescue nil))
            begin
              r.merge!(@docker.usage(r[:id]).slice(:memory_mb, :cpu_pct))
            rescue StandardError => e
              Supervisor.log("stats #{r[:name]}: #{e.message}")
            end
          end
        end
      end.each(&:join)
    end

    # MemTotal/MemAvailable do /proc/meminfo deste container (é o do host), em MB.
    def host_memory
      kb = File.read(@meminfo).scan(/^(MemTotal|MemAvailable):\s+(\d+)/).to_h
      return {} unless kb["MemTotal"]

      { memory_mb: kb["MemTotal"].to_i / 1024, memory_free_mb: (kb["MemAvailable"].to_i / 1024 if kb["MemAvailable"]) }.compact
    rescue SystemCallError
      {}
    end

    def service_logs(service, lines)
      raise Error, "Serviço desconhecido." unless LOG_SERVICES.include?(service)

      c = compose_service(service) or raise(Error, "Serviço fora do ar.")
      @docker.logs(c["Id"], lines.to_i.clamp(10, 5000))
    end

    # Pasta do compose no servidor (label do próprio supervisor): o atualizador monta a mesma.
    def install_dir
      me = @docker.containers([ "com.docker.compose.project=#{@project}", "com.docker.compose.service=supervisor" ]).first or raise(Error, "Supervisor fora do compose.")
      @docker.inspect(me["Id"]).dig("Config", "Labels", "com.docker.compose.project.working_dir") or raise(Error, "Pasta do compose desconhecida.")
    end

    # Baixa a imagem nova e entrega o resto ao bin/ma-update num container à
    # parte: subir o compose recria este supervisor, o atualizador não pode morrer junto.
    def update_server(image)
      return json(422, error: "Imagem fora do produto.") unless image.match?(IMAGE_REF)

      return json(409, error: "Já existe uma atualização em andamento.") if updater_running?

      Supervisor.log("atualizar para #{image}")
      begin
        pull_or_local(image)
      rescue Error => e
        raise unless e.message.match?(NO_PLATFORM)

        return arch_unavailable(image)
      end
      return arch_unavailable(image, remove: true) if other_arch?(image)

      detached("ma-update", "NEW_IMAGE=#{image}")
      json(202, data: { image: image })
    end

    # Versão sem imagem para o processador desta máquina (issues#164: a release sai antes do manifesto arm64): nada
    # é trocado e a resposta diz o porquê (`code`), para o app não contar como falha e tentar de novo depois.
    NO_PLATFORM = /no matching manifest|no match for platform|does not match the specified platform|no image found in (?:image index|manifest list) for architecture/i
    ARCHES = { "x86_64" => "amd64", "amd64" => "amd64", "aarch64" => "arm64", "arm64" => "arm64" }.freeze

    def host_arch
      arch = @docker.call(:get, "/info").last
      ARCHES[arch["Architecture"].to_s] if arch.is_a?(Hash)
    end

    # O Docker baixa sem reclamar uma imagem de um processador só que não é o daqui (ela não roda): confere.
    def other_arch?(image)
      code, data = @docker.call(:get, "/images/#{image}/json")
      img = ARCHES[data["Architecture"].to_s] if code == 200 && data.is_a?(Hash)
      host = host_arch
      !img.nil? && !host.nil? && img != host
    end

    def arch_unavailable(image, remove: false)
      arch = host_arch
      Supervisor.log("#{image} ainda sem imagem para #{arch || 'este processador'}")
      @docker.call(:delete, "/images/#{image}") if remove
      json(422, error: "Ainda não disponível para este processador#{" (#{arch})" if arch}.", code: "arch_unavailable", arch: arch)
    rescue Error
      json(422, error: "Ainda não disponível para este processador.", code: "arch_unavailable", arch: arch)
    end

    # ondaA2 A15: restaurar o banco de um backup (bin/ma-restore, à parte como a atualização).
    RESTORE_FILE = /\A\w[\w.-]*\.sql\.gz\z/

    def restore_db(file, source)
      return json(422, error: "Arquivo inválido.") unless file.match?(RESTORE_FILE) && %w[backups storage].include?(source)
      return json(409, error: "Já existe uma atualização ou restauração em andamento.") if updater_running?

      Supervisor.log("restaurar #{file} (#{source})")
      detached("ma-restore", "FILE=#{file}", "SOURCE=#{source}")
      json(202, data: { file: file })
    end

    # issues#160: troca automática de uma variável do servidor (bin/ma-rotate, à parte como a atualização: o compose
    # recria este supervisor no meio). Só as marcadas `auto` em config/secrets/server_env.list e uma por pedido. O
    # valor nasce no script; a exceção é a chave de serviço (`service_key`), que o Rails cria e manda em `value` e só
    # vai no Env do container do script (nunca em argumento, log ou resposta). O log leva só o nome.
    OP_ID = /\A[A-Za-z0-9-]{8,64}\z/
    USER_ID = /\A[\w-]{1,64}\z/
    SERVICE_KEY = /\Asvc_[A-Za-z0-9_-]{20,100}\z/

    def rotate_secret(body)
      names = body["names"]
      return json(422, error: "Uma variável por vez.") unless names.is_a?(Array) && names.size == 1

      var = ServerEnvList.find_auto(names.first.to_s) or return json(422, error: "Variável sem troca automática.")
      value = body["value"].to_s
      return json(422, error: "Chave do serviço inválida.") if var.service_key && !value.match?(SERVICE_KEY)
      return json(409, error: "Já existe uma atualização, restauração ou troca em andamento.") if updater_running?

      id = body["id"].to_s.match?(OP_ID) ? body["id"].to_s : SecureRandom.uuid
      user = body["user_id"].to_s.match?(USER_ID) ? body["user_id"].to_s : ""
      apps = AppCatalog::SERVER_ENV.include?(var.name) ? "1" : "0"
      Supervisor.log("trocar segredo #{var.name}")
      detached("ma-rotate", "NAME=#{var.name}", "OP_ID=#{id}", "USER_ID=#{user}", "APPS=#{apps}", *("NEW_VALUE=#{value}" if var.service_key))
      json(202, data: { id: id, name: var.name, state: "running", step: "queued" })
    end

    # Chamado pelo bin/ma-rotate (`docker compose exec -T supervisor ... recreate-apps NOME`) depois que o supervisor
    # novo subiu: recria os apps instalados que recebem a variável (server_env do manifesto) com o valor que este
    # processo leu do ambiente. Devolve só as chaves dos apps; falha de um não para os outros.
    def recreate_server_env!(name)
      result = { "recreated" => [], "failed" => [] }
      return result unless AppCatalog::SERVER_ENV.include?(name)

      @docker.containers([ AppCatalog::LABEL ]).each do |c|
        info = @docker.inspect(c["Id"])
        app = AppCatalog.find(info.dig("Config", "Labels", AppCatalog::LABEL).to_s)
        next unless app && !app.system? && app.data.fetch("server_env", {}).value?(name)

        begin
          recreate!(app, info, current_env_options(app, info), info.dig("HostConfig", "RestartPolicy", "Name"))
          result["recreated"] << app.key
        rescue StandardError => e
          Supervisor.log("recriar #{app.key} falhou: #{e.class}")
          result["failed"] << app.key
        end
      end
      result
    end

    def updater_running? = @docker.containers([ UPDATER_LABEL ]).any? { |c| @docker.inspect(c["Id"]).dig("State", "Running") }

    # Script de bin/ num container docker:cli com o socket e a pasta do compose (sobrevive ao compose subir de novo).
    def detached(script_name, *env)
      dir = install_dir
      pull_or_local(UPDATER_IMAGE)
      script = File.read(File.expand_path("../bin/#{script_name}", __dir__))
      body = { "Image" => UPDATER_IMAGE, "Cmd" => [ "sh", "-c", script ], "WorkingDir" => dir,
               "Env" => [ "DIR=#{dir}", *env ], "Labels" => { UPDATER_LABEL => "1" },
               "HostConfig" => { "Binds" => [ "/var/run/docker.sock:/var/run/docker.sock", "#{dir}:#{dir}" ], "AutoRemove" => true } }
      kind = { "ma-update" => "updater", "ma-restore" => "restore", "ma-rotate" => "rotate" }.fetch(script_name)
      _, created = @docker.call(:post, "/containers/create", body: body, query: { name: "minha-automacao-#{kind}-#{Time.now.to_i}" })
      @docker.call(:post, "/containers/#{created['Id']}/start")
    end

    # Imagem já na máquina (carregada sem internet, ou GHCR sem acesso) serve; só falha se não houver nenhuma.
    def pull_or_local(ref)
      @docker.pull(ref)
    rescue Error
      raise unless @docker.call(:get, "/images/#{ref}/json").first == 200
    end

    # Túnel do acesso remoto ligado pela tela (o do compose, perfil `tunnel`, é o manual).
    def remote_status
      manual = @docker.containers([ "com.docker.compose.project=#{@project}", "com.docker.compose.service=cloudflared" ]).first
      c = @docker.containers([ REMOTE_LABEL ]).first
      info = c && @docker.inspect(c["Id"])
      { manual: !manual.nil?, provider: info&.dig("Config", "Labels", REMOTE_LABEL), state: info&.dig("State", "Status"),
        started_at: info&.dig("State", "StartedAt") }
    end

    def remote_on(provider, token)
      image = REMOTE_IMAGES[provider] or return json(422, error: "Provedor desconhecido.")
      return json(422, error: "Token inválido.") unless token.match?(/\A[A-Za-z0-9_.=+\/-]{20,4096}\z/)
      return json(409, error: "Já existe um túnel configurado no servidor (.env).") if remote_status[:manual]

      remote_off
      @docker.pull(image)
      body = { "Image" => image, "Cmd" => %w[tunnel --no-autoupdate run], "Env" => [ "TUNNEL_TOKEN=#{token}" ],
               "Labels" => { REMOTE_LABEL => provider },
               "HostConfig" => { "RestartPolicy" => { "Name" => "unless-stopped" }, "NetworkMode" => "#{@project}_default" } }
      _, created = @docker.call(:post, "/containers/create", body: body, query: { name: "minha-automacao-remote" })
      @docker.call(:post, "/containers/#{created['Id']}/start")
      Supervisor.log("acesso remoto ligado (#{provider})")
      json(200, data: remote_status)
    end

    def remote_off
      @docker.containers([ REMOTE_LABEL ]).each { |c| @docker.call(:delete, "/containers/#{c['Id']}", query: { force: 1 }) }
      json(200, data: remote_status)
    end

    # Ponte Matter ligada pela aba Matter (o serviço `matter-bridge` do compose,
    # perfil manual, tem prioridade e aparece como "ligada à mão"). Rede do host
    # (mDNS/IPv6 e porta 5540), o MESMO volume do perfil (o pareamento não se
    # perde ao trocar de um para o outro) e teto de memória. A chave do serviço
    # vem do Rails e só vai para o Env do container: nunca para log nem resposta.
    MATTER_LABEL = "minha-automacao.matter-bridge".freeze
    MATTER_NAME = "minha-automacao-matter-bridge".freeze
    MATTER_REPO = ENV.fetch("MATTER_BRIDGE_IMAGE_REPO", "ghcr.io/minhasuite/minha-automacao-matter-bridge")
    MATTER_LOCAL = "minha-automacao-matter-bridge:local".freeze
    MATTER_MEMORY_MB = 192
    MATTER_KEY = /\Asvc_[A-Za-z0-9_-]{20,100}\z/

    def matter_status
      manual = compose_service("matter-bridge")
      manual = nil unless manual && @docker.inspect(manual["Id"]).dig("State", "Running")
      c = @docker.containers([ MATTER_LABEL ]).first
      info = c && @docker.inspect(c["Id"])
      { manual: !manual.nil?, state: info&.dig("State", "Status"), started_at: info&.dig("State", "StartedAt"),
        image: info&.dig("Config", "Image"), memory_limit_mb: MATTER_MEMORY_MB }
    end

    def matter_on(key)
      return json(422, error: "Chave do serviço inválida.") unless key.match?(MATTER_KEY)
      return json(409, error: "A ponte Matter já está ligada à mão no servidor (docker compose).") if matter_status[:manual]

      image = matter_image
      matter_off
      volume = "#{@project}_matter-bridge-data"
      @docker.call(:post, "/volumes/create", body: { Name: volume, Labels: { "com.docker.compose.project" => @project, "com.docker.compose.volume" => "matter-bridge-data" } })
      mem = MATTER_MEMORY_MB * 1_048_576
      body = { "Image" => image, "Env" => [ "MA_URL=http://127.0.0.1:#{@web_port}", "MA_API_KEY=#{key}" ],
               "Labels" => { MATTER_LABEL => "1" },
               "HostConfig" => { "NetworkMode" => "host", "Binds" => [ "#{volume}:/data" ], "RestartPolicy" => { "Name" => "unless-stopped" },
                                 "Memory" => mem, "MemorySwap" => mem } }
      _, created = @docker.call(:post, "/containers/create", body: body, query: { name: MATTER_NAME })
      @docker.call(:post, "/containers/#{created['Id']}/start")
      Supervisor.log("ponte Matter ligada (#{image})")
      json(200, data: matter_status)
    end

    def matter_off
      @docker.containers([ MATTER_LABEL ]).each { |c| @docker.call(:delete, "/containers/#{c['Id']}", query: { force: 1 }) }
      json(200, data: matter_status)
    end

    # A imagem da versão em uso (RELEASE_TAG gravada pelo CI); sem ela ou sem acesso ao GHCR, a :local construída à mão.
    def matter_image
      tag = @release_tag
      if tag.match?(/\A[\w][\w.-]{0,63}\z/)
        ref = "#{MATTER_REPO}:#{tag}"
        begin
          pull_or_local(ref)
          return ref
        rescue Error
          nil
        end
      end
      return MATTER_LOCAL if @docker.call(:get, "/images/#{MATTER_LOCAL}/json").first == 200

      raise Error, "Imagem da ponte Matter indisponível (sem acesso ao GHCR e sem a :local)."
    end

    private

    def authorized?(req)
      given = req.get_header("HTTP_AUTHORIZATION").to_s.delete_prefix("Bearer ")
      !@token.empty? && Rack::Utils.secure_compare(given, @token)
    end

    def route(req)
      m = PATH.match(req.path_info) or return json(404, error: "Não encontrado.")
      return json(200, data: (AppCatalog.all + third_party_installed).map { |a| status(a) }) if m[1].nil? && req.get?

      body = req.post? || req.put? ? (JSON.parse(req.body.read.to_s.then { |s| s.empty? ? "{}" : s }) rescue {}) : {}
      app = m[1] && find_app(m[1], body) or return json(404, error: "App fora do catálogo.")
      verb = "#{req.request_method} #{m[2]}".strip
      case verb
      when "GET" then json(200, data: status(app))
      when "GET logs" then json(200, data: { lines: logs(app, req.params["lines"]) })
      when "POST install" then install(app, body)
      when "PUT config" then configure(app, body)
      when "POST update" then upgrade(app)
      when "DELETE" then uninstall(app, req.params["keep_data"] == "1")
      else
        verb.start_with?("POST ") ? act(app, m[2]) : json(404, error: "Não encontrado.")
      end
    end

    # resto (7.13): app de terceiro. Instalar/atualizar traz o manifesto (validado
    # aqui de novo, com o digest); depois ele vem do label do próprio container.
    def find_app(key, body)
      return AppCatalog.third_party(key, body["manifest"]) if body["manifest"].is_a?(Hash) && !AppCatalog.builtin.any? { |b| b.key == key }

      AppCatalog.find(key) || third_party_installed.find { |a| a.key == key }
    end

    def third_party_installed
      @docker.containers([ AppCatalog::LABEL ]).filter_map do |c|
        labels = @docker.inspect(c["Id"]).dig("Config", "Labels") || {}
        raw = labels["minha-automacao.manifest"] or next
        data = JSON.parse(raw)
        AppCatalog.third_party(labels[AppCatalog::LABEL], data.except("repository"), repository: data["repository"])
      rescue JSON::ParserError, AppCatalog::Invalid
        nil
      end
    end

    def container(app)
      labels = app.system? ? [ "com.docker.compose.project=#{@project}", "com.docker.compose.service=#{app.system_service}" ] : [ "#{AppCatalog::LABEL}=#{app.key}" ]
      c = @docker.containers(labels).first
      c && @docker.inspect(c["Id"])
    end

    def status(app)
      c = container(app)
      job = @lock.synchronize { @jobs[app.key] }
      out = { key: app.key, system: app.system?, installed: !c.nil?, busy: job&.dig(:busy), error: job&.dig(:error) }
      return out unless c

      labels = c.dig("Config", "Labels") || {}
      policy = c.dig("HostConfig", "RestartPolicy", "Name").to_s
      running = c.dig("State", "Status") == "running"
      out.merge(state: c.dig("State", "Status"), health: (c.dig("State", "Health", "Status") if running), started_at: c.dig("State", "StartedAt"),
                version: labels["minha-automacao.version"] || app.version,
                options: (JSON.parse(labels["minha-automacao.options"]) rescue {}),
                boot: %w[always unless-stopped].include?(policy), watchdog: policy != "no" && !policy.empty?,
                memory_mb: (running ? (@docker.memory_mb(c["Id"]) rescue nil) : nil))
    end

    def logs(app, lines)
      c = container(app) or raise(Error, "App não instalado.")
      @docker.logs(c["Id"], lines.to_i.clamp(10, 1000))
    end

    def act(app, action)
      allowed = app.system? ? SYSTEM_ACTIONS : ACTIONS
      return json(422, error: "Ação não permitida.") unless allowed.include?(action)

      c = container(app) or return json(404, error: "App não instalado.")
      Supervisor.log("#{action} #{app.key}")
      @docker.call(:post, "/containers/#{c['Id']}/#{action}", query: action == "start" ? {} : { t: 10 })
      json(200, data: status(app))
    end

    def install(app, body)
      return json(422, error: "App do sistema não é instalado aqui.") if app.system?
      return json(409, error: "Já instalado.") if container(app)

      opts, errors = app.clean_options(body["options"])
      return json(422, error: "Opções inválidas.", errors: errors) unless errors.empty?

      background(app, "Instalando") { create!(app, opts, restart_policy(body)) }
    end

    def configure(app, body)
      return json(422, error: "App do sistema não é configurado aqui.") if app.system?

      c = container(app) or return json(404, error: "App não instalado.")
      st = status(app)
      policy = restart_policy({ "boot" => st[:boot], "watchdog" => st[:watchdog] }.merge(body.slice("boot", "watchdog")))
      return update_policy(app, c, policy) unless body.key?("options")

      opts, errors = app.clean_options(body["options"], current_env_options(app, c))
      return json(422, error: "Opções inválidas.", errors: errors) unless errors.empty?

      background(app, "Aplicando a configuração") { recreate!(app, c, opts, policy) }
    end

    def upgrade(app)
      return json(422, error: "App do sistema é atualizado com o servidor.") if app.system?

      c = container(app) or return json(404, error: "App não instalado.")
      opts = current_env_options(app, c)
      policy = c.dig("HostConfig", "RestartPolicy", "Name")
      background(app, "Atualizando para #{app.version}") { recreate!(app, c, opts, policy) }
    end

    def uninstall(app, keep_data)
      return json(422, error: "App do sistema não pode ser desinstalado.") if app.system?

      c = container(app) or return json(404, error: "App não instalado.")
      Supervisor.log("desinstalar #{app.key} (manter dados: #{keep_data})")
      @docker.call(:delete, "/containers/#{c['Id']}", query: { force: 1 })
      unless keep_data
        @docker.call(:get, "/volumes", query: { filters: JSON.generate(label: [ "#{AppCatalog::LABEL}=#{app.key}" ]) })
               .last.fetch("Volumes", []).each { |v| @docker.call(:delete, "/volumes/#{v['Name']}") }
      end
      @lock.synchronize { @jobs.delete(app.key) }
      json(200, data: status(app))
    end

    def update_policy(app, cont, policy)
      Supervisor.log("política #{policy} #{app.key}")
      @docker.call(:post, "/containers/#{cont['Id']}/update", body: { RestartPolicy: { Name: policy } })
      json(200, data: status(app))
    end

    def restart_policy(body)
      return "unless-stopped" if [ true, "1", "true" ].include?(body["boot"])

      [ true, "1", "true" ].include?(body["watchdog"]) ? "on-failure" : "no"
    end

    # Opções atuais (do label) com os segredos lidos do env do container.
    def current_env_options(app, cont)
      opts = JSON.parse(cont.dig("Config", "Labels", "minha-automacao.options") || "{}")
      env = (cont.dig("Config", "Env") || []).to_h { |e| e.split("=", 2) }
      app.options.each { |o| opts[o["key"]] = env[o["env"]] if o["secret"] && o["env"] }
      opts
    end

    def background(app, label)
      @lock.synchronize do
        return json(409, error: "Aguarde: #{@jobs[app.key][:busy]}.") if @jobs.dig(app.key, :busy)

        @jobs[app.key] = { busy: label }
      end
      Supervisor.log("#{label}: #{app.key}")
      Thread.new do
        yield
        @lock.synchronize { @jobs.delete(app.key) }
        Supervisor.log("ok: #{app.key}")
      rescue StandardError => e
        Supervisor.log("falhou #{app.key}: #{e.message}")
        @lock.synchronize { @jobs[app.key] = { error: e.message } }
      end
      json(202, data: { key: app.key, busy: label })
    end

    def create!(app, opts, policy)
      @docker.pull(app.image_ref)
      app.volumes.each do |v|
        @docker.call(:post, "/volumes/create", body: { Name: app.volume_name(v), Labels: { AppCatalog::LABEL => app.key } })
      end
      network = app.network == "apps" ? @network : "bridge"
      body = app.container_body(opts, network: network, restart: policy, server_env: @server_env)
      _, created = @docker.call(:post, "/containers/create", body: body, query: { name: app.container_name })
      @docker.call(:post, "/containers/#{created['Id']}/start")
    end

    def recreate!(app, cont, opts, policy)
      @docker.pull(app.image_ref)
      @docker.call(:delete, "/containers/#{cont['Id']}", query: { force: 1 })
      create!(app, opts, policy)
    end

    def json(code, body) = [ code, { "content-type" => "application/json" }, [ JSON.generate(body) ] ]
  end
end

if $PROGRAM_NAME == __FILE__ && ARGV.first == "recreate-apps"
  # bin/ma-rotate: recria os apps que recebem a variável trocada, com o ambiente deste container (já o novo).
  app = Supervisor::App.new(docker: Supervisor::Docker.new, token: ENV.fetch("SUPERVISOR_TOKEN", ""),
                            network: ENV.fetch("APPS_NETWORK", "minha-automacao-apps"),
                            project: ENV.fetch("APPS_PROJECT", "minha-automacao"))
  puts JSON.generate(app.recreate_server_env!(ARGV[1].to_s))
elsif $PROGRAM_NAME == __FILE__
  require "puma"
  require "puma/server"
  token = ENV.fetch("SUPERVISOR_TOKEN", "")
  abort("[supervisor] SUPERVISOR_TOKEN ausente ou curto") if token.length < 32
  app = Supervisor::App.new(docker: Supervisor::Docker.new, token: token,
                            network: ENV.fetch("APPS_NETWORK", "minha-automacao-apps"),
                            project: ENV.fetch("APPS_PROJECT", "minha-automacao"))
  Thread.new do
    loop do
      sleep 30
      app.watchdog!
    rescue StandardError => e
      Supervisor.log("watchdog: #{e.message}")
    end
  end
  server = Puma::Server.new(app, nil, min_threads: 1, max_threads: 4)
  server.add_tcp_listener("0.0.0.0", 8099)
  Supervisor.log("ouvindo em :8099")
  server.run.join
end
