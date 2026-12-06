#!/usr/bin/env bash
# Memória e CPU por serviço do servidor local (docker-compose.local.yml) num perfil do instalador
# (docs/desempenho.md, "Perfis"):
#
#   script/perf/perfis.sh <leve|padrao> [imagem] [minutos de espera]
#   DOCKER=podman script/perf/perfis.sh leve ghcr.io/minhasuite/minha-automacao:v1.2.0
#
# Sobe um projeto à parte (ma-perfil-<perfil>) com um .env de teste gravado pelo próprio install.sh
# (perfil_aplicar), só db, web, worker, mosquitto, go2rtc e supervisor, sem porta no host além da web
# (127.0.0.1, porta livre). Espera o /up, abre a tela de entrada 20 vezes, espera os minutos pedidos
# (padrão 3) e tira 6 amostras de `stats` com 20 s entre elas; imprime a média de cada serviço.
# Derruba tudo e apaga os volumes no fim. Na máquina de desenvolvimento, passe pelo minha-infra/bin/pesado.
set -euo pipefail
PERFIL=${1:?uso: perfis.sh <leve|padrao> [imagem] [minutos]}
IMAGE=${2:-ghcr.io/minhasuite/minha-automacao:latest}
ESPERA=${3:-3}
DOCKER=${DOCKER:-docker}
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
WORK=$(mktemp -d)
PROJ="ma-perfil-$PERFIL"
SERVICOS="db web worker mosquitto go2rtc supervisor"
PORTA=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')

compose() { "$DOCKER" compose -p "$PROJ" --project-directory "$WORK" -f "$WORK/docker-compose.yml" -f "$WORK/medir.yml" "$@"; }
limpar() { compose down -v --remove-orphans >/dev/null 2>&1 || true; rm -rf "$WORK"; }
trap limpar EXIT

cp "$ROOT/docker-compose.local.yml" "$WORK/docker-compose.yml"
mkdir -p "$WORK/backups" "$WORK/secrets"
cat > "$WORK/medir.yml" <<YML
services:
  web:
    ports: !override ["127.0.0.1:$PORTA:3000"]
  mosquitto:
    ports: !reset []
  go2rtc:
    ports: !reset []
YML
{
  for k in SECRET_KEY_BASE AR_ENCRYPTION_PRIMARY_KEY AR_ENCRYPTION_DETERMINISTIC_KEY AR_ENCRYPTION_KEY_DERIVATION_SALT; do
    echo "$k=$(openssl rand -hex 32)"
  done
  echo "DB_PASSWORD=$(openssl rand -hex 12)"; echo "MQTT_PASSWORD=$(openssl rand -hex 12)"
  echo "SUPERVISOR_TOKEN=$(openssl rand -hex 16)"; echo "APP_HOST=127.0.0.1"; echo "IMAGE=$IMAGE"
} > "$WORK/.env"
# shellcheck source=/dev/null
bash -c 'source "$1"; perfil_aplicar "$2" "$3"' _ "$ROOT/install.sh" "$PERFIL" "$WORK/.env"

# shellcheck disable=SC2086
compose up -d $SERVICOS >/dev/null
for _ in $(seq 1 60); do curl -fsS -o /dev/null "http://127.0.0.1:$PORTA/up" && break; sleep 5; done
curl -fsS -o /dev/null "http://127.0.0.1:$PORTA/up" || { compose logs --tail 40 web; exit 1; }
for _ in $(seq 1 20); do curl -s -o /dev/null "http://127.0.0.1:$PORTA/" || true; done
sleep $((ESPERA * 60))

for _ in $(seq 1 6); do
  "$DOCKER" stats --no-stream --format '{{.Name}};{{.MemUsage}};{{.CPUPerc}}' | grep "^$PROJ[-_]" || true
  sleep 20
done > "$WORK/amostras"

echo "Perfil $PERFIL · imagem $IMAGE · $(date '+%d/%m/%Y %H:%M') · $(hostname) · $(nproc) núcleos"
awk -F';' -v proj="$PROJ" '
  function mib(v,  n, u, f) { n = v + 0; u = v; gsub(/[0-9. ]/, "", u)
    f = (u ~ /i/) ? 1024 : 1000 # MiB (docker) ou MB (podman)
    if (u ~ /^G/) return n * f * f * f / 1048576; if (u ~ /^[kK]/) return n * f / 1048576
    if (u ~ /^M/) return n * f * f / 1048576; return n / 1048576 }
  { name = $1; sub("^" proj "[-_]", "", name); sub(/[-_]1$/, "", name)
    split($2, m, " / "); cpu = $3; sub(/%/, "", cpu)
    mem[name] += mib(m[1]); c[name] += cpu; n[name]++ }
  END { printf "%-12s %10s %8s\n", "serviço", "MiB", "CPU %"
        for (s in n) { printf "%-12s %10.0f %8.1f\n", s, mem[s] / n[s], c[s] / n[s]; tm += mem[s] / n[s]; tc += c[s] / n[s] }
        printf "%-12s %10.0f %8.1f\n", "total", tm, tc }' "$WORK/amostras"
echo "Conexões no Postgres: $(compose exec -T db psql -U minha_automacao -tAc 'select count(*) from pg_stat_activity where datname is not null')"
