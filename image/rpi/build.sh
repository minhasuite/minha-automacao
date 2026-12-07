#!/usr/bin/env bash
# Gera a imagem pronta do Minha Automação para Raspberry Pi 4 e Pi 5 (arm64; issues#164): um .img.xz para gravar no
# SSD (ou cartão) pelo Raspberry Pi Imager, balenaEtcher ou dd, com o Raspberry Pi OS Lite 64 bits (pi-gen), Docker
# + Compose do Debian, avahi (minha-automacao.local), as imagens arm64 do compose da versão já dentro e o MESMO
# primeiro boot da imagem do mini PC (image/mkosi/mkosi.extra; docs/instalacao.md, "Raspberry Pi").
#
#   image/rpi/build.sh v1.2.3          # → image/out/minha-automacao-v1.2.3-rpi-arm64.img.xz, .sha256 e .os.json
#   MA_SAIDA=/tmp/x image/rpi/build.sh v1.2.3
#
# Pré-requisitos do host (confere antes e para com a instrução): binfmt do qemu-aarch64 com a flag F (Fedora: sudo
# dnf install qemu-user-static-aarch64) e container --privileged (chroot e mounts do pi-gen). Loop device NÃO: o
# disco sai do image/rpi/montar-disco.sh. A imagem do app vem do registro (MA_IMAGE:<tag>, padrão
# ghcr.io/minhasuite/minha-automacao) já com o arm64 no manifesto (imagem-arm64.yml); as outras do compose
# (serviços sem `profiles:`) também, sempre em linux/arm64 e sem mexer nas imagens da máquina (skopeo direto para o
# arquivo). O build falha se alguma guardada não for arm64. Pesado: no Fedora da suíte, pelo minha-infra/bin/pesado.
#
# Variáveis: MA_IMAGE, MA_SAIDA (padrão image/out), MA_MEMORIA (teto do container, 10g), MA_LIMITE_BYTES (padrão
# 2 GiB = anexo de release do GitHub), MA_AUTHFILE (login do registro para o skopeo; padrão o do podman),
# CONTAINER (podman ou docker; padrão podman).
set -euo pipefail

