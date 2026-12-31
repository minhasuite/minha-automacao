require "socket"
require "ipaddr"

module Tuya
  # Sonda da porta 6668 na rede da casa (issues#416): acha o IP de aparelho Tuya
  # que não manda o anúncio UDP. Duas etapas, só leitura:
  #
  # 1. TCP na 6668 em cada IP da faixa (OPEN_TIMEOUT, até THREADS ao mesmo tempo),
  #    pulando o IP de aparelho com o ouvinte conectado (muitos Tuya aceitam uma
  #    conexão só: abrir outra derrubaria o ouvinte);
  # 2. para cada IP aberto e cada aparelho pendente, uma leitura de estado com a
  #    local_key dele nas versões VERSIONS. O IP casado sai da lista.
  #
  # Nunca manda comando. A faixa vem de `MDNS_SUBNET` e, sem ela, do /24 do
  # `APP_HOST` quando é IPv4 privado (o worker roda na rede bridge do Docker e não
  # enxerga a LAN pela própria interface); sem nenhum dos dois, não sonda. Só faixa
  # privada e até MAX_HOSTS endereços. Teto de tempo (DEADLINE_S) e de leituras
  # (MAX_TRIES) por varredura.
  module Probe
    VERSIONS = %w[3.5 3.4 3.3].freeze
    OPEN_TIMEOUT = 0.3
    THREADS = 32
    MAX_HOSTS = 1024
    DEADLINE_S = 120
    MAX_TRIES = 200
    READ_TIMEOUT = 3
    PRIVATE = %w[10.0.0.0/8 172.16.0.0/12 192.168.0.0/16].map { |c| IPAddr.new(c) }.freeze

    module_function

    # Faixa a sondar ("192.168.68.0/24") ou nil (sonda desligada).
    def subnet
      given = ENV["MDNS_SUBNET"].presence
      return given if given

      host = ENV["APP_HOST"].to_s.split(":").first.to_s
      ip = IPAddr.new(host)
      "#{ip.mask(24)}/24" if ip.ipv4? && private?(ip)
    rescue IPAddr::Error
      nil
    end

    def private?(ip) = PRIVATE.any? { |net| net.include?(ip) }

    # IPs da faixa (sem rede e broadcast) ou [] (com log) se ela é pública ou grande demais.
    def hosts(cidr = subnet)
      return [] if cidr.blank?

      net = IPAddr.new(cidr)
      range = net.to_range
      unless net.ipv4? && private?(range.first) && private?(range.last)
        Rails.logger.warn("[tuya-probe] faixa #{cidr} recusada: só rede privada")
        return []
      end
      if range.last.to_i - range.first.to_i + 1 > MAX_HOSTS # O(1): o Range de IPAddr não tem size
        Rails.logger.warn("[tuya-probe] faixa #{cidr} recusada: mais de #{MAX_HOSTS} endereços")
        return []
      end

      list = range.map(&:to_s)
      list.size > 2 ? list[1...-1] : list
    rescue IPAddr::Error
      Rails.logger.warn("[tuya-probe] faixa #{cidr.inspect} inválida")
      []
    end

    # IPs que são host de aparelho com o ouvinte conectado agora.
    def busy_hosts
      ids = Listener.connected_ids
      return [] if ids.empty?

      ActsAsTenant.without_tenant { Device.where(id: ids).filter_map(&:host) }
    end

    def port_open?(ip, port = Connection::PORT)
      Socket.tcp(ip, port, connect_timeout: OPEN_TIMEOUT).close
      true
    rescue SystemCallError, IOError, SocketError
      false
    end

    def open_hosts(list, deadline)
      queue = Queue.new
      list.each { |ip| queue << ip }
      found = Concurrent::Array.new
      Array.new([ THREADS, list.size ].min) do
        Thread.new do
          while monotonic < deadline && (ip = (queue.pop(true) rescue nil)) # rubocop:disable Style/RescueModifier -- fila vazia = fim
            found << ip if port_open?(ip)
          end
        end
      end.each(&:join)
      list & found.to_a # na ordem da faixa
    end

    # Leitura de estado com a chave do aparelho: → dps (Hash) ou nil.
    def read_status(device, host, version)
      conn = Connection.new(host: host, device_id: device.external_id, local_key: device.credential, version: version, timeout: READ_TIMEOUT).connect
      dps = conn.status
      dps.is_a?(Hash) ? dps : nil
    rescue Connection::Error, Protocol::Error, SystemCallError, IOError => e
      Rails.logger.info("[tuya-probe] #{device.name} em #{host} (#{version}): #{e.message}")
      nil
    ensure
      conn&.close
    end

    # Primeira versão (de `versions`) que lê o estado do aparelho em `host`: → [versão, dps] ou nil.
    def match(device, host, versions = VERSIONS)
      versions.uniq.each do |v|
        dps = read_status(device, host, v)
        return [ v, dps ] if dps
      end
      nil
    end

    # Varredura: {device => {host:, version:, dps:}} dos que responderam. `devices` com external_id e credential.
    def scan(devices, cidr: subnet, deadline_s: DEADLINE_S)
      devices = devices.select { |d| d.external_id.present? && d.credential.present? }
      return {} if devices.empty?

      list = hosts(cidr) - busy_hosts
      return {} if list.empty?

      deadline = monotonic + deadline_s
      open = open_hosts(list, deadline)
      Rails.logger.info("[tuya-probe] #{cidr}: #{open.size} IP(s) com a 6668 aberta para #{devices.size} aparelho(s)")
      found = {}
      tries = 0
      open.each do |ip|
        devices.each do |device|
          break if monotonic > deadline || tries >= MAX_TRIES
          next if found.key?(device)

          tries += 1
          if (hit = match(device, ip))
            found[device] = { host: ip, version: hit[0], dps: hit[1] }
            break # IP casado sai da lista
          end
        end
      end
      found
    end

    def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
