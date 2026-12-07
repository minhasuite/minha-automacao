require "rails_helper"
require "open3"

# bin/ma-rotate (issues#160) rodado de verdade com um `docker` de mentira no PATH: regrava só a linha da variável,
# mantém o chmod 600, sobe com os perfis em uso, faz o ALTER USER pelo stdin, volta o .env se o /up não responder e
# nunca põe o valor em argumento de comando nem no status.
RSpec.describe "bin/ma-rotate" do
  let(:dir) { Pathname(Dir.mktmpdir) }
  let(:fake_bin) { Pathname(Dir.mktmpdir) }
  let(:env_text) do
    "# instalação\nAPP_HOST=192.168.0.2\nDB_PASSWORD=senha-antiga-do-banco-0123456789abcdef\nMQTT_PASSWORD=mqtt-antiga-0123456789abcdef0123\n" \
      "MQTT_URL_EXTRA=nao-mexe\nHOMEKIT_BRIDGE_KEY=svc_#{'v' * 43}\nCF_TUNNEL_TOKEN=tunel\n"
  end

  before do
    (dir / "backups").mkpath
    (dir / ".env").write(env_text)
    (dir / ".env").chmod(0o600)
    docker = fake_bin / "docker"
    docker.write(<<~'SH')
      #!/bin/sh
      echo "$*" >> "$FAKE_LOG"
      case "$*" in
        "compose ps --services --status running") printf 'web\ndb\nsupervisor\nhomekit-bridge\n' ;;
        "compose config --services") printf 'db\nweb\nsupervisor\n' ;;
        "compose config --profiles") printf 'homekit\nvoz\ntunnel\n' ;;
        "compose --profile homekit config --services") printf 'db\nweb\nsupervisor\nhomekit-bridge\n' ;;
        "compose --profile voz config --services") printf 'db\nweb\nsupervisor\nwyoming-piper\n' ;;
        "compose --profile tunnel config --services") printf 'db\nweb\nsupervisor\ncloudflared\n' ;;
        *"exec -T db sh -c pg_dump"*) echo "dump" ;;
        *"exec -T db psql"*) cat >> "$FAKE_PSQL" ;;
        *"exec -T web curl"*)
          n=$(cat "$FAKE_FAILS" 2>/dev/null || echo 0)
          if [ "$n" -gt 0 ]; then echo $((n - 1)) > "$FAKE_FAILS"; exit 1; fi ;;
        *"exec -T supervisor"*) echo '{"recreated":["zigbee2mqtt"],"failed":["node_red"]}' ;;
      esac
      exit 0
    SH
    docker.chmod(0o755)
  end

  after { FileUtils.rm_rf([ dir, fake_bin ]) }

  def run(name, fails: 0, extra: {})
    (dir / "fails").write(fails.to_s)
    env = { "PATH" => "#{fake_bin}:#{ENV.fetch('PATH')}", "DIR" => dir.to_s, "NAME" => name, "OP_ID" => "op-123456789", "USER_ID" => "7",
            "APPS" => "0", "FAKE_LOG" => (dir / "docker.log").to_s, "FAKE_PSQL" => (dir / "psql.in").to_s, "FAKE_FAILS" => (dir / "fails").to_s,
            "HEALTH_TRIES" => "2", "HEALTH_SLEEP" => "0" }.merge(extra)
    out, status = Open3.capture2e(env, "sh", Rails.root.join("bin/ma-rotate").to_s)
    [ out, status ]
  end

  def status_json = JSON.parse((dir / "backups/secrets-status.json").read)
  def env_value(name) = (dir / ".env").read[/^#{name}=(.*)$/, 1]
  def docker_log = (dir / "docker.log").read

  it "troca só a linha, mantém o resto e o chmod 600, sobe com os perfis em uso e recria os apps" do
    out, st = run("MQTT_PASSWORD", extra: { "APPS" => "1" })
    expect(st.exitstatus).to eq(0)
    novo = env_value("MQTT_PASSWORD")
    expect(novo).to match(/\A\h{64}\z/)
    expect((dir / ".env").read).to eq(env_text.sub(/^MQTT_PASSWORD=.*$/, "MQTT_PASSWORD=#{novo}"))
    expect((dir / ".env").stat.mode & 0o777).to eq(0o600)
    expect(status_json).to include("id" => "op-123456789", "name" => "MQTT_PASSWORD", "user_id" => "7", "state" => "done",
                                   "step" => "done", "apps_failed" => [ "node_red" ])
    up = docker_log.lines.find { _1.include?("up -d") }
    expect(up).to include("--profile homekit", "--profile tunnel")
    expect(up).not_to include("--profile voz")
    expect(docker_log).to include("recreate-apps MQTT_PASSWORD")
    expect(Dir[dir / "backups/env-antes-da-troca-*"]).to be_empty
    [ out, docker_log, (dir / "backups/secrets-status.json").read ].each { expect(_1).not_to include(novo) }
  end

  it "DB_PASSWORD: pg_dump, ALTER USER pelo stdin e o .env na mesma operação" do
    _, st = run("DB_PASSWORD")
    expect(st.exitstatus).to eq(0)
    novo = env_value("DB_PASSWORD")
    expect((dir / "psql.in").read).to eq("ALTER USER minha_automacao PASSWORD '#{novo}';\n")
    expect(Dir[dir / "backups/antes-da-troca-*.sql.gz"].size).to eq(1)
    expect(docker_log).not_to include(novo)
    expect(docker_log).to include("exec -T web bundle exec ruby") # conexão de verdade com o banco
    expect(status_json["state"]).to eq("done")
  end

  it "sem resposta do /up: volta o ALTER USER e o .env anterior e sobe de novo (rolled_back)" do
    _, st = run("DB_PASSWORD", fails: 2)
    expect(st.exitstatus).to eq(1)
    expect((dir / ".env").read).to eq(env_text)
    alters = (dir / "psql.in").read.lines
    expect(alters.size).to eq(2)
    expect(alters.last).to eq("ALTER USER minha_automacao PASSWORD 'senha-antiga-do-banco-0123456789abcdef';\n")
    expect(status_json).to include("state" => "rolled_back", "step" => "done")
    expect(docker_log.lines.count { _1.include?("up -d") }).to eq(2)
    expect(Dir[dir / "backups/env-antes-da-troca-*"]).to be_empty
  end

  it "volta do ALTER USER com aspas simples no valor antigo (editado à mão) dobra as aspas" do
    (dir / ".env").write(env_text.sub("senha-antiga-do-banco-0123456789abcdef", "velha'com'aspas"))
    _, st = run("DB_PASSWORD", fails: 2)
    expect(st.exitstatus).to eq(1)
    expect((dir / "psql.in").read.lines.last).to eq("ALTER USER minha_automacao PASSWORD 'velha''com''aspas';\n")
    expect(status_json["state"]).to eq("rolled_back")
  end

  it "nem a volta subiu: failed no passo rollback, com a cópia do .env guardada (600)" do
    _, st = run("MQTT_PASSWORD", fails: 10)
    expect(st.exitstatus).to eq(1)
    expect(status_json).to include("state" => "failed", "step" => "rollback")
    expect(status_json["message"]).to include("docs/segredos.md")
    copy = Dir[dir / "backups/env-antes-da-troca-*"]
    expect(copy.size).to eq(1)
    expect(File.stat(copy.first).mode & 0o777).to eq(0o600)
    expect((dir / ".env").read).to eq(env_text)
  end

  it "chave de serviço: grava o token que veio pelo Env, sem ele em argumento" do
    svc = "svc_#{'N' * 43}"
    _, st = run("HOMEKIT_BRIDGE_KEY", extra: { "NEW_VALUE" => svc })
    expect(st.exitstatus).to eq(0)
    expect(env_value("HOMEKIT_BRIDGE_KEY")).to eq(svc)
    expect(docker_log).not_to include(svc)
    expect(status_json.to_json).not_to include(svc)
  end

  it "nome inválido não mexe em nada" do
    _, st = run("X;rm -rf /")
    expect(st.exitstatus).to eq(1)
    expect(status_json).to include("state" => "failed", "step" => "check")
    expect((dir / ".env").read).to eq(env_text)
  end

  it "não liga o rastreio do shell nem imprime o valor" do
    script = Rails.root.join("bin/ma-rotate").read
    expect(script).not_to match(/^\s*set -[a-z]*x/)
    expect(script).not_to match(/echo[^\n]*\$\{?(NEW|OLD|NEW_VALUE)\b/)
    expect(system("sh", "-n", Rails.root.join("bin/ma-rotate").to_s)).to be(true)
  end
end
