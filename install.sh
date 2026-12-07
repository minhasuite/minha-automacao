#!/usr/bin/env bash
# Instalador do Minha Automação: um comando, numa máquina com Debian, Ubuntu
# ou Raspberry Pi OS (64 bits). Instala o Docker (se faltar), baixa a imagem
# (o compose vem de dentro dela, como na atualização pela tela), gera os
# segredos (ficam só nesta máquina, em $DIR/.env, chmod 600) e sobe.
# No fim, abra o endereço que ele mostra: a primeira configuração cria a conta
# do dono. Rodar de novo é seguro: não troca segredo nem apaga dado.
#
#   curl -fsSL https://raw.githubusercontent.com/minhasuite/minha-automacao/master/install.sh | sudo bash
#
# Variáveis (opcionais): MA_DIR (/opt/minha-automacao), MA_TAG (sem ela: o IMAGE= do .env ou latest-stable =
# última versão numerada; ex.: v0.9.0), MA_PORT (80), MA_IMAGE (repositório da imagem),
# MA_PERFIL (leve|padrao; sem ela: o que já está no .env, `padrao` em instalação
# antiga sem perfil e, em instalação nova, `leve` com até 4,5 GB de memória).
#   curl -fsSL .../install.sh | sudo MA_PERFIL=leve bash
# MA_CODIGO (código de registro que a central do integrador mostra em "Nova instalação":
# no fim a casa fica ligada à central, sem editar .env) e MA_CENTRAL (endereço da central;
# padrão https://central-automacao.minhasuite.com). Ex.:
#
#   curl -fsSL .../install.sh | sudo MA_CODIGO=ABCD-2345 bash
# MA_INTEGRATOR_URL e MA_INTEGRATOR_TOKEN (central do integrador, docs/PROPOSTA-integrador.md): gravadas como
# INTEGRATOR_URL e INTEGRATOR_TOKEN no .env só se a chave ainda não existir (não sobrescreve). Com elas, a
# instalação manda o resumo e recebe o acesso remoto da central sem passo manual.
#   curl -fsSL .../install.sh | sudo MA_INTEGRATOR_URL=https://central-automacao.minhasuite.com MA_INTEGRATOR_TOKEN=ma_inst_... bash
# Imagem já carregada na máquina (`docker load`, sem internet) também serve.
set -euo pipefail

DIR="${MA_DIR:-/opt/minha-automacao}"
TAG="${MA_TAG:-latest-stable}"
PORT="${MA_PORT:-80}"
IMAGE="${MA_IMAGE:-ghcr.io/minhasuite/minha-automacao}:$TAG"

say() { printf '\n\033[1;35m==>\033[0m %s\n' "$*"; }
die() { printf '\n\033[1;31mErro:\033[0m %s\n' "$*" >&2; exit 1; }

# --- Perfil (docs/instalacao.md, docs/desempenho.md) -------------------------
# `padrao` = 4 núcleos e 6 GB: não grava nenhuma chave, o compose usa os padrões dele.
# `leve` = máquina pequena ou quente: grava no .env os valores abaixo. O valor do
# padrão de cada chave é o `${CHAVE:-padrão}` do docker-compose.local.yml (o spec
# confere). Chave com outro valor é da pessoa: o instalador não mexe e avisa.
# DB_POOL do worker (leve 18) = JOB_THREADS 3 + Solid Queue 2 (busca da fila e
# batimento) + 12 ouvintes e leitura periódica + 1 de folga; no padrão, 6 + 2 + 12 + 4 = 24.
PERFIL_CHAVES="WEB_CONCURRENCY RAILS_MAX_THREADS DB_POOL_WEB JOB_THREADS JOB_SLOW_THREADS DB_POOL PG_SHARED_BUFFERS PG_MAX_CONNECTIONS PG_WORK_MEM CAMERA_PRELOAD"
PERFIL_LIMITE_KIB=$((4608 * 1024)) # MemTotal até 4,5 GiB (máquina de 4 GB reporta ~3,8) = leve

