require "rails_helper"

# Log do DVR (issues#148): o leitor Dahua/Intelbras do log.cgi (startFind → doSeekFind em páginas → stopFind),
# o de-para tipo → motivo do dvr.yml, os 20 últimos guardados, o limite de 5 min, a pausa depois do 401 e o aviso
# da Saúde que espera a leitura. Nada sai para a rede (WebMock); fixtures inventadas, sem log da casa.
RSpec.describe DvrLogs do
  let(:tenant) { create(:tenant) }
  let(:site) { create(:site, timezone: "America/Sao_Paulo") }
  let(:dvr) do
    create(:device, site: site, driver: "go2rtc", name: "Teste DVR",
                    address: { "host" => "dvr.exemplo.test", "username" => "limitada", "events" => "dahua", "log_username" => "admin" },
                    credential: "video-senha", log_credential: "log-senha")
  end
  let(:cgi) { "http://dvr.exemplo.test/cgi-bin/log.cgi" }
  let(:now) { Time.zone.parse("2026-12-06T13:00:00Z") }

  around { |ex| ActsAsTenant.with_tenant(tenant) { travel_to(Time.zone.parse("2026-12-06T13:00:00Z")) { ex.run } } }

  before { stub_const("DvrLogs::Dahua::PAGE", 4) }

  def fixture(name) = file_fixture("dvr_log/#{name}.txt").read
  def stub_action(action, **query) = stub_request(:get, cgi).with(query: hash_including({ "action" => action }.merge(query.transform_keys(&:to_s))))

  def stub_log!
    stub_action("startFind").to_return(body: fixture("start_find"))
    %w[0 4 8 12].each_with_index { |off, i| stub_action("doSeekFind", offset: off, token: "4021").to_return(body: fixture("page#{i + 1}")) }
    stub_action("stopFind", token: "4021").to_return(body: fixture("stop_find"))
  end

  describe "leitura e de-para" do
    it "lê as páginas, guarda cada reinício com o motivo e fecha a busca" do
      stub_log!
      expect(described_class.read!(dvr)).to eq("ok")

      expect(a_request(:get, cgi).with(query: hash_including("action" => "startFind", "condition.StartTime" => "2026-11-29 10:00:00",
                                                              "condition.EndTime" => "2026-12-06 10:00:00"))).to have_been_made.once
      expect(a_request(:get, cgi).with(query: hash_including("action" => "doSeekFind"))).to have_been_made.times(4)
      expect(a_request(:get, cgi).with(query: hash_including("action" => "stopFind", "token" => "4021"))).to have_been_made.once

      list = described_class.reboots(dvr.reload)
      expect(list.map { |r| [ r["at"].strftime("%d %H:%M"), r["reason"], r["raw"], r["probable"] ] }).to eq([
        [ "06 04:00", "unknown", "ColdReset", nil ],
        [ "06 03:12", "power", "SystemStartUp", true ],
        [ "05 22:47", "power", "PowerFault", nil ],
        [ "05 18:20", "crash", "Watchdog", nil ],
        [ "05 14:04", "upgrade", "Upgrade", nil ],
        [ "05 09:11", "user", "Reboot", nil ],
        [ "05 01:02", "scheduled", "AutoMaintain", nil ]
      ])
      expect(list.first["at"].time_zone.name).to eq("America/Sao_Paulo")
      expect(described_class.last_read(dvr)).to include("result" => "ok", "found" => 7)
      expect(described_class.reason_label(list.second)).to eq("Provável queda de energia")
      expect(described_class.reason_label(list.third)).to eq("Queda de energia")
      expect(described_class.reason_label(list.first)).to eq("Desconhecido")
    end

    it "usa o Digest com a conta do log, nunca a conta limitada do vídeo" do
      challenge = 'Digest realm="Login to TESTE", qop="auth", nonce="abc123", opaque="xyz"'
      stub_action("startFind").to_return({ status: 401, headers: { "WWW-Authenticate" => challenge } }, { body: fixture("start_find") })
      stub_action("doSeekFind").to_return(body: "found=0\r\n")
      stub_action("stopFind").to_return(body: "OK")
      expect(described_class.read!(dvr)).to eq("ok")
      expect(a_request(:get, cgi).with(query: hash_including("action" => "startFind"), headers: { "Authorization" => /\ADigest username="admin", realm="Login to TESTE"/ }))
        .to have_been_made.once
      expect(described_class.last_read(dvr.reload)).to include("result" => "ok", "found" => 0)
    end

    it "boot sem desligamento antes é provável queda de energia; tipo fora do mapa e sem cara de reinício é ignorado" do
      at = ->(s) { Time.zone.parse("2026-12-05 #{s}") }
      map = described_class.profile(dvr)["log_reasons"]
      list = DvrLogs::Reasons.parse([ { "at" => at.("10:00"), "type" => "Login" }, { "at" => at.("10:05"), "type" => "StartUp" },
                                      { "at" => at.("11:00"), "type" => "Shutdown" }, { "at" => at.("12:00"), "type" => "StartUp" } ], map)
      expect(list.map { |r| [ r["reason"], r["raw"], r["probable"] ] }).to eq([ [ "power", "StartUp", true ], [ "user", "Shutdown", nil ], [ "power", "StartUp", true ] ])
    end

    it "guarda só os 20 últimos, sem repetir hora + código" do
      stub_log!
      old = (1..18).map { |i| { "at" => (now - 3.days - i.hours).utc.iso8601, "reason" => "user", "raw" => "Reboot" } }
      dvr.update_column(:log_state, { "reboots" => old + [ { "at" => Time.zone.parse("2026-12-06 04:00 -03:00").utc.iso8601, "reason" => "unknown", "raw" => "ColdReset" } ] })
      described_class.read!(dvr)
      list = described_class.reboots(dvr.reload)
      expect(list.size).to eq(20)
      expect(list.count { |r| r["raw"] == "ColdReset" }).to eq(1)
      expect(list.first["raw"]).to eq("ColdReset")
    end
  end

  describe "falhas viram estado" do
    it "401: senha recusada, pausa de 1 h e sem nova tentativa" do
      stub_action("startFind").to_return(status: 401, headers: { "WWW-Authenticate" => 'Digest realm="x", nonce="n"' })
      expect(described_class.read!(dvr)).to eq("auth")
      expect(a_request(:get, cgi).with(query: hash_including("action" => "startFind"))).to have_been_made.twice # desafio + um pedido com senha
      expect(described_class.last_read(dvr.reload)["result"]).to eq("auth")
      expect(described_class.paused_until(dvr)).to be_within(1.second).of(now + 1.hour)

      travel 10.minutes
      expect(described_class.read!(dvr)).to eq(:limited)
      expect(described_class.request!(dvr)).to eq(:paused)
      travel 51.minutes
      expect(described_class.allowed?(dvr)).to be(true)
    end

    it "trocar a conta tira a pausa" do
      dvr.update_column(:log_state, { "paused_until" => (now + 1.hour).iso8601, "last" => { "result" => "auth" } })
      dvr.reload.update!(log_password: "outra-senha")
      expect(described_class.paused_until(dvr)).to be_nil
      dvr.update_column(:log_state, { "paused_until" => (now + 1.hour).iso8601 })
      dvr.reload.update!(log_username: "admin2")
      expect(described_class.paused_until(dvr)).to be_nil
    end

    it "tempo esgotado e recusa de conexão: sem resposta" do
      stub_action("startFind").to_timeout
      expect(described_class.read!(dvr)).to eq("offline")
      expect(described_class.last_read(dvr.reload)).to include("result" => "offline", "found" => 0)

      travel 6.minutes
      stub_action("startFind").to_raise(Errno::ECONNREFUSED)
      expect(described_class.read!(dvr)).to eq("offline")
    end

    it "resposta fora do formato: estado inválido e o stopFind roda mesmo com o erro" do
      stub_action("startFind").to_return(body: fixture("start_find"))
      stub_action("doSeekFind").to_return(body: "<html>erro</html>")
      stop = stub_action("stopFind", token: "4021").to_return(body: "OK")
      expect(described_class.read!(dvr)).to eq("invalid")
      expect(stop).to have_been_requested.once
      expect(described_class.last_read(dvr.reload)["result"]).to eq("invalid")
    end

    it "o stopFind roda também quando a página cai no meio" do
      stub_action("startFind").to_return(body: fixture("start_find"))
      stub_action("doSeekFind").to_timeout
      stop = stub_action("stopFind", token: "4021").to_return(body: "OK")
      expect(described_class.read!(dvr)).to eq("offline")
      expect(stop).to have_been_requested.once
    end

    it "startFind sem token e HTTP fora de 200: inválido" do
      stub_action("startFind").to_return(body: "Error\r\nBad Request!\r\n")
      expect(described_class.read!(dvr)).to eq("invalid")
      travel 6.minutes
      stub_action("startFind").to_return(status: 404)
      expect(described_class.read!(dvr)).to eq("invalid")
    end

    it "erro inesperado não escapa do worker" do
      allow(DvrLogs::Dahua).to receive(:read).and_raise(ArgumentError, "bug")
      expect(described_class.read!(dvr)).to eq("invalid")
    end
  end

  describe "limite e fila" do
    it "uma leitura a cada 5 min, contando o pedido na fila" do
      stub_log!
      expect(described_class.read!(dvr)).to eq("ok")
      expect(described_class.read!(dvr)).to eq(:limited)
      expect(described_class.request!(dvr)).to eq(:limited)
      expect(a_request(:get, cgi).with(query: hash_including("action" => "startFind"))).to have_been_made.once
      travel 5.minutes + 1.second
      expect { expect(described_class.request!(dvr)).to eq(:queued) }.to have_enqueued_job(DvrLogReadJob).with(dvr.id, nil)
      expect(described_class.reading?(dvr.reload)).to be(true)
      expect(described_class.request!(dvr)).to eq(:limited)
    end

    it "sem usuário ou sem senha a leitura fica desligada" do
      dvr.update!(log_username: "")
      expect(described_class.configured?(dvr)).to be(false)
      expect(described_class.request!(dvr)).to eq(:disabled)
      expect(described_class.read!(dvr)).to eq(:disabled)
      expect(described_class.await(dvr, since: nil)).to be_nil
      expect(a_request(:get, /dvr\.exemplo\.test/)).not_to have_been_made
    end

    it "só vale para o aparelho go2rtc com protocolo de eventos conhecido" do
      expect(described_class.supported?(dvr)).to be(true)
      expect(described_class.supported?(create(:device, site: site, driver: "go2rtc", address: { "events" => "hikvision" }))).to be(false)
      expect(described_class.supported?(create(:device, site: site, driver: "virtual", address: { "events" => "dahua" }))).to be(false)
    end

    it "o job lê o log no fuso do local com a janela pedida (no máximo 24 h)" do
      stub_log!
      DvrLogReadJob.perform_now(dvr.id, (now - 3.days).iso8601)
      expect(a_request(:get, cgi).with(query: hash_including("action" => "startFind", "condition.StartTime" => "2026-12-05 10:00:00"))).to have_been_made
      expect(described_class.last_read(dvr.reload)["result"]).to eq("ok")
      expect(DvrLogReadJob.perform_now(SecureRandom.uuid)).to be_nil
    end

    it "a volta do DVR põe a leitura da janela na fila" do
      dvr.update_column(:log_state, nil)
      p = create(:point, device: dvr, site: site, name: "Movimento · Teste", capability: "motion", value: false, address: { "dvr_event" => "motion", "channel" => 1 })
      p.update_columns(quality: "unavailable", updated_at: now - 2.hours)
      expect { DvrEvents.restore(dvr) }.to have_enqueued_job(DvrLogReadJob).with(dvr.id, (now - 2.hours - 1.minute).iso8601)
      expect { DvrEvents.restore(dvr) }.not_to have_enqueued_job(DvrLogReadJob)
    end
  end

  describe "aviso da Saúde" do
    it "espera a leitura e devolve o reinício mais novo da janela" do
      stub_log!
      r = described_class.await(dvr, since: now - 2.days)
      expect(r).to include("reason" => "unknown", "raw" => "ColdReset")
      expect(a_request(:get, cgi).with(query: hash_including("action" => "startFind", "condition.StartTime" => "2026-12-05 10:00:00"))).to have_been_made
    end

    it "no limite, usa a leitura boa guardada; sem leitura boa, nada" do
      stub_log!
      described_class.read!(dvr)
      expect(described_class.await(dvr.reload, since: now - 1.hour)).to be_nil # 04:00 local = 07:00 UTC, fora da última hora
      expect(described_class.await(dvr, since: now - 7.hours)).to include("raw" => "ColdReset")
      dvr.update_column(:log_state, dvr.log_state.merge("last" => { "result" => "offline" }))
      expect(described_class.await(dvr, since: now - 7.hours)).to be_nil
    end

    it "falha ou demora: devolve nil sem esperar mais que o prazo" do
      stub_action("startFind").to_timeout
      expect(described_class.await(dvr, since: nil)).to be_nil

      dvr.update_column(:log_state, nil)
      allow(described_class).to receive(:read!) { sleep(0.5) && "ok" }
      t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect(described_class.await(dvr, since: nil, wait: 0.05)).to be_nil
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - t).to be < 0.4
    end
  end

  it "o usuário do log é sensível e a senha fica cifrada e fora do serializer" do
    expect(Sensitive.mask(dvr.address)["log_username"]).to eq(Sensitive::MASK)
    raw = ActiveRecord::Base.connection.select_value("SELECT log_credential FROM devices WHERE id = '#{dvr.id}'")
    expect(raw).not_to include("log-senha")
    json = DeviceSerializer.new(dvr, params: { reveal: true }).to_h.to_json
    expect(json).not_to include("log-senha")
    expect(json).not_to include("log_credential")
    dvr.update!(log_password: "")
    expect(dvr.reload.log_credential).to eq("log-senha")
  end
end
