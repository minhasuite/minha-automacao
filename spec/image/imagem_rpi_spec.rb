require "rails_helper"
require "yaml"
require "open3"

# Imagem pronta do Raspberry Pi 4/5 e o arm64 na CI (issues#164; image/rpi, .github/workflows/imagem-arm64.yml e
# imagem-rpi.yml, docs/instalacao.md "Raspberry Pi"). O build de verdade (pi-gen por emulação) e o boot são do
# runner e do Pi: aqui fica o contrato que não pode quebrar sem ninguém ver.
RSpec.describe "Imagem do Raspberry Pi (image/rpi) e arm64 na CI" do
  let(:rpi) { Rails.root.join("image/rpi") }
  let(:extra) { Rails.root.join("image/mkosi/mkosi.extra") }
  let(:build) { rpi.join("build.sh").read }
  let(:stage) { rpi.join("stage-ma/00-ma/01-run.sh").read }

  def workflow(nome)
    wf = YAML.load_file(Rails.root.join(".github/workflows/#{nome}"))
    [ wf, wf["on"] || wf[true] ]
  end

  def passos(job) = job["steps"].map { |s| s["run"].to_s }.join("\n")

  describe "CI do arm64" do
    it "roda à parte, depois do CI/CD, com concurrency própria, e o CI/CD não espera por ele" do
      wf, on = workflow("imagem-arm64.yml")
      expect(on["workflow_run"]).to eq("workflows" => [ "CI/CD" ], "types" => [ "completed" ])
      expect(on.keys).to contain_exactly("workflow_run", "workflow_dispatch")
      expect(wf["concurrency"]["group"]).to start_with("imagem-arm64-")
      expect(wf["concurrency"]["cancel-in-progress"]).to be(false)

      ci, = workflow("ci-cd.yml")
      expect(ci["jobs"].keys.grep(/arm|rpi/)).to be_empty
      expect(passos(ci["jobs"]["build"])).not_to include("linux/arm64")
    end

    it "usa as mesmas tags do build, reaproveita o digest amd64 e confere RELEASE_TAG, binfmt e o pesado" do
      wf, = workflow("imagem-arm64.yml")
      job = wf["jobs"]["arm64"]
      run = passos(job)
      expect(job["if"]).to include("'master'", "startsWith(github.event.workflow_run.head_branch, 'v')", "pull_request")
      expect(run).to include('tags="$release latest-stable"', 'tags="latest sha-$sha $release latest-beta"', 'origem="sha-$sha"')
      expect(run).to include('select(.name == "build")', "ghcr-manifesto.sh\" digest", "ghcr-manifesto.sh juntar", "RELEASE_TAG")
      expect(run).to include("--platform linux/arm64", "--memory=10g", "--memory-swap=10g", "--rm", "PESADO_BIN", "for t in 1 2 3")
      expect(run).to include("binfmt", "qemu-user-static-aarch64", "skill runner-ci")
      expect(run).not_to include("manifest push --all")
      expect(Rails.root.join(".github/scripts/ghcr-manifesto.sh")).to be_executable
    end

    it "a imagem do Pi sai só na estável, depois do manifesto arm64, sem bloquear nada" do
      wf, = workflow("imagem-arm64.yml")
      rpi_job = wf["jobs"]["imagem-rpi"]
      expect(rpi_job["needs"]).to eq("arm64")
      expect(rpi_job["if"]).to include("estavel == 'true'", "feito == 'true'")
      expect(rpi_job["uses"]).to eq("./.github/workflows/imagem-rpi.yml")

      rwf, on = workflow("imagem-rpi.yml")
      expect(on.keys).to contain_exactly("workflow_call", "workflow_dispatch")
      job = rwf["jobs"]["imagem"]
      expect(job["concurrency"]["group"]).to eq("imagem-rpi")
      run = passos(job)
      expect(run).to include('^v[0-9]+\.[0-9]+\.[0-9]+$', "2147483648", "rpi-arm64.img.xz.sha256", "PESADO_BIN", "MA_MEMORIA=10g",
                             "ghcr-manifesto.sh arquiteturas")
    end

    it "publica o JSON do Imager numa URL fixa do downloads, com as 2 últimas estáveis e sem personalização" do
      rwf, = workflow("imagem-rpi.yml")
      job = rwf["jobs"]["imagem"]
      run = passos(job)
      expect(job["env"]["URL_BASE"]).to eq("https://downloads.minhasuite.com/minha-automacao/rpi")
      expect(job["env"]["DIR_VPS"]).to eq("/opt/downloads/minha-automacao/rpi")
      expect(run).to include("rpi-imager.json", '"pi5-64bit", "pi4-64bit"', "$TAG.part", "mv $TAG.part $TAG", "head -n -2", "VPS_SSH_KEY")
      %w[name description icon url extract_size extract_sha256 image_download_size image_download_sha256 release_date devices].each do |campo|
        expect(run).to include("#{campo}:")
      end
      expect(run).not_to include("init_format")
      expect(run).to include('[[ "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]') # nunca beta
    end
  end

  describe "estágio do pi-gen" do
    it "reaproveita os arquivos do mini PC sem cópia divergente; o que muda no Pi vem do imagem.conf" do
      lista = build[/COMPARTILHADOS=\((.*?)\)/m, 1].split
      expect(lista).to include("usr/local/sbin/minha-automacao-primeiro-boot", "usr/local/sbin/minha-automacao-codigo",
                               "usr/lib/systemd/system/minha-automacao-registro.service", "etc/docker/daemon.json",
                               "etc/apt/apt.conf.d/20auto-upgrades", "etc/systemd/journald.conf.d/minha-automacao.conf")
      lista.each { |f| expect(extra.join(f)).to exist }
      nomes = Dir.glob(rpi.join("**/*")).map { |f| File.basename(f) }
      lista.each { |f| expect(nomes).not_to include(File.basename(f)) }
      expect(build).to include("efi/LEIA-ME-MINHA-AUTOMACAO.txt", "install.sh", "etc/minha-automacao/imagem.conf")

      conf = rpi.join("imagem.conf").read
      expect(conf).to include("MA_BOOT_DIR=/boot/firmware", "MA_CRESCER_RAIZ=0", "MA_CONSOLE_SO_COM_TELA=1")
      codigo = extra.join("usr/local/sbin/minha-automacao-codigo").read
      expect(codigo).to include("/etc/minha-automacao/imagem.conf", 'mountpoint -q "$BOOT_DIR"', "tem_teclado_e_tela", "event-kbd", "/sys/class/drm/")
      expect(extra.join("usr/local/sbin/minha-automacao-primeiro-boot").read).to include("MA_CRESCER_RAIZ")
    end

    it "Raspberry Pi OS Lite com Docker do Debian, avahi, hostname minha-automacao e nada que espere teclado" do
      expect(rpi.join("stage-ma/00-ma/00-packages-nr").read.split).to include("docker.io", "docker-cli", "docker-compose", "avahi-daemon", "libnss-mdns")
      expect(build).to include("TARGET_HOSTNAME=minha-automacao", "DISABLE_FIRST_BOOT_USER_RENAME=1", "ENABLE_SSH=0", "ENABLE_CLOUD_INIT=0",
                               "RELEASE=trixie", "/pi-gen/stage2 /trab/stage-ma")
      expect(stage).to include("systemctl mask userconfig.service getty@tty1.service", "cloud-init.disabled",
                               "minha-automacao-primeiro-boot.service minha-automacao-codigo-console.service minha-automacao-registro.service")
      expect(rpi.join("rodar-pigen.sh").read).to include("touch stage2/SKIP_IMAGES")
      expect(rpi.join("Containerfile").read).to match(/PIGEN_COMMIT=\h{40}/)
    end

    it "sem segredo, chave SSH, senha padrão nem usuário com senha; reusa a conferência e o limite de 2 GiB" do
      expect(stage).to include("apt-get purge -y -qq ssh openssh-server", "usermod -p '*' root", %(usermod -p '*' -s /usr/sbin/nologin "${FIRST_USER_NAME}"),
                               "010_pi-nopasswd", "ssl-cert-snakeoil.key")
      expect(stage).not_to match(/authorized_keys|PUBKEY_SSH|chpasswd/)
      expect(build).not_to match(/PUBKEY_SSH_FIRST_USER|PASSWORDLESS_SUDO=1|ENABLE_SSH=1/)
      finalise = rpi.join("export-image/05-finalise/01-run.sh").read
      expect(finalise).to include("mkosi/conferencia-seguranca.sh", "montar-disco.sh")
      expect(build).to include('conferir_limite "$SAIDA/$NOME.img.xz" "$LIMITE"', "MA_LIMITE_PADRAO")
      expect(Rails.root.join("image/build.sh").read).to include("conferir_limite")
    end

    it "as imagens guardadas são as do compose sem profiles, baixadas em arm64 e conferidas" do
      expect(build).to include("imagens_do_compose", "--override-arch arm64", '[ "$arch" = arm64 ] || die')
      expect(build).to include('--entrypoint cat "$APP" /app/docker-compose.local.yml')
      expect(build).not_to include('imagens_do_compose "$RAIZ/docker-compose.local.yml"')
      saida, status = Open3.capture2("bash", "-c", "source image/comum.sh && imagens_do_compose docker-compose.local.yml", chdir: Rails.root.to_s)
      expect(status).to be_success
      expect(saida.split).to eq(%w[docker.io/alexxit/go2rtc:1.9.9 docker.io/library/eclipse-mosquitto:2.0.20 docker.io/library/postgres:18-alpine])
    end

    it "o disco sai sem loop device nem mount (podman sem root), com o layout e o PARTUUID do pi-gen" do
      disco = rpi.join("montar-disco.sh").read
      expect(disco).to include("mke2fs", "-d", "mcopy", "sfdisk", "label-id: 0x$ID", "type=c", "type=83")
      expect(disco).not_to match(/^\s*(losetup|mount)\b/)
      expect(rpi.join("export-image/prerun.sh").read).not_to match(/^\s*(losetup|mount)\b/)
      expect(rpi.join("export-image/04-set-partuuid/00-run.sh").read).to include("PARTUUID=${IMGID}-02", "disk-id")
    end
  end

  describe "conferência de segurança (comum às duas imagens)" do
    let(:raiz) { Pathname(Dir.mktmpdir("rootfs")) }
    let(:script) { Rails.root.join("image/mkosi/conferencia-seguranca.sh").to_s }

    after { FileUtils.rm_rf(raiz) }

    def conferir
      FileUtils.mkdir_p(raiz.join("etc"))
      Open3.capture2e("bash", script, raiz.to_s, raiz.join("relatorio.txt").to_s)
    end

    it "passa com root e o usuário do pi-gen bloqueados; falha com senha ou chave SSH autorizada" do
      FileUtils.mkdir_p(raiz.join("etc"))
      raiz.join("etc/shadow").write("root:*:20000:0:99999:7:::\nma:!*:20000:0:99999:7:::\n")
      _out, st = conferir
      expect(st).to be_success
      expect(raiz.join("relatorio.txt").read).to include("RESULTADO: ok")

      raiz.join("etc/shadow").write("root:*:20000:0:99999:7:::\nma:$6$abc$def:20000:0:99999:7:::\n")
      _out, st = conferir
      expect(st).not_to be_success

      raiz.join("etc/shadow").write("root:*:20000:0:99999:7:::\n")
      FileUtils.mkdir_p(raiz.join("home/ma/.ssh"))
      raiz.join("home/ma/.ssh/authorized_keys").write("ssh-ed25519 AAAA teste\n")
      out, st = conferir
      expect(st).not_to be_success
      expect(out).to include("authorized_keys")
    end
  end
end