perfil_valor() { # perfil chave → valor
  case "$1:$2" in
    leve:WEB_CONCURRENCY) echo 1 ;;      padrao:WEB_CONCURRENCY) echo 2 ;;
    leve:RAILS_MAX_THREADS) echo 3 ;;    padrao:RAILS_MAX_THREADS) echo 3 ;;
    leve:DB_POOL_WEB) echo 8 ;;          padrao:DB_POOL_WEB) echo 10 ;;
    leve:JOB_THREADS) echo 3 ;;          padrao:JOB_THREADS) echo 6 ;;
    leve:JOB_SLOW_THREADS) echo 1 ;;     padrao:JOB_SLOW_THREADS) echo 2 ;;
    leve:DB_POOL) echo 18 ;;             padrao:DB_POOL) echo 24 ;;
    leve:PG_SHARED_BUFFERS) echo 128MB ;; padrao:PG_SHARED_BUFFERS) echo 256MB ;;
    leve:PG_MAX_CONNECTIONS) echo 40 ;;  padrao:PG_MAX_CONNECTIONS) echo 100 ;;
    leve:PG_WORK_MEM) echo 2MB ;;        padrao:PG_WORK_MEM) echo 4MB ;;
    leve:CAMERA_PRELOAD) echo off ;;     padrao:CAMERA_PRELOAD) echo off ;;
  esac
}

env_valor() { grep "^$2=" "$1" 2>/dev/null | tail -1 | cut -d= -f2- || true; } # .env chave

# Escolhe o perfil em PERFIL (e o porquê em PERFIL_MOTIVO). $1 = .env; $2 = 1 se o
# .env já existia antes desta execução. Memória lida de MA_MEMINFO (/proc/meminfo).
perfil_escolher() {
  local atual mem
  case "${MA_PERFIL:-}" in
    leve|padrao) PERFIL=$MA_PERFIL; PERFIL_MOTIVO="pedido na chamada (MA_PERFIL)"; return 0 ;;
    "") ;;
    *) die "MA_PERFIL=$MA_PERFIL não existe; use MA_PERFIL=leve ou MA_PERFIL=padrao." ;;
  esac
  atual=$(env_valor "$1" MA_PERFIL)
  case "$atual" in leve|padrao) PERFIL=$atual; PERFIL_MOTIVO="o que já estava no .env"; return 0 ;; esac
  if [ "$2" = 1 ]; then
    PERFIL=padrao; PERFIL_MOTIVO="instalação anterior ao perfil: fica como estava"; return 0
  fi
  mem=$(awk '/^MemTotal:/ {print $2}' "${MA_MEMINFO:-/proc/meminfo}" 2>/dev/null || true)
  if [ -n "$mem" ] && [ "$mem" -le "$PERFIL_LIMITE_KIB" ]; then
    PERFIL=leve; PERFIL_MOTIVO="memória de $((mem / 1024)) MiB (até 4608 MiB = leve)"
  elif [ -n "$mem" ]; then
    PERFIL=padrao; PERFIL_MOTIVO="memória de $((mem / 1024)) MiB (acima de 4608 MiB = padrão)"
  else
    PERFIL=padrao; PERFIL_MOTIVO="memória não lida"
  fi
}

# Grava MA_PERFIL e as chaves do perfil $1 no .env $2. Só escreve ou remove a chave
# ausente ou com exatamente o valor de um dos perfis; o resto é da pessoa (avisa).
# No padrão só remove se o perfil anterior era o leve (instalação antiga com, por
# exemplo, CAMERA_PRELOAD=off escrito à mão fica igual). Não duplica linha nem toca
# em segredo ou IMAGE=.
perfil_aplicar() {
  local perfil="$1" env="$2" antes k leve padrao alvo atual
  antes=$(env_valor "$env" MA_PERFIL)
  for k in $PERFIL_CHAVES; do
    leve=$(perfil_valor leve "$k"); padrao=$(perfil_valor padrao "$k")
    alvo=""; [ "$perfil" = leve ] && alvo=$leve
    if grep -q "^$k=" "$env"; then
      atual=$(env_valor "$env" "$k")
      if [ "$atual" != "$leve" ] && [ "$atual" != "$padrao" ]; then
        echo "Aviso: $k=$atual ficou como está (valor à mão); o perfil $perfil usaria ${alvo:-$padrao}."
        continue
      fi
      [ "$perfil" = padrao ] && [ "$antes" != leve ] && continue
      [ -n "$alvo" ] && [ "$atual" = "$alvo" ] && [ "$(grep -c "^$k=" "$env")" = 1 ] && continue
    fi
    sed -i "/^$k=/d" "$env"
    [ -z "$alvo" ] || echo "$k=$alvo" >> "$env"
  done
  [ "$antes" = "$perfil" ] && [ "$(grep -c '^MA_PERFIL=' "$env")" = 1 ] && return 0
  sed -i '/^MA_PERFIL=/d' "$env" && echo "MA_PERFIL=$perfil" >> "$env"
}

