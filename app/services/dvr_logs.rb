require "net/http"

# Log do DVR/NVR (issues#148): por que o gravador reiniciou (queda de energia, reinício agendado, pelo usuário,
# travamento, atualização). Só a conta de administrador lê o log, então o aparelho `go2rtc` do DVR ganha uma
# conta opcional só para isso: usuário em `address.log_username` (Sensitive) e senha em `devices.log_credential`
# (cifrada), separadas da `credential` do vídeo e dos eventos. Sem as duas, a leitura fica desligada.
#
# Aberto/fechado: leitor por fabricante = módulo com `read(http, de, até)` → [{"at" => Time, "type" => "..."}]
# + chave em READERS, a mesma de `address.events` (DvrEvents::PROTOCOLS). O de-para tipo do log → motivo é dado:
# bloco `log_reasons` do perfil em `config/device_maps/dvr.yml` (DvrLogs::Reasons). Só leitura: nada de apagar
# log nem mexer em configuração do DVR.
#
# O que a leitura achou fica em `devices.log_state` (jsonb): os 20 últimos reinícios (sem repetir: hora + código),
# o estado da última leitura (hora, resultado, quantos achou), `read_at` (limite), `queued_at` (na fila) e
# `paused_until`. A página lê só daqui; o DVR só é lido em job (DvrLogReadJob) ou pelo aviso da Saúde (`await`).
# Limite: uma leitura por aparelho a cada 5 min; depois de um 401, pausa de 1 h ou até alguém trocar a conta
# (o DVR bloqueia a conta depois de algumas senhas erradas). Erro vira estado, nunca exceção nem nova tentativa.
module DvrLogs
  class Error < StandardError; end
  class AuthError < Error; end # 401 depois do desafio: senha recusada
  class OfflineError < Error; end # sem conexão, recusa, tempo esgotado
  class InvalidError < Error; end # resposta fora do formato (ou HTTP diferente de 200)

  KEEP = 20
  EVERY = 5.minutes
  PAUSE = 1.hour
  MAX_WINDOW = 24.hours # janela do gatilho da Saúde
  MANUAL_WINDOW = 7.days # "Ler agora"
  WAIT = 15 # segundos que o aviso espera a leitura
  TIMEOUT = 10 # conexão e leitura, por pedido
  QUEUED_FOR = 10.minutes # "lendo" na página enquanto o pedido está na fila
  REASONS = %w[power scheduled user crash upgrade unknown].freeze
  RESULTS = %w[ok auth offline invalid].freeze

  # GET com Digest (Isapi.digest) e tempo curto. Um só pedido com senha: 401 de novo = senha recusada (sem insistir).
  class Http
    def initialize(host:, port:, username:, password:, timeout: TIMEOUT)
      @host, @port, @username, @password, @timeout = host.to_s, port.to_i, username.to_s, password.to_s, timeout
    end

    def get(path)
      Net::HTTP.start(@host, @port, open_timeout: @timeout, read_timeout: @timeout) do |h|
        res = h.request(Net::HTTP::Get.new(path))
        if res.code == "401" && res["www-authenticate"].to_s.start_with?("Digest")
          req = Net::HTTP::Get.new(path)
          req["Authorization"] = Isapi.digest(res["www-authenticate"], @username, @password, path)
          res = h.request(req)
        end
        raise AuthError, "401" if res.code == "401"
        raise InvalidError, "HTTP #{res.code}" unless res.is_a?(Net::HTTPSuccess)

        res.body.to_s
      end
    rescue Net::HTTPBadResponse, Net::ProtocolError => e
      raise InvalidError, e.class.name.demodulize
    rescue SystemCallError, SocketError, Timeout::Error, IOError => e
      raise OfflineError, e.class.name.demodulize
    end
  end

  # Intelbras/Dahua: `log.cgi?action=startFind` (condition.StartTime/EndTime na hora local do DVR) → token →
  # `doSeekFind` em páginas (offset/count) → `stopFind` sempre no fim. Resposta em `chave=valor` por linha:
  # `found=2`, `items[0].Time=2026-12-01 03:12:00`, `items[0].Type=Reboot`.
  module Dahua
    CGI = "/cgi-bin/log.cgi".freeze
    PAGE = 100
    MAX_PAGES = 20
    ITEM = /\Aitems\[(\d+)\]\.(\w+)=(.*)\z/

    module_function

    def read(http, from, to)
      body = http.get(path(action: "startFind", "condition.StartTime" => fmt(from), "condition.EndTime" => fmt(to)))
      token = body[/^token=(\d+)/, 1] or raise InvalidError, "startFind"
      begin
        items = []
        offset = 0
        MAX_PAGES.times do
          page = http.get(path(action: "doSeekFind", token: token, offset: offset, count: PAGE))
          found = page[/^found=(\d+)/, 1] or raise InvalidError, "doSeekFind"
          items.concat(parse(page, from.time_zone))
          offset += found.to_i
          break if found.to_i < PAGE
        end
        items
      ensure
        stop(http, token)
      end
    end

    def stop(http, token)
      http.get(path(action: "stopFind", token: token))
    rescue Error
      nil
    end

    def fmt(time) = time.strftime("%Y-%m-%d %H:%M:%S")

    # Espaço vira %20 (o DVR não entende o "+").
    def path(params) = "#{CGI}?" + params.map { |k, v| "#{k}=#{ERB::Util.url_encode(v.to_s)}" }.join("&")

    def parse(body, zone)
      items = Hash.new { |h, k| h[k] = {} }
      body.to_s.each_line do |line|
        m = ITEM.match(line.strip) or next
        items[m[1].to_i][m[2]] = m[3]
      end
      items.values.filter_map do |it|
        at = (zone.parse(it["Time"].to_s) rescue nil) # rubocop:disable Style/RescueModifier
        { "at" => at, "type" => it["Type"].to_s } if at && it["Type"].present?
      end
    end
  end

  READERS = { "dahua" => Dahua }.freeze

  # De-para do log → reinícios, pelo bloco `log_reasons` do perfil (config/device_maps/dvr.yml).
  module Reasons
    module_function

    # [{"at", "type"}] → [{"at", "reason", "raw", "probable"?}], do mais antigo ao mais novo.
    def parse(items, map)
      boot = Array(map["boot"]).map(&:to_s).to_set
      known = map["reasons"].to_h.transform_values(&:to_s)
      unknown = map["unknown"].presence && Regexp.new(map["unknown"].to_s, Regexp::IGNORECASE)
      pair = (map["pair_s"] || 900).to_i
      out = []
      pending = nil
      items.sort_by { |i| i["at"] }.each do |it|
        type = it["type"].to_s
        if boot.include?(type)
          if pending && it["at"] - pending["at"] <= pair
            out << pending.merge("at" => it["at"])
          else
            out << pending if pending
            out << { "at" => it["at"], "reason" => "power", "raw" => type, "probable" => true }
          end
          pending = nil
        elsif known.key?(type) || unknown&.match?(type)
          out << pending if pending
          reason = REASONS.include?(known[type]) ? known[type] : "unknown"
          pending = { "at" => it["at"], "reason" => reason, "raw" => type }
        end
      end
      out << pending if pending
      out
    end
  end

  module_function

  def reader(device) = READERS[device.address.to_h["events"].to_s]

  def supported?(device)
    device.driver == "go2rtc" && DvrEvents::PROTOCOLS.key?(device.address.to_h["events"].to_s) && reader(device).present?
  end

  def configured?(device) = supported?(device) && device.log_username.present? && device.log_credential.present?

  def profile(device) = Cameras::Playback::PROFILES[device.address.to_h["events"].to_s].to_h

  def zone(device) = ActiveSupport::TimeZone[device.site.timezone.to_s] || Time.zone

  def state(device) = device.log_state.to_h

  def time(value) = value.present? ? Time.zone.parse(value.to_s) : nil

  # Reinícios guardados, do mais novo ao mais antigo, com a hora no fuso do local.
  def reboots(device)
    z = zone(device)
    state(device)["reboots"].to_a.filter_map { |r| (t = time(r["at"])) && r.merge("at" => t.in_time_zone(z)) }
  end

  def last(device) = reboots(device).first

  def last_read(device) = state(device)["last"].presence

  def reading?(device, now: Time.current)
    q = time(state(device)["queued_at"])
    q.present? && q > now - QUEUED_FOR
  end

  # Texto do motivo ("Queda de energia", "Provável queda de energia", ...).
  def reason_label(reboot)
    key = reboot["probable"] ? "power_probable" : (REASONS.include?(reboot["reason"]) ? reboot["reason"] : "unknown")
    I18n.t("dvr_log.reasons.#{key}")
  end

  # Tira a pausa depois do 401 (a conta foi trocada).
  def unpause(log_state)
    return log_state if log_state.blank?

    log_state.except("paused_until")
  end

  def paused_until(device, now: Time.current)
    t = time(state(device)["paused_until"])
    t if t && t > now
  end

  # Quando a próxima leitura pode sair (nil = agora): limite de 5 min e pausa depois do 401.
  def wait_until(device, now: Time.current)
    r = time(state(device)["read_at"])
    [ paused_until(device, now: now), (r + EVERY if r && r + EVERY > now) ].compact.max
  end

  def allowed?(device, now: Time.current) = wait_until(device, now: now).nil?

  # Quando o "Ler agora" volta a valer: a pausa, o limite da última leitura ou o da leitura ainda na fila.
  def next_at(device, now: Time.current)
    q = time(state(device)["queued_at"])
    [ wait_until(device, now: now), (q + EVERY if q && q + EVERY > now) ].compact.max || now
  end

  # Põe uma leitura na fila ("Ler agora" e o gatilho da volta do DVR). → :queued, :disabled, :paused ou :limited.
  def request!(device, since: nil, now: Time.current)
    return :disabled unless configured?(device)
    return :paused if paused_until(device, now: now)
    return :limited unless allowed?(device, now: now)

    q = time(state(device)["queued_at"])
    return :limited if q && q > now - EVERY

    write!(device) { |s| s.merge("queued_at" => now.iso8601) }
    DvrLogReadJob.perform_later(device.id, since&.iso8601)
    :queued
  end

  # Uma leitura agora (no job ou no aviso). → resultado ("ok", "auth", "offline", "invalid"), :disabled ou :limited.
  def read!(device, since: nil, now: Time.current)
    return :disabled unless configured?(device)

    started = device.with_lock do
      next false unless allowed?(device, now: now)

      write!(device) { |s| s.merge("read_at" => now.iso8601) }
      true
    end
    return :limited unless started

    found = fetch(device, since, now)
    finish!(device, now, "ok", found)
  rescue AuthError
    finish!(device, now, "auth", [], paused_until: now + PAUSE)
  rescue OfflineError
    finish!(device, now, "offline", [])
  rescue InvalidError
    finish!(device, now, "invalid", [])
  rescue StandardError => e
    Rails.error.report(e, handled: true, context: { device_id: device.id })
    finish!(device, now, "invalid", [])
  end

  def fetch(device, since, now)
    z = zone(device)
    window = since ? MAX_WINDOW : MANUAL_WINDOW
    from = [ since, now - window ].compact.max
    items = reader(device).read(http(device), from.in_time_zone(z), now.in_time_zone(z))
    Reasons.parse(items, profile(device)["log_reasons"].to_h)
  end

  def http(device)
    a = device.address.to_h
    Http.new(host: a["host"], port: a["http_port"].presence || profile(device)["http_port"] || 80,
             username: device.log_username, password: device.log_credential)
  end

  def finish!(device, now, result, found, paused_until: nil)
    device.reload
    write!(device) do |s|
      s = s.merge("reboots" => merge(s["reboots"].to_a, found), "last" => { "at" => now.iso8601, "result" => result, "found" => found.size })
      s = s.merge("paused_until" => paused_until.iso8601) if paused_until
      s.except("queued_at")
    end
    Rails.logger.info("[dvr-log] #{device.id}: #{result} (#{found.size})")
    result
  end

  # Últimos KEEP, sem repetir (hora + código), do mais novo ao mais antigo.
  def merge(stored, found)
    fresh = found.map { |r| r.merge("at" => r["at"].utc.iso8601).reject { |k, v| k == "probable" && !v } }
    (fresh + stored).uniq { |r| [ time(r["at"])&.to_i, r["raw"] ] }.sort_by { |r| -time(r["at"]).to_i }.first(KEEP)
  end

  def write!(device)
    device.update_column(:log_state, yield(state(device))) # rubocop:disable Rails/SkipsModelValidations
  end

  # Aviso da Saúde (Diagnostics.notify!): lê o log da janela (do `since` até agora, no máximo 24 h) e espera no
  # máximo `wait` s. → o reinício mais novo da janela, ou nil (sem conta, falha, limite sem leitura boa ou demora:
  # o aviso sai sem motivo; a leitura que demorou termina sozinha e a Saúde mostra o motivo quando chegar).
  def await(device, since:, now: Time.current, wait: WAIT)
    return nil unless configured?(device)

    from = [ since, now - MAX_WINDOW ].compact.max
    if allowed?(device, now: now)
      tenant = ActsAsTenant.current_tenant
      thread = Thread.new do
        Rails.application.executor.wrap { ActsAsTenant.with_tenant(tenant) { read!(Device.find(device.id), since: from, now: now) } }
      end
      return nil unless thread.join(wait) && thread.value == "ok"
    elsif last_read(device.reload)&.dig("result") != "ok"
      return nil
    end
    reboots(device.reload).find { |r| r["at"] >= from }
  rescue StandardError => e
    Rails.error.report(e, handled: true)
    nil
  end
end
