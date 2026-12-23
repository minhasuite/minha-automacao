require "rails_helper"

# Ar-condicionado IR da Tuya (issues#402): pontos do mapa, comando com o
# estado inteiro e leitura pela OpenAPI do projeto Tuya IoT. Tudo com WebMock:
# nenhum ar de verdade é acionado.
RSpec.describe Tuya::IrAc do
  let(:tenant) { create(:tenant) }
  let(:site) { create(:site) }
  let(:host) { "https://openapi.tuyaus.com" }
  let(:access_id) { "AID-1234567" }
  let(:access_secret) { "SEGREDO-do-projeto-0987" }
  let(:project) { { "access_id" => access_id, "access_secret" => access_secret, "region" => "us" } }
  let(:integration) do
    site.integrations.create!(driver: "tuya", name: "Smart Life", status: "ok", credentials: {
      "user_code" => "abc", "endpoint" => "https://apigw.tuyaus.com",
      "token" => { "t" => (Time.now.to_f * 1000).to_i, "expire_time" => 7200, "access_token" => "AT", "refresh_token" => "RT" }
    }.merge(project).to_json)
  end
  let(:device) do
    create(:device, site: site, name: "Ar Condicionado", driver: "tuya_cloud", integration: integration, external_id: "ac1", address: { "via" => "hub1" })
  end
  let(:points) do
    Integrations.add_points(device, "points" => described_class.points("infrared_ac", "ac1", "hub1"))
    device.points.reload.index_by { |p| p.address["ir_ac"] }
  end
  let(:command_url) { "#{host}/v2.0/infrareds/hub1/air-conditioners/ac1/scenes/command" }
  let(:status_url) { "#{host}/v2.0/infrareds/hub1/remotes/ac1/ac/status" }
  let(:sent) { [] }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  # Assinatura calculada à parte (o "novo" algoritmo da Tuya).
  def expected_sign(req, token: nil)
    uri = URI(req.uri.to_s)
    path = uri.query ? "#{uri.path}?#{uri.query}" : uri.path
    text = "#{access_id}#{token}#{req.headers['T']}#{req.headers['Nonce']}#{req.method.to_s.upcase}\n#{Digest::SHA256.hexdigest(req.body.to_s)}\n\n#{path}"
    OpenSSL::HMAC.hexdigest("SHA256", access_secret, text).upcase
  end

  def stub_token(token: "OT-1")
    stub_request(:get, "#{host}/v1.0/token?grant_type=1").to_return do |req|
      raise "assinatura do token errada" unless req.headers["Sign"] == expected_sign(req) && req.headers["Client-Id"] == access_id && req.headers["Sign-Method"] == "HMAC-SHA256"

      { body: { success: true, result: { access_token: token, expire_time: 7200, refresh_token: "x", uid: "u" } }.to_json }
    end
  end

  def stub_command(response = { body: { success: true, result: true }.to_json })
    stub_request(:post, command_url).to_return do |req|
      raise "assinatura do comando errada" unless req.headers["Sign"] == expected_sign(req, token: "OT-1") && req.headers["Access-Token"] == "OT-1"

      sent << JSON.parse(req.body)
      response
    end
  end

  def command(point, cmd, value = nil)
    record = Points::Command.call(point, cmd, value, source: "web", user: nil)
    ExecuteCommandJob.perform_now(record.id)
    record.reload
  end

  describe "pontos do mapa" do
    it "Ligado, Modo, Temperatura desejada e Ventilação, sensíveis, com hub e controle no endereço" do
      expect(points.keys).to match_array(%w[power mode temp wind])
      expect(points["power"]).to have_attributes(name: "Ligado", capability: "onoff", risk: "sensitive", writable: true)
      expect(points["mode"]).to have_attributes(name: "Modo", capability: "enum", options: %w[frio quente auto ventilar secar])
      expect(points["temp"]).to have_attributes(name: "Temperatura desejada", capability: "setpoint", unit: "°C", min: 16, max: 30, step: 1)
      expect(points["wind"]).to have_attributes(name: "Ventilação", options: %w[auto baixa média alta])
      expect(points["temp"].address).to include("ir_hub" => "hub1", "ir_remote" => "ac1", "ir" => "infrared_ac")
      expect(described_class.points("infrared_tv", "tv", "hub1")).to eq([])
    end
  end

  describe "comando" do
    before do
      stub_token
      stub_command
    end

    it "assina, pega o token e manda o estado inteiro; irmão sem valor usa o padrão do mapa" do
      cmd = command(points["power"], "on")
      expect(cmd.status).to eq("confirmed")
      expect(sent).to eq([ { "power" => 1, "mode" => 0, "temp" => 23, "wind" => 0 } ])
      expect(points["power"].reload.value).to be true
      expect(points["temp"].reload.value.to_d).to eq(23)
      expect(integration.reload.secrets["openapi_token"]).to include("access_token" => "OT-1")
    end

    it "modo, temperatura e vento com o ar desligado não ligam o ar; o token guardado é reaproveitado" do
      points["power"].report!(false)
      points["mode"].report!("quente")
      points["wind"].report!("alta")
      command(points["temp"], "set", 26)
      command(points["mode"], "select", "secar")
      command(points["wind"], "select", "baixa")
      expect(sent).to eq([ { "power" => 0, "mode" => 1, "temp" => 26, "wind" => 3 },
                           { "power" => 0, "mode" => 4, "temp" => 26, "wind" => 3 },
                           { "power" => 0, "mode" => 4, "temp" => 26, "wind" => 1 } ])
      expect(points["power"].reload.value).to be false
      expect(points["temp"].reload.value.to_d).to eq(26)
      expect(a_request(:get, "#{host}/v1.0/token?grant_type=1")).to have_been_made.once
    end
  end

  describe "falhas do comando" do
    before { stub_token }

    it "4xx = comando failed com erro legível, sem repetir" do
      stub_command(status: 400, body: "{}")
      cmd = command(points["power"], "on")
      expect(cmd).to have_attributes(status: "failed", error: "A Tuya respondeu 400.")
      expect(a_request(:post, command_url)).to have_been_made.once
      expect(points["power"].reload.value).to be_nil
    end

    it "recusa da Tuya (success false) = failed com a mensagem dela" do
      stub_command(body: { success: false, code: 30_001, msg: "device offline" }.to_json)
      expect(command(points["power"], "on")).to have_attributes(status: "failed", error: "A Tuya recusou: device offline.")
    end

    it "429 e 503 = Transient (repete); conexão que não abriu também" do
      [ 429, 503 ].each do |code|
        stub_request(:post, command_url).to_return(status: code, headers: { "Retry-After" => "7" })
        err = (Drivers::TuyaCloud.new.execute(points["power"], "on", nil) rescue $!)
        expect(err).to be_a(Tuya::OpenApi::Busy)
        expect(Transient.retryable?(err)).to be(true), code.to_s
      end
      stub_request(:post, command_url).to_raise(Errno::ECONNREFUSED)
      err = (Drivers::TuyaCloud.new.execute(points["power"], "on", nil) rescue $!)
      expect(Transient.retryable?(err)).to be true
      expect(points["power"].reload.value).to be_nil
    end

    it "token vencido na Tuya (1010): pede outro e repete uma vez" do
      integration.merge_secrets!("openapi_token" => { "access_token" => "VELHO", "expire_at" => Time.now.to_i + 3600 })
      stub_request(:post, command_url).to_return({ body: { success: false, code: 1010, msg: "token invalid" }.to_json }, { body: { success: true, result: true }.to_json })
      expect(command(points["power"], "on").status).to eq("confirmed")
      expect(a_request(:post, command_url)).to have_been_made.twice
    end
  end

  describe "leitura" do
    it "só GET do último estado: grava os pontos e nunca chama o comando" do
      stub_token
      stub_request(:get, status_url).to_return(body: { success: true, result: { power: "1", mode: "2", temp: "21", wind: "3" } }.to_json)
      points
      Integrations::TuyaPlugin.refresh(integration)
      expect(points.transform_values { |p| p.reload.value }).to include("power" => true, "mode" => "auto", "wind" => "alta")
      expect(points["temp"].value.to_d).to eq(21)
      expect(points.values.map(&:quality).uniq).to eq([ "good" ])
      expect(a_request(:post, /scenes\/command/)).not_to have_been_made
    end

    it "sem estado = indisponível, sem valor inventado" do
      stub_token
      stub_request(:get, status_url).to_return(body: { success: true, result: {} }.to_json)
      points["temp"].report!(24)
      described_class.refresh(integration, [ device.reload ])
      expect(points.values.map { |p| p.reload.quality }.uniq).to eq([ "unavailable" ])
      expect(points["temp"].value.to_d).to eq(24)
      expect(a_request(:post, /scenes\/command/)).not_to have_been_made
    end

    it "sem credencial = indisponível sem chamar a Tuya; falha de um ar não derruba a conferência" do
      integration.update!(credentials: integration.secrets.except("access_id", "access_secret").to_json)
      points
      described_class.refresh(integration, [ device.reload ])
      expect(points.values.map { |p| p.reload.quality }.uniq).to eq([ "unavailable" ])
      expect(a_request(:any, /openapi/)).not_to have_been_made

      integration.update!(credentials: integration.secrets.merge(project).to_json)
      stub_request(:get, "#{host}/v1.0/token?grant_type=1").to_return(status: 500)
      expect { Integrations::TuyaPlugin.refresh_ir(integration) }.not_to raise_error
    end
  end

  describe "credencial" do
    it "o Secret não aparece na mensagem de erro nem no last_error; recusa marca a integração" do
      stub_request(:get, "#{host}/v1.0/token?grant_type=1").to_return(body: { success: false, code: 1004, msg: "sign invalid for #{access_secret}" }.to_json)
      err = (Tuya::OpenApi.new(integration).ac_status("hub1", "ac1") rescue $!)
      expect(err).to be_a(Integrations::AuthError)
      expect(err.message).not_to include(access_secret)
      expect(err.message).to include(Secrets::FILTERED)
      integration.error!(err)
      expect(integration.reload.last_error).not_to include(access_secret)
      expect(Tuya::OpenApi.denied?(integration)).to be true
    end

    it "sem Access ID/Secret o cliente nem abre" do
      integration.update!(credentials: integration.secrets.except("access_secret").to_json)
      expect { Tuya::OpenApi.new(integration) }.to raise_error(Integrations::AuthError, /Access ID/)
    end
  end

  describe "Saúde" do
    def finding = Diagnostics.run(site).find { |f| f.rule.key == "ir_ac_credential" && f.device == device }

    it "sem a credencial diz o que falta e oferece só o link da integração; recusada diz para conferir" do
      points
      integration.update!(credentials: integration.secrets.except("access_id", "access_secret").to_json)
      f = finding
      expect(f.reason).to include("Tuya IoT Platform", "Access ID", "Access Secret")
      expect(f.fixes).to eq(%w[reconfigure])
      expect(Diagnostics.fix("reconfigure").kind).to eq(:link)

      integration.update!(credentials: integration.secrets.merge(project).to_json)
      expect(finding).to be_nil
      integration.merge_settings!("openapi_denied" => true)
      expect(finding.reason).to include("recusou")
    end
  end

  describe "ponte Matter" do
    let(:bridge) { Bridges::MatterBridge }

    it "Temperatura desejada vira termostato (centésimos) e o 'set' chega ao IR em °C; Ligado vira tomada" do
      stub_token
      stub_command
      temp = points["temp"]
      temp.report!(24)
      expect(bridge.type_for(temp)).to eq("thermostat")
      expect(bridge.type_for(points["power"])).to eq("on_off_plug")
      # issues#403: Ligado e Modo (frio/quente/…) dão o systemMode; desligado = 0, e a Ventilação não é o modo.
      expect(bridge.mode_point(temp)).to eq(points["mode"])
      expect(bridge.state("thermostat", temp)).to eq("thermostat" => { "occupiedHeatingSetpoint" => 2400, "occupiedCoolingSetpoint" => 2400, "systemMode" => 0 })
      expect(bridge.command("thermostat", temp, "thermostat.occupiedCoolingSetpoint", 2200)).to eq([ "set", 22.0 ])

      BridgeExposure.create!(site: site, point: temp, bridge: "matter")
      record = Bridges.command!(bridge, temp, "thermostat.occupiedHeatingSetpoint", 2500)
      ExecuteCommandJob.perform_now(record.id)
      expect(record.reload.status).to eq("confirmed")
      expect(sent.last).to include("temp" => 25, "power" => 0)
    end
  end
end