# Imagem a usar: rodar de novo sem MA_TAG nem MA_IMAGE (por exemplo, só para trocar o
# perfil) mantém o IMAGE= do .env $1, que pode ser uma versão fixada pelo bin/ma-update.
imagem_escolher() {
  local atual
  [ -z "${MA_TAG:-}" ] && [ -z "${MA_IMAGE:-}" ] && [ -f "$1" ] || return 0
  atual=$(sed -n 's/^IMAGE=//p' "$1" | tail -n1)
  [ -n "$atual" ] && IMAGE=$atual
  return 0
}

# Central do integrador: valor fora do formato para o instalador (nada de linha quebrada no .env). Roda no começo,
# antes do apt-get e do .env, e de novo em integrador_gravar.
integrador_validar() {
  if [ -n "${MA_INTEGRATOR_URL:-}" ]; then
    [[ "$MA_INTEGRATOR_URL" =~ ^https?://[A-Za-z0-9.:-]+/?$ ]] \
      || die "MA_INTEGRATOR_URL=$MA_INTEGRATOR_URL não é um endereço (ex.: https://central-automacao.minhasuite.com)."
  fi
  if [ -n "${MA_INTEGRATOR_TOKEN:-}" ]; then
    [[ "$MA_INTEGRATOR_TOKEN" =~ ^[A-Za-z0-9_-]{16,200}$ ]] || die "MA_INTEGRATOR_TOKEN não parece um token de instalação (ma_inst_...)."
  fi
  return 0
}

# MA_INTEGRATOR_URL/MA_INTEGRATOR_TOKEN → INTEGRATOR_URL/INTEGRATOR_TOKEN no .env $1, só se a chave ainda não existir.
integrador_gravar() {
  local env="$1"
  integrador_validar
  if [ -n "${MA_INTEGRATOR_URL:-}" ]; then
    grep -q '^INTEGRATOR_URL=' "$env" || echo "INTEGRATOR_URL=${MA_INTEGRATOR_URL%/}" >> "$env"
  fi
  if [ -n "${MA_INTEGRATOR_TOKEN:-}" ]; then
    grep -q '^INTEGRATOR_TOKEN=' "$env" || echo "INTEGRATOR_TOKEN=$MA_INTEGRATOR_TOKEN" >> "$env"
  fi
  return 0
}

# `source install.sh` (spec/services/perfil_leve_spec.rb) só carrega as funções acima.
if (return 0 2>/dev/null); then return 0; fi

imagem_escolher "$DIR/.env"

case "${MA_PERFIL:-}" in ""|leve|padrao) ;; *) die "MA_PERFIL=$MA_PERFIL não existe; use MA_PERFIL=leve ou MA_PERFIL=padrao." ;; esac
integrador_validar

[ "$(id -u)" -eq 0 ] || die "rode como root (curl ... | sudo bash)."
[ -r /etc/os-release ] && . /etc/os-release
case "${ID:-}${ID_LIKE:-}" in *debian*|*ubuntu*|*raspbian*) ;; *) die "sistema não suportado (${PRETTY_NAME:-desconhecido}); use Debian, Ubuntu ou Raspberry Pi OS." ;; esac
case "$(uname -m)" in x86_64|aarch64|arm64) ;; *) die "processador $(uname -m) não suportado; use 64 bits (x86_64 ou arm64)." ;; esac

say "Pacotes básicos"
# Já presentes (imagem pronta, image/: primeiro boot pode ser sem internet) = nada de apt.
if ! command -v curl >/dev/null 2>&1 || ! command -v openssl >/dev/null 2>&1 || [ ! -s /etc/ssl/certs/ca-certificates.crt ]; then
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq curl ca-certificates openssl >/dev/null
fi

if ! command -v docker >/dev/null 2>&1; then
  say "Instalando o Docker (get.docker.com)"
  curl -fsSL https://get.docker.com | sh >/dev/null
fi
docker compose version >/dev/null 2>&1 || die "o Docker Compose (plugin) não está disponível."
systemctl enable --now docker >/dev/null 2>&1 || true

say "Baixando $IMAGE"
docker pull -q "$IMAGE" >/dev/null || docker image inspect "$IMAGE" >/dev/null 2>&1 \
  || die "não deu para baixar $IMAGE (sem internet, versão inexistente ou pacote do GHCR sem leitura pública: veja docs/instalacao.md)."

say "Pasta $DIR"
mkdir -p "$DIR/backups" "$DIR/secrets"
cd "$DIR"
docker run --rm --entrypoint cat "$IMAGE" /app/docker-compose.local.yml > docker-compose.yml.new && [ -s docker-compose.yml.new ] \
  || die "a imagem $IMAGE não tem o docker-compose.local.yml."
