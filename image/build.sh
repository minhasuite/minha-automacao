#!/usr/bin/env bash
# Gera a imagem pronta do Minha Automação para mini PC (x86_64, UEFI): um .img.xz para gravar no SSD
# (balenaEtcher/dd), com Debian mínimo, Docker + Compose, as imagens do compose da versão já dentro e o primeiro
# boot que instala sozinho e registra na central do integrador pelo código (docs/instalacao.md, "Imagem pronta";
# issues#156).
#
#   image/build.sh v1.2.3                 # → image/out/minha-automacao-v1.2.3-x86_64.img.xz e .sha256
#   MA_SAIDA=/tmp/x image/build.sh v1.2.3
#
# Precisa de podman (ou docker) e de rede (pacotes do Debian). A imagem do app (MA_IMAGE:<tag>, padrão
# ghcr.io/minhasuite/minha-automacao) é usada se já estiver na máquina; senão vem do registro (o GHCR é privado:
# `docker login ghcr.io` antes, como a CI faz). As outras imagens do compose (serviços sem `profiles:`) também.
# O mkosi roda num container (image/Containerfile) com teto de memória: no Fedora da suíte, chame pelo
# minha-infra/bin/pesado. Nada fica rodando no fim.
#
# Variáveis: MA_IMAGE (repositório da imagem do app), MA_SAIDA (pasta do resultado, padrão image/out),
# MA_CACHE (cache dos pacotes, padrão ~/.cache/minha-automacao-imagem), MA_MEMORIA (teto do container, 10g),
# MA_LIMITE_BYTES (tamanho máximo do .img.xz, padrão 2 GiB = limite de anexo de release do GitHub),
# CONTAINER (podman ou docker; padrão: podman se existir).
set -euo pipefail

