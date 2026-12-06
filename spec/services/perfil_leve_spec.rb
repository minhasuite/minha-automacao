require "rails_helper"
require "open3"
require "tmpdir"

# Perfil do instalador (issues#138): a escolha e a escrita do .env rodam o próprio install.sh (`source` só carrega as
# funções), sem root, apt nem docker; a memória vem de um /proc/meminfo falso (MA_MEMINFO).
RSpec.describe "Perfil leve/padrão do instalador" do
  let(:install_sh) { Rails.root.join("install.sh").to_s }
  let(:leve) do
    { "WEB_CONCURRENCY" => "1", "RAILS_MAX_THREADS" => "3", "DB_POOL_WEB" => "8", "JOB_THREADS" => "3", "JOB_SLOW_THREADS" => "1",
      "DB_POOL" => "18", "PG_SHARED_BUFFERS" => "128MB", "PG_MAX_CONNECTIONS" => "40", "PG_WORK_MEM" => "2MB", "CAMERA_PRELOAD" => "off" }
  end
  let(:segredos) { "SECRET_KEY_BASE=abc123\nDB_PASSWORD=segredo\nIMAGE=ghcr.io/minhasuite/minha-automacao:v1.0.0\n" }
  let(:dir) { Dir.mktmpdir("perfil") }

  after { FileUtils.rm_rf(dir) }

  def env_path = File.join(dir, ".env")
  def env = File.read(env_path)
  def lines = env.lines.map(&:chomp)
  def value(key) = lines.select { |l| l.start_with?("#{key}=") }.map { |l| l.split("=", 2).last }

  # Roda perfil_escolher + perfil_aplicar como o install.sh faz. `existia`: o .env já existia antes desta execução.
  def install(perfil: nil, mem_mib: 8192, existia: File.exist?(env_path))
    File.write(env_path, "") unless File.exist?(env_path)
    meminfo = File.join(dir, "meminfo")
    File.write(meminfo, "MemTotal:       #{mem_mib * 1024} kB\nMemFree:        1000 kB\n")
    vars = { "MA_MEMINFO" => meminfo, "MA_PERFIL" => perfil.to_s }
    script = %(source "$1"; perfil_escolher "$2" "$3"; echo "PERFIL=$PERFIL"; perfil_aplicar "$PERFIL" "$2")
    out, status = Open3.capture2e(vars, "bash", "-c", script, "bash", install_sh, env_path, existia ? "1" : "0")
    [ out, status ]
  end

  def chose(out) = out[/^PERFIL=(\w+)/, 1]

  it "MA_PERFIL=leve grava MA_PERFIL e os valores enxutos" do
    out, status = install(perfil: "leve")
    expect(status).to be_success, out
    expect(chose(out)).to eq("leve")
    expect(value("MA_PERFIL")).to eq([ "leve" ])
    leve.each { |k, v| expect(value(k)).to eq([ v ]), k }
  end

  it "MA_PERFIL inválido falha com a mensagem e não escreve nada" do
    out, status = install(perfil: "turbo")
    expect(status).not_to be_success
    expect(out).to include("MA_PERFIL=turbo não existe")
    expect(env).to eq("")
  end

  it "instalação nova sem MA_PERFIL escolhe pela memória (até 4608 MiB = leve)" do
    out, = install(mem_mib: 3800, existia: false)
    expect(chose(out)).to eq("leve")
    expect(value("JOB_THREADS")).to eq([ "3" ])

    FileUtils.rm_f(env_path)
    out, = install(mem_mib: 4608, existia: false)
    expect(chose(out)).to eq("leve")

    FileUtils.rm_f(env_path)
    out, = install(mem_mib: 7900, existia: false)
    expect(chose(out)).to eq("padrao")
    expect(lines).to eq([ "MA_PERFIL=padrao" ]) # o padrão não grava nenhuma chave
  end

  it ".env antigo sem MA_PERFIL fica padrão mesmo com pouca memória, sem mexer no que já tinha" do
    File.write(env_path, segredos + "CAMERA_PRELOAD=off\n")
    out, = install(mem_mib: 2048)
    expect(chose(out)).to eq("padrao")
    expect(env).to eq(segredos + "CAMERA_PRELOAD=off\nMA_PERFIL=padrao\n")
  end

  it "MA_PERFIL já gravado continua sem a variável; a variável na chamada manda" do
    File.write(env_path, segredos)
    install(perfil: "leve")
    out, = install(mem_mib: 16_000)
    expect(chose(out)).to eq("leve")
    out, = install(perfil: "padrao", mem_mib: 1024)
    expect(chose(out)).to eq("padrao")
  end

  it "valor à mão fica e o instalador avisa" do
    File.write(env_path, segredos + "JOB_THREADS=4\nCAMERA_PRELOAD=on\n")
    out, = install(perfil: "leve")
    expect(value("JOB_THREADS")).to eq([ "4" ])
    expect(value("CAMERA_PRELOAD")).to eq([ "on" ])
    expect(out).to include("Aviso: JOB_THREADS=4 ficou como está", "Aviso: CAMERA_PRELOAD=on ficou como está")
    expect(value("WEB_CONCURRENCY")).to eq([ "1" ])

    out, = install(perfil: "padrao")
    expect(value("JOB_THREADS")).to eq([ "4" ])
    expect(out).to include("Aviso: JOB_THREADS=4")
  end

  it "leve com chave no valor do padrão passa para o do leve" do
    File.write(env_path, segredos + "WEB_CONCURRENCY=2\nPG_SHARED_BUFFERS=256MB\n")
    install(perfil: "leve")
    expect(value("WEB_CONCURRENCY")).to eq([ "1" ])
    expect(value("PG_SHARED_BUFFERS")).to eq([ "128MB" ])
  end

  it "leve → padrão remove as chaves do leve e mantém segredos, IMAGE= e valor à mão" do
    File.write(env_path, segredos)
    install(perfil: "leve")
    File.write(env_path, env.sub("DB_POOL_WEB=8", "DB_POOL_WEB=12"))
    install(perfil: "padrao")
    expect(lines).to eq(segredos.lines.map(&:chomp) + [ "DB_POOL_WEB=12", "MA_PERFIL=padrao" ])
  end

  it "rodar duas vezes não duplica linha nem mexe em segredo" do
    File.write(env_path, segredos)
    install(perfil: "leve")
    first = env
    install(perfil: "leve")
    install
    expect(env).to eq(first)
    expect(lines.size).to eq(lines.uniq.size)
    expect(env).to start_with(segredos)
  end

  # Atualizar (bin/ma-update) só troca IMAGE= e o compose vem da imagem nova: as chaves do perfil precisam
  # continuar lidas pelo compose com o padrão igual ao do perfil padrão.
  it "rodar de novo sem MA_TAG nem MA_IMAGE mantém o IMAGE= do .env; com MA_TAG troca" do
    File.write(env_path, segredos)
    run = ->(vars) { Open3.capture2e(vars, "bash", "-c", %(source "$1"; imagem_escolher "$2"; echo "IMAGE=$IMAGE"), "bash", install_sh, env_path) }
    out, = run.call({ "MA_TAG" => nil, "MA_IMAGE" => nil })
    expect(out).to include("IMAGE=ghcr.io/minhasuite/minha-automacao:v1.0.0")
    out, = run.call({ "MA_TAG" => "v2.0.0", "MA_IMAGE" => nil })
    expect(out).to include("IMAGE=ghcr.io/minhasuite/minha-automacao:v2.0.0")
    FileUtils.rm_f(env_path)
    out, = run.call({ "MA_TAG" => nil, "MA_IMAGE" => nil })
    expect(out).to include("IMAGE=ghcr.io/minhasuite/minha-automacao:latest-stable")
  end

  it "o compose lê cada chave do perfil com o padrão igual ao do install.sh, e o ma-update só troca IMAGE=" do
    compose = Rails.root.join("docker-compose.local.yml").read
    padrao = leve.keys.to_h do |k|
      out, = Open3.capture2e("bash", "-c", %(source "$1"; perfil_valor padrao "$2"), "bash", install_sh, k)
      [ k, out.strip ]
    end
    (leve.keys - %w[CAMERA_PRELOAD]).each do |k|
      expect(compose).to include("${#{k}:-#{padrao[k]}}"), k
    end
    expect(compose).to include("env_file: .env") # CAMERA_PRELOAD chega ao worker por aqui (desligada sem a chave)

    update = Rails.root.join("bin/ma-update").read
    expect(update.scan(/sed -i '[^']*' \.env/)).to eq([ "sed -i '/^IMAGE=/d' .env" ])
    expect(update.scan(/>>\s*\.env/).size).to eq(1)
  end

  describe "Saúde → Servidor" do
    let(:owner) { create(:user) }

    around do |ex|
      old = ENV.fetch("MA_PERFIL", nil)
      ex.run
    ensure
      old ? ENV["MA_PERFIL"] = old : ENV.delete("MA_PERFIL")
    end

    def profile_item(perfil, temp: 50)
      perfil ? ENV["MA_PERFIL"] = perfil : ENV.delete("MA_PERFIL")
      allow(ServerVitals).to receive(:temperature).and_return(temp)
      Health::Checks::Server.items(owner.tenant).find { |i| i.key == "profile" }
    end

    it "mostra o perfil leve, o padrão e o vazio como padrão, sempre ok" do
      expect(profile_item("leve")).to have_attributes(status: "ok", title: "Perfil: leve", detail: include("MA_PERFIL=padrao"))
      expect(profile_item("padrao")).to have_attributes(status: "ok", title: "Perfil: padrão", detail: include("MA_PERFIL=leve"))
      expect(profile_item(nil)).to have_attributes(status: "ok", title: "Perfil: padrão")
      expect(profile_item("turbo")).to have_attributes(title: "Perfil: padrão")
    end

    it "com a temperatura em atenção e o perfil padrão, sugere o leve" do
      expect(profile_item("padrao", temp: 90).detail).to include("esquentando", "MA_PERFIL=leve")
      expect(profile_item("leve", temp: 90).detail).not_to include("esquentando")
    end

    it "fala inglês e espanhol" do
      I18n.with_locale(:en) { expect(profile_item("leve").title).to eq("Profile: light") }
      I18n.with_locale(:es) { expect(profile_item("padrao").title).to eq("Perfil: estándar") }
    end
  end
end