TAG="${1:-}"
[[ "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || { echo "uso: $0 vX.Y.Z (a versão da imagem do app)" >&2; exit 2; }

AQUI=$(cd "$(dirname "$0")" && pwd)
IMAGE_DIR=$(cd "$AQUI/.." && pwd)
RAIZ=$(cd "$IMAGE_DIR/.." && pwd)
# shellcheck source=image/comum.sh
source "$IMAGE_DIR/comum.sh"
REPO="${MA_IMAGE:-ghcr.io/minhasuite/minha-automacao}"
APP="$REPO:$TAG"
SAIDA="${MA_SAIDA:-$IMAGE_DIR/out}"
MEMORIA="${MA_MEMORIA:-10g}"
LIMITE="${MA_LIMITE_BYTES:-$MA_LIMITE_PADRAO}"
C="${CONTAINER:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}"
NOME="minha-automacao-$TAG-rpi-arm64"
SKOPEO=quay.io/skopeo/stable:v1.20.0
EXTRA="$IMAGE_DIR/mkosi/mkosi.extra"
# Os arquivos da imagem do mini PC que vão iguais para o Pi (sem cópia divergente; o que muda vem do imagem.conf).
COMPARTILHADOS=(
  usr/local/sbin/minha-automacao-primeiro-boot
  usr/local/sbin/minha-automacao-codigo
  usr/lib/systemd/system/minha-automacao-primeiro-boot.service
  usr/lib/systemd/system/minha-automacao-registro.service
  usr/lib/systemd/system/minha-automacao-codigo-console.service
  etc/docker/daemon.json
  etc/systemd/journald.conf.d/minha-automacao.conf
  etc/apt/apt.conf.d/20auto-upgrades
  etc/apt/apt.conf.d/52minha-automacao-upgrades
)

say() { printf '\n\033[1;35m==>\033[0m %s\n' "$*"; }
die() { printf '\n\033[1;31mErro:\033[0m %s\n' "$*" >&2; exit 1; }

say "Pré-requisitos do host"
if ! out=$("$C" run --rm --platform linux/arm64 docker.io/arm64v8/alpine:3.20 uname -m 2>&1) || [ "$(printf '%s' "$out" | tail -n1)" != aarch64 ]; then
  die "este host não executa binário aarch64 (binfmt do qemu-aarch64 ausente ou sem a flag F): $(printf '%s' "$out" | grep -v '^[[:space:]]*$' | tail -n2 | tr '\n' ' ')
  Fedora, uma vez, com sudo: sudo dnf install -y qemu-user-static-aarch64 && sudo systemctl restart systemd-binfmt
  Confira: cat /proc/sys/fs/binfmt_misc/qemu-aarch64 (enabled, flags com F). Skill runner-ci, 'Emulação arm64'."
fi
echo "  aarch64 por emulação: ok"
if ! "$C" run --rm --privileged docker.io/library/debian:trixie sh -c 'mkdir -p /t && mount -t tmpfs t /t && umount /t' >/dev/null 2>&1; then
  die "o container --privileged não consegue montar (o pi-gen monta proc/dev/sys no chroot).
  Rode com podman (sem root serve) ou docker com permissão de --privileged; skill runner-ci, 'Emulação arm64'."
fi
echo "  container privilegiado (chroot e mounts do pi-gen): ok"
echo "  loop device: não precisa (o disco sai do montar-disco.sh)"

mkdir -p "$SAIDA"
TRAB=$(mktemp -d "${TMPDIR:-/var/tmp}/ma-rpi.XXXXXX")
trap 'rm -rf "$TRAB"' EXIT
STAGE="$TRAB/stage-ma"
R="$STAGE/files/raiz"
cp -a "$AQUI/stage-ma" "$STAGE"
mkdir -p "$R/var/lib/minha-automacao/imagens" "$R/usr/lib/minha-automacao" "$R/usr/local/sbin" "$R/etc/minha-automacao" \
  "$R/boot/firmware" "$TRAB/out"

say "Imagens arm64 (app $APP e os serviços sem profiles do compose)"
# O compose vem de dentro da imagem do app (como no image/build.sh), não do checkout: build local de uma tag antiga
# a partir do master leva as auxiliares daquela versão.
# A credencial vale já aqui: na CI só existe o MA_AUTHFILE (sem podman login) e o GHCR é privado. O podman lê o
# REGISTRY_AUTH_FILE no pull; o docker usa o próprio login.
AUTHFILE="${MA_AUTHFILE:-${REGISTRY_AUTH_FILE:-${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/containers/auth.json}}"
auth=() regauth=()
[ -r "$AUTHFILE" ] && { auth=(-v "$AUTHFILE:/auth.json:ro,z"); regauth=(REGISTRY_AUTH_FILE="$AUTHFILE"); }
env "${regauth[@]}" "$C" run --rm --entrypoint cat "$APP" /app/docker-compose.local.yml > "$TRAB/compose.yml" \
  || die "não deu para ler o docker-compose.local.yml de $APP (sem o compose na imagem ou sem acesso ao GHCR: podman login ghcr.io ou MA_AUTHFILE)."
mapfile -t outras < <(imagens_do_compose "$TRAB/compose.yml")
imagens=("$APP" "${outras[@]}")
n=0
for i in "${imagens[@]}"; do
  n=$((n + 1))
  arq=$(printf '%02d-%s.tar' "$n" "$(echo "${i##*/}" | tr ':@' '__')")
  creds=()
  [ "${#auth[@]}" -gt 0 ] && creds=(--src-authfile /auth.json)
  "$C" run --rm "${auth[@]}" -v "$R/var/lib/minha-automacao/imagens:/out:z" "$SKOPEO" copy -q \
    --override-os linux --override-arch arm64 "${creds[@]}" "docker://$i" "docker-archive:/out/$arq:$i" \
    || die "não deu para baixar $i em linux/arm64 (o GHCR é privado: podman login ghcr.io antes, como a CI faz)."
  cfg=$(tar -xOf "$R/var/lib/minha-automacao/imagens/$arq" manifest.json | jq -r '.[0].Config')
  arch=$(tar -xOf "$R/var/lib/minha-automacao/imagens/$arq" "$cfg" | jq -r '.architecture')
  [ "$arch" = arm64 ] || die "$i não tem imagem arm64 (veio Architecture=$arch). Tire do compose ou troque por uma com arm64 antes de gerar a imagem do Pi."
  echo "  $i  $arq  (arm64)"
  echo "$i  $arq" >> "$R/usr/lib/minha-automacao/imagens.txt"
done
app_tar="$R/var/lib/minha-automacao/imagens/$(sed -n '1s/.*  //p' "$R/usr/lib/minha-automacao/imagens.txt")"
got=$(tar -xOf "$app_tar" "$(tar -xOf "$app_tar" manifest.json | jq -r '.[0].Config')" | jq -r '.config.Env[]? | select(startswith("RELEASE_TAG=")) | ltrimstr("RELEASE_TAG=")')
[ "$got" = "$TAG" ] || echo "Aviso: a imagem $APP (arm64) diz RELEASE_TAG='$got' (esperado $TAG)."
du -sh "$R/var/lib/minha-automacao/imagens" | sed 's/^/  imagens guardadas: /'

say "Arquivos do primeiro boot (os mesmos da imagem do mini PC)"
for f in "${COMPARTILHADOS[@]}"; do
  [ -f "$EXTRA/$f" ] || die "falta $EXTRA/$f"
  mkdir -p "$(dirname "$R/$f")"
  cp -p "$EXTRA/$f" "$R/$f"
done
cp -p "$EXTRA/efi/LEIA-ME-MINHA-AUTOMACAO.txt" "$R/boot/firmware/"
install -m 644 "$AQUI/imagem.conf" "$R/etc/minha-automacao/imagem.conf"
install -m 755 "$RAIZ/install.sh" "$R/usr/local/sbin/minha-automacao-install"
echo "$TAG" > "$R/usr/lib/minha-automacao/versao"

# Senha descartável: o pi-gen exige uma para não abrir o assistente de usuário no primeiro boot; o estágio do MA
# troca por '*' (sem hash) e a conferência de segurança falha se sobrar senha.
umask 077
cat > "$TRAB/config" <<CONF
IMG_NAME="$NOME"
IMG_FILENAME="$NOME"
RELEASE=trixie
TARGET_HOSTNAME=minha-automacao
FIRST_USER_NAME=ma
FIRST_USER_PASS="$(head -c 32 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 32)"
DISABLE_FIRST_BOOT_USER_RENAME=1
ENABLE_SSH=0
ENABLE_CLOUD_INIT=0
LOCALE_DEFAULT=pt_BR.UTF-8
KEYBOARD_KEYMAP=br
KEYBOARD_LAYOUT="Portuguese (Brazil)"
TIMEZONE_DEFAULT=America/Sao_Paulo
STAGE_LIST="/pi-gen/stage0 /pi-gen/stage1 /pi-gen/stage2 /trab/stage-ma"
EXPORT_CONFIG_DIR=/trab/export-image
WORK_DIR=/pi-gen/work
DEPLOY_DIR=/trab/out
COMPRESSION_LEVEL=6
export MA_IMAGE_DIR=/ma
CONF
umask 022

say "Ferramentas do build (pi-gen)"
BUILDER="localhost/minha-automacao-pigen:$(sha256sum "$AQUI/Containerfile" | cut -c1-12)"
"$C" image inspect "$BUILDER" >/dev/null 2>&1 || "$C" build --memory="$MEMORIA" -q -t "$BUILDER" -f "$AQUI/Containerfile" "$AQUI" >/dev/null

say "Gerando o disco (pi-gen: stage0–2 + stage-ma, por emulação; demora)"
"$C" run --rm --privileged --memory="$MEMORIA" --memory-swap="$MEMORIA" \
  -v "$IMAGE_DIR:/ma:ro,z" -v "$TRAB:/trab:z" "$BUILDER" bash /ma/rpi/rodar-pigen.sh

for f in "$NOME.img.xz" "$NOME.img.xz.sha256" "$NOME.os.json"; do
  [ -s "$TRAB/out/$f" ] || die "o pi-gen não gerou $f (veja a saída acima)."
  mv -f "$TRAB/out/$f" "$SAIDA/$f"
done
cp -f "$TRAB/out/conferencia-seguranca.txt" "$SAIDA/$NOME-conferencia-seguranca.txt" 2>/dev/null || true

tam=$(stat -c %s "$SAIDA/$NOME.img.xz")
say "Pronto: $SAIDA/$NOME.img.xz ($((tam / 1048576)) MiB)"
cat "$SAIDA/$NOME.img.xz.sha256"
conferir_limite "$SAIDA/$NOME.img.xz" "$LIMITE"
