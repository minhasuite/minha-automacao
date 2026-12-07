require "rails_helper"
require "yaml"

# Imagem pronta do mini PC (issues#156, image/, docs/instalacao.md "Imagem pronta para mini PC"): o contrato entre
# as units do primeiro boot, o registro por código (rake integrador:registrar) e a CI. O build e o boot de verdade
# são do image/build.sh e do image/testar-vm.sh (pesados, fora do rspec).
RSpec.describe "Imagem pronta (image/)" do
  let(:raiz) { Rails.root.join("image/mkosi") }
  let(:extra) { raiz.join("mkosi.extra") }
  let(:unit) { ->(nome) { extra.join("usr/lib/systemd/system/#{nome}.service").read } }
  let(:codigo) { extra.join("usr/local/sbin/minha-automacao-codigo").read }

  it "o primeiro boot só roda sem o .env e instala na versão da imagem, com as imagens Docker guardadas" do
    expect(unit.call("minha-automacao-primeiro-boot")).to include("ConditionPathExists=!/opt/minha-automacao/.env", "Restart=on-failure")
    script = extra.join("usr/local/sbin/minha-automacao-primeiro-boot").read
    expect(script).to include("docker load", "growpart", "resize2fs", 'MA_TAG="$TAG" /usr/local/sbin/minha-automacao-install')
    expect(Rails.root.join("image/build.sh").read).to include("docker-compose.local.yml", "save -o", "minha-automacao-install")
  end

  it "o registro usa a rake da parte 1, com o código pelo ambiente, e só apaga o código no aceite ou na recusa" do
    expect(unit.call("minha-automacao-registro")).to include("Restart=on-failure", "StartLimitIntervalSec=0", "After=network-online.target")
    expect(codigo).to include("exec -T -e MA_CODIGO -e MA_CENTRAL web bin/rails integrador:registrar", "minha-automacao-codigo.txt")
    expect(codigo).not_to match(/set -x|echo "\$CODIGO"|say "\$CODIGO"/)
    # 75 = tentar de novo (Integrator::Error#retryable?), sem apagar o código.
    trecho = codigo[/^    75\)\n(.*?);;/m, 1]
    expect(trecho).to include("return 1")
    expect(trecho).not_to include("apagar_codigo")
    expect(Rails.root.join("lib/tasks/integrador.rake").read).to include("exit(e.retryable? ? 75 : 1)")
  end

  it "o console pergunta por 120 s sem segurar a instalação" do
    console = unit.call("minha-automacao-codigo-console")
    expect(console).to include("TTYPath=/dev/tty1", "StandardInput=tty")
    expect(console).not_to include("Before=minha-automacao-primeiro-boot")
    expect(codigo).to include("TEMPO_CONSOLE=${MA_TEMPO_CONSOLE:-120}", 'read -r -t "$resto"')
  end

  it "sem senha, sem SSH e sem segredo na imagem" do
    conf = raiz.join("mkosi.conf").read
    expect(conf).not_to match(/^(RootPassword|SSH|Ssh)/)
    expect(conf).not_to include("openssh")
    expect(raiz.join("mkosi.postinst.chroot").read).to include("passwd -l root", "systemctl mask systemd-firstboot.service")
    expect(raiz.join("mkosi.finalize").read).to include("conferencia-seguranca.sh", "$BUILDROOT")
    expect(raiz.join("conferencia-seguranca.sh").read).to include("SECRET_KEY_BASE=", "INTEGRATOR_TOKEN=", "gh[pousr]_", "PRIVATE KEY", "exit \"$falha\"")
    expect(Dir.glob(extra.join("**/*")).map { |f| File.basename(f) }).not_to include(".env")
  end

  it "a CI gera a imagem só em estável vX.Y.Z, depois do build, e anexa .img.xz e .sha256 à release" do
    ci = YAML.load_file(Rails.root.join(".github/workflows/ci-cd.yml"))
    job = ci["jobs"]["imagem-sistema"]
    expect(job["needs"]).to eq("build")
    expect(job["if"]).to include("github.ref_type == 'tag'", "!contains(github.ref_name, '-')", "pull_request")
    expect(job["uses"]).to eq("./.github/workflows/imagem-sistema.yml")

    wf = YAML.load_file(Rails.root.join(".github/workflows/imagem-sistema.yml"))
    on = wf["on"] || wf[true]
    expect(on.keys).to contain_exactly("workflow_call", "workflow_dispatch")
    passos = wf["jobs"]["imagem"]["steps"].map { |s| s["run"].to_s }.join("\n")
    expect(wf["jobs"]["imagem"]["concurrency"]["group"]).to eq("imagem-sistema")
    expect(passos).to include('^v[0-9]+\.[0-9]+\.[0-9]+$', "2147483648", "x86_64.img.xz.sha256", "PESADO_BIN", "MA_MEMORIA=10g")
  end
end
