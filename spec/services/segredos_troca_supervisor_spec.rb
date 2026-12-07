require "rails_helper"
require Rails.root.join("supervisor/server").to_s

# Troca automática dos segredos do servidor (issues#160): rota do supervisor que roda o bin/ma-rotate à parte e a
# recriação dos apps que recebem a variável trocada. O valor nunca aparece no log nem na resposta.
RSpec.describe "Supervisor: troca de segredo do servidor" do
  let(:token) { "t" * 40 }
  let(:docker) { FakeDocker.new }
  let(:logs) { [] }
  let(:app) { Supervisor::App.new(docker: docker, token: token, network: "ma-apps", project: "minha-automacao", env: { "MQTT_PASSWORD" => "mq-novo" }) }
  let(:svc) { "svc_#{'A' * 43}" }

  def req(body)
    status, _h, out = app.call(Rack::MockRequest.env_for("/system/secrets/rotate", method: "POST", input: body.to_json, "HTTP_AUTHORIZATION" => "Bearer #{token}"))
    [ status, out.join ]
  end

  def created = docker.calls.select { |c| c[1] == "/containers/create" }

  before do
    allow(Supervisor).to receive(:log) { |m| logs << m }
    sup = docker.add(labels: { "com.docker.compose.project" => "minha-automacao", "com.docker.compose.service" => "supervisor",
                               "com.docker.compose.project.working_dir" => "/opt/ma" })
    docker.inspect(sup)["Config"]["Image"] = "ghcr.io/minhasuite/minha-automacao:latest"
  end

  it "422 para nome fora da lista automática, mais de um nome ou chave de serviço inválida" do
    expect(req(names: %w[SECRET_KEY_BASE]).first).to eq(422)
    expect(req(names: %w[CF_TUNNEL_TOKEN]).first).to eq(422)
    expect(req(names: %w[NAO_EXISTE]).first).to eq(422)
    expect(req(names: %w[MQTT_PASSWORD DB_PASSWORD]).first).to eq(422)
    expect(req(names: "MQTT_PASSWORD").first).to eq(422)
    expect(req({}).first).to eq(422)
    expect(req(names: %w[HOMEKIT_BRIDGE_KEY]).first).to eq(422) # sem a chave nova
    expect(req(names: %w[HOMEKIT_BRIDGE_KEY], value: "curta").first).to eq(422)
    expect(created).to be_empty
  end

  it "202: roda o bin/ma-rotate à parte com o rótulo do atualizador e o log leva só o nome" do
    status, body = req(names: %w[DB_PASSWORD], id: "op-12345678", user_id: "42")
    expect(status).to eq(202)
    expect(JSON.parse(body)["data"]).to include("id" => "op-12345678", "name" => "DB_PASSWORD", "state" => "running")
    c = created.last
    expect(c[2]["Image"]).to eq(Supervisor::App::UPDATER_IMAGE)
    expect(c[2]["Env"]).to eq([ "DIR=/opt/ma", "NAME=DB_PASSWORD", "OP_ID=op-12345678", "USER_ID=42", "APPS=0" ])
    expect(c[2]["Cmd"].last).to eq(Rails.root.join("bin/ma-rotate").read)
    expect(c[2]["Labels"]).to eq(Supervisor::App::UPDATER_LABEL => "1")
    expect(c[3][:name]).to start_with("minha-automacao-rotate-")
    expect(logs).to include("trocar segredo DB_PASSWORD")

    expect(req(names: %w[MQTT_PASSWORD]).first).to eq(409) # o script ainda roda (o mesmo rótulo do atualizador)
  end

  it "409 quando já há atualização ou restauração em andamento" do
    docker.add(labels: { Supervisor::App::UPDATER_LABEL => "1" })
    status, body = req(names: %w[SUPERVISOR_TOKEN])
    expect(status).to eq(409)
    expect(body).to include("em andamento")
  end

  it "chave de serviço: o token só vai no Env do container (nunca no comando, no log ou na resposta)" do
    status, body = req(names: %w[BLE_SCANNER_KEY], value: svc, id: "x" * 4) # id inválido: o supervisor gera outro
    expect(status).to eq(202)
    expect(body).not_to include(svc)
    env = created.last[2]["Env"]
    expect(env).to include("NAME=BLE_SCANNER_KEY", "NEW_VALUE=#{svc}", "APPS=0")
    expect(env.find { _1.start_with?("OP_ID=") }).to match(/\AOP_ID=\h{8}-/)
    expect(created.last[2]["Cmd"].join).not_to include(svc)
    expect(logs.join).not_to include(svc)
  end

  it "MQTT_PASSWORD e Z2M_FRONTEND_TOKEN pedem a recriação dos apps; o compose repassa ao supervisor todo o SERVER_ENV" do
    req(names: %w[MQTT_PASSWORD])
    expect(created.last[2]["Env"]).to include("APPS=1")
    compose = YAML.safe_load_file(Rails.root.join("docker-compose.local.yml"), aliases: true)
    expect(compose.dig("services", "supervisor", "environment").keys).to include(*AppCatalog::SERVER_ENV)
  end

  it "recria só os apps instalados que recebem a variável, com o valor que o supervisor leu agora" do
    docker.add(labels: { AppCatalog::LABEL => "zigbee2mqtt", "minha-automacao.options" => { serial_port: "/dev/ttyUSB0" }.to_json },
               env: [ "ZIGBEE2MQTT_CONFIG_MQTT_PASSWORD=mq-velho" ], policy: "unless-stopped")
    docker.add(labels: { AppCatalog::LABEL => "uptime_kuma" }, policy: "unless-stopped")

    expect(app.recreate_server_env!("MQTT_PASSWORD")).to eq("recreated" => [ "zigbee2mqtt" ], "failed" => [])
    z2m = docker.containers([ "#{AppCatalog::LABEL}=zigbee2mqtt" ]).first
    expect(z2m.dig("Config", "Env")).to include("ZIGBEE2MQTT_CONFIG_MQTT_PASSWORD=mq-novo", "ZIGBEE2MQTT_CONFIG_SERIAL_PORT=/dev/zigbee")
    expect(z2m.dig("HostConfig", "RestartPolicy", "Name")).to eq("unless-stopped")
    expect(docker.containers([ "#{AppCatalog::LABEL}=uptime_kuma" ]).size).to eq(1) # não recebe a variável: fica
    expect(app.recreate_server_env!("DB_PASSWORD")).to eq("recreated" => [], "failed" => [])

    allow(docker).to receive(:pull).and_raise(Supervisor::Error, "sem internet")
    expect(app.recreate_server_env!("MQTT_PASSWORD")).to eq("recreated" => [], "failed" => [ "zigbee2mqtt" ])
    expect(docker.containers([ "#{AppCatalog::LABEL}=zigbee2mqtt" ]).size).to eq(1) # falhou antes de apagar
  end
end