mv docker-compose.yml.new docker-compose.yml
# Diagnóstico mascarado (issues#146): ./ma-env mostra as variáveis sem os valores secretos (docs/segredos.md).
docker run --rm --entrypoint cat "$IMAGE" /app/bin/ma-env > ma-env 2>/dev/null && chmod 700 ma-env || rm -f ma-env
docker run --rm --entrypoint cat "$IMAGE" /app/config/secrets/server_env.list > ma-env.list 2>/dev/null || rm -f ma-env.list

say "Segredos (só nesta máquina)"
env_existia=0; [ -e .env ] && env_existia=1
touch .env && chmod 600 .env
gen() { grep -q "^$1=" .env || echo "$1=$(openssl rand -hex "${2:-32}")" >> .env; }
gen SECRET_KEY_BASE 64
gen DB_PASSWORD 24
gen AR_ENCRYPTION_PRIMARY_KEY
gen AR_ENCRYPTION_DETERMINISTIC_KEY
gen AR_ENCRYPTION_KEY_DERIVATION_SALT
gen MQTT_PASSWORD 24
gen Z2M_FRONTEND_TOKEN 16
gen SUPERVISOR_TOKEN 32
# Web Push (PWA): par VAPID P-256, uma vez só.
if ! grep -q '^VAPID_PRIVATE_KEY=.' .env; then
  b64url() { base64 -w0 | tr '+/' '-_' | tr -d '='; }
  pem=$(openssl ecparam -name prime256v1 -genkey -noout 2>/dev/null)
  echo "VAPID_PUBLIC_KEY=$(printf '%s\n' "$pem" | openssl ec -pubout -outform DER 2>/dev/null | tail -c 65 | b64url)" >> .env
  echo "VAPID_PRIVATE_KEY=$(printf '%s\n' "$pem" | openssl ec -outform DER 2>/dev/null | tail -c +8 | head -c 32 | b64url)" >> .env
fi
IP=$(hostname -I 2>/dev/null | awk '{print $1}')
grep -q '^APP_HOST=' .env || echo "APP_HOST=${IP:-127.0.0.1}" >> .env
grep -q '^WEB_PORT=' .env || echo "WEB_PORT=$PORT" >> .env
sed -i '/^IMAGE=/d' .env && echo "IMAGE=$IMAGE" >> .env
integrador_gravar .env

perfil_escolher .env "$env_existia"
say "Perfil $PERFIL ($PERFIL_MOTIVO)"
perfil_aplicar "$PERFIL" .env

say "Subindo"
profiles=()
grep -q '^CF_TUNNEL_TOKEN=.' .env && profiles+=(--profile tunnel)
docker compose "${profiles[@]}" pull -q --ignore-pull-failures # a imagem do produto já está aqui
docker compose "${profiles[@]}" up -d --remove-orphans

# Central do integrador (MA_CODIGO): o código vai pelo ambiente do exec (-e sem valor), nunca na linha de
# comando. Falha aqui não falha a instalação: dá para ligar depois em Configurações → Sistema.
registrar() {
  [ -n "${MA_CODIGO:-}" ] || return 0
  say "Central do integrador"
  export MA_CODIGO MA_CENTRAL="${MA_CENTRAL:-}"
  if out=$(docker compose exec -T -e MA_CODIGO -e MA_CENTRAL web bin/rails integrador:registrar 2>&1); then
    printf '%s\n' "$out" | tail -n 1
  else
    printf '%s\n' "$out" | tail -n 3 >&2
    printf 'A instalação está pronta; ligue à central depois em Configurações → Sistema.\n'
  fi
}

say "Esperando o servidor responder"
for _ in $(seq 1 60); do
  if curl -fsS -o /dev/null "http://127.0.0.1:$PORT/up"; then
    url="http://${IP:-127.0.0.1}$([ "$PORT" = 80 ] || echo ":$PORT")/"
    printf '\n\033[1;32mPronto!\033[0m Abra %s no navegador para a primeira configuração.\n' "$url"
    printf 'Atualizações: Configurações → Sistema. Pasta: %s (segredos em .env).\n' "$DIR"
    outro=$([ "$PERFIL" = leve ] && echo padrao || echo leve)
    printf 'Perfil: %s (%s). Para trocar, rode o instalador de novo com MA_PERFIL=%s:\n' "$PERFIL" "$PERFIL_MOTIVO" "$outro"
    printf '  curl -fsSL https://raw.githubusercontent.com/minhasuite/minha-automacao/master/install.sh | sudo MA_PERFIL=%s bash\n' "$outro"
    registrar
    exit 0
  fi
  sleep 5
done
docker compose logs --tail 40 web
die "o servidor não respondeu em 5 minutos (veja o log acima)."
