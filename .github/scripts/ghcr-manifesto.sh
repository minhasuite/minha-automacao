#!/usr/bin/env bash
# Manifesto multi-arquitetura da imagem do MA direto pela API do registro (issues#164), sem rebuild e sem o
# `podman manifest push --all` (que pode reescrever o manifesto do amd64 e mudar o digest dele).
#
#   ghcr-manifesto.sh digest <tag> <amd64|arm64>        digest da arquitetura (entrada da lista ou a imagem única);
#                                                       nada se a tag não existe ou não tem essa arquitetura
#   ghcr-manifesto.sh env <tag> <VAR>                   valor de VAR no config da imagem amd64 (ex.: RELEASE_TAG)
#   ghcr-manifesto.sh arquiteturas <tag>                arquiteturas linux da tag, uma por linha
#   ghcr-manifesto.sh juntar <dig-amd64> <dig-arm64> <tag>...
#                                                       grava a lista (amd64 + arm64) em cada tag; uma tag que já
#                                                       aponta para outro amd64 (build mais novo) fica como está
#
# Ambiente: NAME (padrão minhasuite/minha-automacao), REGISTRY (ghcr.io), REGISTRY_SCHEME (https),
# REGISTRY_USER + REGISTRY_TOKEN (o GITHUB_TOKEN na CI; sem token = registro sem login, ex. o de teste local),
# REGISTRY_SCOPE (pull,push; só leitura: pull).
set -euo pipefail

NAME=${NAME:-minhasuite/minha-automacao}
REGISTRY=${REGISTRY:-ghcr.io}
SCHEME=${REGISTRY_SCHEME:-https}
BASE="$SCHEME://$REGISTRY/v2/$NAME"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

MT_OCI_INDEX=application/vnd.oci.image.index.v1+json
MT_DOCKER_LIST=application/vnd.docker.distribution.manifest.list.v2+json
MT_OCI=application/vnd.oci.image.manifest.v1+json
MT_DOCKER=application/vnd.docker.distribution.manifest.v2+json
ACCEPT="$MT_OCI_INDEX, $MT_DOCKER_LIST, $MT_OCI, $MT_DOCKER"

die() { echo "ghcr-manifesto: $*" >&2; exit 1; }

AUTH=()
token() {
  [ -n "${REGISTRY_TOKEN:-}" ] || return 0
  local t
  t=$(curl -fsS -u "${REGISTRY_USER:-x}:$REGISTRY_TOKEN" \
        "$SCHEME://$REGISTRY/token?service=$REGISTRY&scope=repository:$NAME:${REGISTRY_SCOPE:-pull,push}" | jq -r '.token // empty') \
    || die "não deu para pegar o token do registro $REGISTRY."
  [ -n "$t" ] || die "o registro $REGISTRY não devolveu token."
  AUTH=(-H "Authorization: Bearer $t")
}

# manifesto <ref> → corpo em $TMP/m.json; código HTTP no stdout.
manifesto() {
  curl -sS "${AUTH[@]}" -H "Accept: $ACCEPT" -o "$TMP/m.json" -w '%{http_code}' "$BASE/manifests/$1"
}

digest_do_corpo() { echo "sha256:$(sha256sum "$TMP/m.json" | cut -d' ' -f1)"; }
tipo_do_corpo() { jq -r '.mediaType // empty' "$TMP/m.json"; }
e_lista() { case "$(tipo_do_corpo)" in "$MT_OCI_INDEX"|"$MT_DOCKER_LIST") return 0 ;; esac; jq -e '.manifests' "$TMP/m.json" >/dev/null 2>&1; }

# digest <ref> <arch>: imagem única (só conta se for da arquitetura) ou entrada da lista.
digest() {
  local ref="$1" arch="$2" code d cfg
  code=$(manifesto "$ref")
  [ "$code" = 200 ] || { [ "$code" = 404 ] && return 0; die "GET manifests/$ref respondeu $code."; }
  if e_lista; then
    jq -r --arg a "$arch" '[.manifests[] | select(.platform.os == "linux" and .platform.architecture == $a)][0].digest // empty' "$TMP/m.json"
    return 0
  fi
  d=$(digest_do_corpo)
  cfg=$(jq -r '.config.digest' "$TMP/m.json")
  [ "$(blob "$cfg" | jq -r '.architecture')" = "$arch" ] && echo "$d"
  return 0
}

blob() { curl -fsSL "${AUTH[@]}" "$BASE/blobs/$1" || die "GET blobs/$1 falhou."; }