TAG="${1:-}"
[[ "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || { echo "uso: $0 vX.Y.Z (a versão da imagem do app)" >&2; exit 2; }

AQUI=$(cd "$(dirname "$0")" && pwd)
RAIZ=$(cd "$AQUI/.." && pwd)
REPO="${MA_IMAGE:-ghcr.io/minhasuite/minha-automacao}"
APP="$REPO:$TAG"
SAIDA="${MA_SAIDA:-$AQUI/out}"
CACHE="${MA_CACHE:-$HOME/.cache/minha-automacao-imagem}"
MEMORIA="${MA_MEMORIA:-10g}"
LIMITE="${MA_LIMITE_BYTES:-2147483648}"
C="${CONTAINER:-$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)}"
NOME="minha-automacao-$TAG-x86_64.img.xz"

say() { printf '\n\033[1;35m==>\033[0m %s\n' "$*"; }
die() { printf '\n\033[1;31mErro:\033[0m %s\n' "$*" >&2; exit 1; }

mkdir -p "$SAIDA" "$CACHE"
TRAB=$(mktemp -d "${TMPDIR:-/var/tmp}/ma-imagem.XXXXXX")
limpar() {
  # O mkosi cria arquivos com outros donos dentro do container (podman sem root): apaga pelo mesmo namespace.
  if [ "$C" = podman ]; then podman unshare rm -rf "$TRAB" 2>/dev/null || true; fi
  rm -rf "$TRAB" 2>/dev/null || true
}
trap limpar EXIT

# Nome completo (o podman pede; o docker load na máquina entende os dois).
qualificar() {
  local r="$1" primeiro="${1%%/*}"
  if [[ "$r" != */* ]]; then echo "docker.io/library/$r"
  elif [[ "$primeiro" != *.* && "$primeiro" != *:* && "$primeiro" != localhost ]]; then echo "docker.io/$r"
  else echo "$r"; fi
}

garantir() { "$C" image inspect "$1" >/dev/null 2>&1 || "$C" pull -q "$1" >/dev/null || die "não deu para obter a imagem $1."; }

say "Imagem do app $APP"
garantir "$APP"
got=$("$C" run --rm --entrypoint printenv "$APP" RELEASE_TAG 2>/dev/null || true)
[ "$got" = "$TAG" ] || echo "Aviso: a imagem $APP diz RELEASE_TAG='$got' (esperado $TAG)."

say "Imagens do compose (serviços sem profiles)"
"$C" run --rm --entrypoint cat "$APP" /app/docker-compose.local.yml > "$TRAB/compose.yml" || die "$APP não tem o docker-compose.local.yml."
mapfile -t outras < <(awk '
  function fecha() { if (svc != "" && img != "" && !perfil) print img; svc = ""; img = ""; perfil = 0 }
  /^services:/ { dentro = 1; next }
  dentro && /^[^ #]/ { fecha(); dentro = 0 }
  dentro && /^  [A-Za-z0-9_.-]+:[[:space:]]*$/ { fecha(); svc = $1; next }
  dentro && /^    image:/ { img = $2 }
  dentro && /^    profiles:/ { perfil = 1 }
  END { fecha() }' "$TRAB/compose.yml" | grep -v '^\${IMAGE' | sort -u)
imagens=("$APP")
for i in "${outras[@]}"; do imagens+=("$(qualificar "$i")"); done
printf '  %s\n' "${imagens[@]}"

EXTRA="$TRAB/extra"
mkdir -p "$EXTRA/var/lib/minha-automacao/imagens" "$EXTRA/usr/lib/minha-automacao" "$EXTRA/usr/local/sbin"
n=0
for i in "${imagens[@]}"; do
  garantir "$i"
  n=$((n + 1))
  arq=$(printf '%02d-%s.tar' "$n" "$(echo "${i##*/}" | tr ':@' '__')")
  "$C" save -o "$EXTRA/var/lib/minha-automacao/imagens/$arq" "$i" >/dev/null
  echo "$i  $arq" >> "$EXTRA/usr/lib/minha-automacao/imagens.txt"
done
echo "$TAG" > "$EXTRA/usr/lib/minha-automacao/versao"
install -m 755 "$RAIZ/install.sh" "$EXTRA/usr/local/sbin/minha-automacao-install"
du -sh "$EXTRA/var/lib/minha-automacao/imagens" | sed 's/^/  imagens guardadas: /'

say "Ferramentas do build (mkosi)"
BUILDER="localhost/minha-automacao-mkosi:$(sha256sum "$AQUI/Containerfile" | cut -c1-12)"
"$C" image inspect "$BUILDER" >/dev/null 2>&1 || "$C" build --memory="$MEMORIA" -q -t "$BUILDER" -f "$AQUI/Containerfile" "$AQUI" >/dev/null

say "Gerando o disco (mkosi)"
mkdir -p "$TRAB/out" "$TRAB/ws"
"$C" run --rm --privileged --memory="$MEMORIA" --memory-swap="$MEMORIA" \
  -v "$AQUI/mkosi:/src:ro,z" -v "$TRAB:/trab:z" -v "$CACHE:/cache:z" \
  "$BUILDER" mkosi -C /src --force --extra-tree=/trab/extra --output-dir=/trab/out --workspace-dir=/trab/ws \
    --cache-dir=/cache --package-cache-dir=/cache/pacotes --environment="MA_TAG=$TAG" build

bruto=$(find "$TRAB/out" -maxdepth 1 -name 'minha-automacao*.raw.xz' -print -quit)
[ -n "$bruto" ] || die "o mkosi não gerou o .raw.xz (veja a saída acima)."
mv -f "$bruto" "$SAIDA/$NOME"
cp -f "$TRAB/out/conferencia-seguranca.txt" "$SAIDA/minha-automacao-$TAG-conferencia-seguranca.txt" 2>/dev/null || true
(cd "$SAIDA" && sha256sum "$NOME" > "$NOME.sha256")

tam=$(stat -c %s "$SAIDA/$NOME")
say "Pronto: $SAIDA/$NOME ($((tam / 1048576)) MiB)"
cat "$SAIDA/$NOME.sha256"
if [ "$tam" -gt "$LIMITE" ]; then
  die "$NOME tem $((tam / 1048576)) MiB e passa do limite de $((LIMITE / 1048576)) MiB (anexo de release do GitHub: 2 GiB). Diminua as imagens guardadas antes de publicar."
fi