env_da_imagem() {
  local ref="$1" var="$2" d
  d=$(digest "$ref" amd64)
  [ -n "$d" ] || die "$NAME:$ref não tem imagem amd64."
  [ "$(manifesto "$d")" = 200 ] || die "GET manifests/$d falhou."
  blob "$(jq -r '.config.digest' "$TMP/m.json")" | jq -r --arg v "$var=" '.config.Env[]? | select(startswith($v)) | ltrimstr($v)'
}

arquiteturas() {
  local code
  code=$(manifesto "$1")
  [ "$code" = 200 ] || { [ "$code" = 404 ] && return 0; die "GET manifests/$1 respondeu $code."; }
  if e_lista; then
    jq -r '.manifests[] | select(.platform.os == "linux") | .platform.architecture' "$TMP/m.json" | sort -u
  else
    blob "$(jq -r '.config.digest' "$TMP/m.json")" | jq -r '.architecture'
  fi
}

# descritor <digest> <arch> [variant] → JSON do descritor (mediaType, digest, size, platform).
descritor() {
  local d="$1" arch="$2" variant="${3:-}" code tipo
  code=$(manifesto "$d")
  [ "$code" = 200 ] || die "o manifesto $d não está em $NAME ($code)."
  [ "$(digest_do_corpo)" = "$d" ] || die "o registro devolveu outro conteúdo para $d."
  tipo=$(tipo_do_corpo); tipo=${tipo:-$MT_DOCKER}
  case "$tipo" in "$MT_OCI"|"$MT_DOCKER") ;; *) die "$d não é a imagem de uma arquitetura só ($tipo)." ;; esac
  jq -n --arg t "$tipo" --arg d "$d" --argjson s "$(stat -c %s "$TMP/m.json")" --arg a "$arch" --arg v "$variant" \
    '{mediaType: $t, digest: $d, size: $s, platform: ({architecture: $a, os: "linux"} + (if $v == "" then {} else {variant: $v} end))}'
}

juntar() {
  local amd="$1" arm="$2"; shift 2
  [ $# -gt 0 ] || die "juntar: falta a tag."
  [[ "$amd" == sha256:* && "$arm" == sha256:* ]] || die "juntar: digest inválido (amd64 '$amd', arm64 '$arm')."
  local da db tipo atual t tentativa code
  da=$(descritor "$amd" amd64)
  db=$(descritor "$arm" arm64 v8)
  # Lista do Docker quando as duas são do Docker; senão índice OCI (aceita filhos dos dois tipos).
  if [ "$(jq -r .mediaType <<<"$da")" = "$MT_DOCKER" ] && [ "$(jq -r .mediaType <<<"$db")" = "$MT_DOCKER" ]; then
    tipo=$MT_DOCKER_LIST
  else
    tipo=$MT_OCI_INDEX
  fi
  jq -n --arg t "$tipo" --argjson a "$da" --argjson b "$db" '{schemaVersion: 2, mediaType: $t, manifests: [$a, $b]}' > "$TMP/lista.json"
  for t in "$@"; do
    atual=$(digest "$t" amd64)
    if [ -n "$atual" ] && [ "$atual" != "$amd" ]; then
      echo "::notice::$NAME:$t já aponta para outro amd64 ($atual, de um build mais novo); fica como está."
      continue
    fi
    for tentativa in 1 2 3; do
      code=$(curl -sS "${AUTH[@]}" -X PUT -H "Content-Type: $tipo" --data-binary "@$TMP/lista.json" \
               -o "$TMP/put.txt" -w '%{http_code}' "$BASE/manifests/$t" || echo 000)
      case "$code" in 200|201) break ;; esac
      echo "PUT manifests/$t respondeu $code ($(head -c 300 "$TMP/put.txt" 2>/dev/null)); tentativa $tentativa de 3." >&2
      [ "$tentativa" = 3 ] && die "não deu para gravar $NAME:$t."
      sleep $((tentativa * 20))
    done
    echo "$NAME:$t → amd64 $amd + arm64 $arm"
  done
}

token
case "${1:-}" in
  digest) digest "${2:?tag}" "${3:?arquitetura}" ;;
  env) env_da_imagem "${2:?tag}" "${3:?variável}" ;;
  arquiteturas) arquiteturas "${2:?tag}" ;;
  juntar) shift; juntar "$@" ;;
  *) echo "uso: $0 digest|env|arquiteturas|juntar ..." >&2; exit 2 ;;
esac
