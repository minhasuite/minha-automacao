#!/usr/bin/env bash
# Teste de aceite da imagem pronta (issues#156) numa VM qemu com UEFI (OVMF), sem teclado nem monitor:
#
#   image/testar-vm.sh <minha-automacao-vX.Y.Z-x86_64.img.xz> <pasta-do-relatorio> [com-codigo|sem-codigo]
#
# 1. sobe uma central de TESTE no próprio computador (Postgres + a imagem do app da mesma versão com
#    INTEGRATOR_HUB=1, numa porta livre; nunca a central de produção), cria uma instalação e gera o código;
# 2. descomprime a imagem num disco de 24 GB (para ver a raiz crescer) e, em com-codigo, escreve o
#    minha-automacao-codigo.txt na partição EFI (mtools) com o código e o endereço da central de teste;
# 3. liga a VM (4 GB, 2 núcleos) com duas placas: virbr0 (o computador acha minha-automacao.local por mDNS) e uma
#    rede do qemu em 198.51.100.0/24 (TEST-NET-2, fora das faixas internas que o SafeHttp bloqueia) onde
#    198.51.100.2 é este computador, para a instalação falar com a central de teste;
# 4. confere: minha-automacao.local resolve, /up 200, a raiz leva à /primeira-configuracao, a instalação aparece
#    registrada na central (com-codigo) ou não registra (sem-codigo);
# 5. desliga, confere o disco por fora (arquivo sumiu da EFI, hash do .env, raiz crescida, journal do 1º boot),
#    religa, confere que não reinstalou e que o .env é o mesmo, e desliga;
# 6. apaga a VM, o disco e a central. O relatório (resultado.txt, serial, journal) fica na pasta.
#
# Pesado: rode pelo minha-infra/bin/pesado. Precisa de qemu-system-x86_64, OVMF (edk2-ovmf), o qemu-bridge-helper
# com "allow virbr0", mtools, e2fsprogs (debugfs), python3, podman e a imagem do app da versão na máquina.
set -euo pipefail

AQUI=$(cd "$(dirname "$0")" && pwd)
IMG="${1:?uso: $0 <img.xz> <pasta> [com-codigo|sem-codigo]}"
REL="${2:?uso: $0 <img.xz> <pasta> [com-codigo|sem-codigo]}"
MODO="${3:-com-codigo}"
TAG=$(basename "$IMG" | sed -n 's/^minha-automacao-\(v[^-]*\(-[^x][^-]*\)\{0,1\}\)-x86_64\.img\.xz$/\1/p')
[ -n "$TAG" ] || TAG="${MA_TAG:?não deu para tirar a versão do nome; passe MA_TAG}"
APP="${MA_IMAGE:-ghcr.io/minhasuite/minha-automacao}:$TAG"
OVMF_CODE="${OVMF_CODE:-/usr/share/edk2/ovmf/OVMF_CODE.fd}"
OVMF_VARS="${OVMF_VARS:-/usr/share/edk2/ovmf/OVMF_VARS.fd}"
NOME="ma-teste-$$"
mkdir -p "$REL"
REL=$(cd "$REL" && pwd)
TRAB=$(mktemp -d "${TMPDIR:-/var/tmp}/ma-vm.XXXXXX")
DISCO="$TRAB/disco.raw"
OUT="$REL/resultado-$MODO.txt"
: > "$OUT"
QEMU_PID=""

log() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$OUT"; }
ok() { log "OK   $*"; }
falha() { log "FALHA $*"; FALHAS=$((FALHAS + 1)); }
FALHAS=0

limpar() {
  [ -z "$QEMU_PID" ] || kill "$QEMU_PID" 2>/dev/null || true
  podman rm -f "$NOME-central" "$NOME-db" >/dev/null 2>&1 || true
  rm -rf "$TRAB"
}
trap limpar EXIT

porta_livre() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }

# --- 1. Central de teste --------------------------------------------------------------------------------------
PDB=$(porta_livre); PCEN=$(porta_livre)
CENTRAL="http://198.51.100.2:$PCEN"
log "central de teste: $APP com INTEGRATOR_HUB=1 em 127.0.0.1:$PCEN (a VM vê $CENTRAL)"
SKB=$(openssl rand -hex 64)
podman run -d --name "$NOME-db" --memory=1g -p "127.0.0.1:$PDB:5432" -e POSTGRES_PASSWORD=teste \
  -e POSTGRES_DB=central docker.io/library/postgres:18-alpine >/dev/null
until podman exec "$NOME-db" pg_isready -U postgres >/dev/null 2>&1; do sleep 1; done
cenv=(-e RAILS_ENV=production -e "DATABASE_URL=postgresql://postgres:teste@127.0.0.1:$PDB/central" -e "SECRET_KEY_BASE=$SKB"
      -e "AR_ENCRYPTION_PRIMARY_KEY=$(openssl rand -hex 32)" -e "AR_ENCRYPTION_DETERMINISTIC_KEY=$(openssl rand -hex 32)"
      -e "AR_ENCRYPTION_KEY_DERIVATION_SALT=$(openssl rand -hex 32)" -e INTEGRATOR_HUB=1 -e APP_HOST=127.0.0.1
      -e ASSUME_SSL=false -e FORCE_SSL=false -e SOLID_QUEUE_IN_PUMA=1 -e WEB_CONCURRENCY=0 -e "PORT=$PCEN"
      -e TUYA_LISTENER=off -e ONVIF_LISTENER=off -e POLLING=off -e RECORDINGS=off -e CAMERA_PRELOAD=off -e DVR_EVENTS=off)
podman run --rm --network host "${cenv[@]}" "$APP" bin/rails db:prepare > "$REL/central.log" 2>&1
podman run -d --name "$NOME-central" --memory=1500m --network host "${cenv[@]}" "$APP" >/dev/null
CODIGO=$(podman run --rm --network host "${cenv[@]}" "$APP" bin/rails runner '
  t = Tenant.first || Tenant.create!(name: "Integrador de teste")
  ActsAsTenant.with_tenant(t) { puts Installation.create_with_token!(name: "Imagem pronta (teste em VM)").last }' 2>>"$REL/central.log" | tail -n1)
[[ "$CODIGO" =~ ^[A-Z0-9]{4}-[A-Z0-9]{4}$ ]] || { log "não deu para criar a instalação na central de teste"; exit 1; }
log "instalação criada na central de teste; código gerado (não registrado no relatório)"
for _ in $(seq 60); do curl -fsS -o /dev/null "http://127.0.0.1:$PCEN/up" && break; sleep 2; done

# --- 2. Disco ---------------------------------------------------------------------------------------------------
xz -dc "$IMG" > "$DISCO"
log "imagem: $(du -h --apparent-size "$DISCO" | cut -f1) descomprimida; disco da VM com 24G"
truncate -s 24G "$DISCO"
part_inicio() { sfdisk -J "$DISCO" | python3 -c "import json,sys; d=json.load(sys.stdin)['partitiontable']; print([p for p in d['partitions'] if p['type'].upper()=='$1'][0]['start']*d.get('sectorsize',512))"; }
ESP_OFF=$(part_inicio C12A7328-F81F-11D2-BA4B-00A0C93EC93B)
RAIZ_OFF=$(part_inicio 4F68BCE3-E8CD-4DB1-96E7-FBCAF984B709)
if [ "$MODO" = com-codigo ]; then
  printf '%s\r\n%s\r\n' "$CODIGO" "$CENTRAL" > "$TRAB/codigo.txt" # como o Bloco de Notas salva
  mcopy -i "$DISCO@@$ESP_OFF" "$TRAB/codigo.txt" ::minha-automacao-codigo.txt
  log "minha-automacao-codigo.txt escrito na partição EFI: $(mdir -b -i "$DISCO@@$ESP_OFF" :: | tr '\n' ' ')"
fi

# --- 3. VM ------------------------------------------------------------------------------------------------------
cp "$OVMF_VARS" "$TRAB/vars.fd"
ligar() {
  qemu-system-x86_64 -enable-kvm -machine q35 -cpu host -smp 2 -m 4096 -name "$NOME" -display none \
    -drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE" -drive "if=pflash,format=raw,file=$TRAB/vars.fd" \
    -drive "file=$DISCO,format=raw,if=virtio" \
    -netdev bridge,id=lan,br=virbr0 -device virtio-net-pci,netdev=lan,mac=52:54:00:4d:41:01 \
    -netdev "user,id=wan,net=198.51.100.0/24,host=198.51.100.2" -device virtio-net-pci,netdev=wan \
    -serial "file:$REL/serial-$MODO-$1.log" -qmp "unix:$TRAB/qmp.sock,server,nowait" &
  QEMU_PID=$!
  log "VM ligada ($1), sem teclado e sem monitor"
}
desligar() {
  printf '{"execute":"qmp_capabilities"}\n{"execute":"system_powerdown"}\n' | python3 -c '
import socket,sys; s=socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.recv(4096)
for l in sys.stdin: s.sendall(l.encode()); s.recv(4096)' "$TRAB/qmp.sock" || true
  for _ in $(seq 120); do kill -0 "$QEMU_PID" 2>/dev/null || break; sleep 1; done
  kill "$QEMU_PID" 2>/dev/null && log "VM não desligou em 2 min; parada à força" || log "VM desligada"
  wait "$QEMU_PID" 2>/dev/null || true; QEMU_PID=""
}
# minha-automacao.local pelo mDNS: pergunta multicast na virbr0 e, se o firewall do computador descartar a resposta
# (zona libvirt do firewalld), a mesma pergunta mDNS direto na 5353 do IP que o DHCP da virbr0 deu à VM. → "IP método"
resolver_local() {
  local ip lease
  ip=$("$AQUI/mdns-resolver.py" minha-automacao.local 192.168.122.1 3 2>/dev/null) && { echo "$ip multicast"; return 0; }
  for lease in $(python3 -c 'import json
ls = [l for l in json.load(open("/var/lib/libvirt/dnsmasq/virbr0.status")) if l.get("mac-address") == "52:54:00:4d:41:01"]
print(" ".join(l["ip-address"] for l in sorted(ls, key=lambda l: -l.get("expiry-time", 0))))' 2>/dev/null); do
    ip=$("$AQUI/mdns-resolver.py" minha-automacao.local 192.168.122.1 2 "$lease" 2>/dev/null) && { echo "$ip unicast-mdns"; return 0; }
  done
  return 1
}
esperar_web() { # → "IP método" quando o .local resolve e o /up dá 200, até $1 s
  local fim=$(( $(date +%s) + $1 )) r
  while [ "$(date +%s)" -lt "$fim" ]; do
    if r=$(resolver_local) && curl -fsS -o /dev/null --max-time 5 "http://${r%% *}/up"; then echo "$r"; return 0; fi
    sleep 10
  done
  return 1
}
tela() { # captura da tela (tty1) da VM pelo QMP
  python3 -c 'import socket,sys
s=socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.recv(65536)
for c in ["{\"execute\":\"qmp_capabilities\"}", "{\"execute\":\"screendump\",\"arguments\":{\"filename\":\"%s\",\"format\":\"png\"}}" % sys.argv[2]]:
    s.sendall(c.encode() + b"\n"); s.recv(65536)' "$TRAB/qmp.sock" "$REL/tela-$MODO-$1.png" 2>/dev/null || true
}

ligar boot1
INICIO=$(date +%s)
if [ "$MODO" = sem-codigo ]; then sleep 75; tela pergunta; fi # o console pergunta o código por 120 s
if R=$(esperar_web 1500); then
  IP=${R%% *}
  ok "minha-automacao.local resolve para $IP (mDNS ${R#* }) e /up responde 200"
  destino=$(curl -s -o /dev/null -w '%{redirect_url}' "http://$IP/")
  [[ "$destino" == */primeira-configuracao* ]] && ok "a raiz leva a $destino" || falha "a raiz leva a '$destino'"
else
  falha "minha-automacao.local / /up não responderam em 25 min"
fi
tela boot1

estado_central() {
  podman exec "$NOME-central" bin/rails runner '
    i = ActsAsTenant.without_tenant { Installation.order(:created_at).last }
    puts [ (i.code_digest.nil? ? "registrada" : "nao-registrada"), "status=#{i.status}", "versao=#{i.version_tag}",
           "resumo=#{i.last_seen_at ? i.last_seen_at.iso8601 : "nao"}" ].join(" ")' 2>/dev/null | tail -n1
}
if [ "$MODO" = com-codigo ]; then
  st=""; for _ in $(seq 60); do st=$(estado_central); [[ "$st" == registrada* ]] && break; sleep 10; done
  [[ "$st" == registrada* ]] && ok "instalação registrada na central de teste ($st)" || falha "a instalação não registrou na central ($st)"
  for _ in $(seq 48); do st=$(estado_central); [[ "$st" == *resumo=nao* ]] || break; sleep 10; done
  [[ "$st" != *resumo=nao* ]] && ok "a central recebeu o resumo da instalação: aparece em /integrador ($st)" || falha "sem resumo na central em 8 min ($st)"
else
  # O registro roda depois que a pergunta do console acaba (120 s): espera até 200 s de boot.
  resto=$(( INICIO + 200 - $(date +%s) )); [ "$resto" -le 0 ] || sleep "$resto"
  tela console
  st=$(estado_central)
  [[ "$st" == nao-registrada* ]] && ok "sem arquivo: não registrou ($st)" || falha "sem arquivo, mas registrou ($st)"
fi
desligar

# --- 5. Disco por fora ------------------------------------------------------------------------------------------
dfs() { debugfs -R "$1" "$DISCO?offset=$RAIZ_OFF" 2>/dev/null || true; }
env1=$(dfs "cat /opt/minha-automacao/.env" | sha256sum | cut -c1-16)
[ -n "$(dfs "cat /opt/minha-automacao/.env")" ] && ok ".env criado na máquina (hash $env1, conteúdo fora do relatório)" || falha ".env não existe"
blocos=$(dfs stats | awk -F: '/^Block count/ {c=$2} /^Block size/ {s=$2} END {printf "%d", c*s/1073741824}' || true)
[ "${blocos:-0}" -ge 20 ] && ok "raiz cresceu até o fim do disco (${blocos} GiB de 24)" || falha "raiz com ${blocos:-?} GiB"
if mdir -b -i "$DISCO@@$ESP_OFF" :: | grep -qi minha-automacao-codigo; then
  [ "$MODO" = com-codigo ] && falha "o arquivo do código continua na partição EFI" || falha "apareceu arquivo de código sem ter sido escrito"
else
  ok "nenhum minha-automacao-codigo.txt na partição EFI ($MODO)"
fi
journal() {
  rm -rf "$TRAB/j"; mkdir -p "$TRAB/j"
  debugfs -R "rdump /var/log/journal $TRAB/j" "$DISCO?offset=$RAIZ_OFF" >/dev/null 2>&1 || true
  journalctl -D "$TRAB/j/journal" --no-pager -o short-monotonic "$@" 2>/dev/null || true
}
journal -b -u minha-automacao-primeiro-boot -u minha-automacao-registro -u minha-automacao-codigo-console > "$REL/journal-$MODO-boot1.txt"
journal -b > "$REL/journal-$MODO-boot1-completo.txt"
if grep -qiF "$CODIGO" "$REL/journal-$MODO-boot1.txt" "$REL/journal-$MODO-boot1-completo.txt" "$REL/serial-$MODO-boot1.log" 2>/dev/null; then
  falha "o código apareceu no journal ou na serial"
else
  ok "o código não aparece no journal (inteiro) nem na serial"
fi
if [ "$MODO" = com-codigo ]; then
  grep -q "Registrada na central como" "$REL/journal-$MODO-boot1.txt" && ok "journal: registro aceito e arquivo apagado" || falha "journal sem o registro"
else
  grep -q "nenhum código digitado no console" "$REL/journal-$MODO-boot1.txt" && ok "journal: o console perguntou 120 s e seguiu sem código" || falha "journal sem a pergunta do console"
  grep -q "sem código do integrador" "$REL/journal-$MODO-boot1.txt" && ok "journal: motivo do não registro (sem código)" || falha "journal sem o motivo do não registro"
fi
grep -E 'minha-automacao:' "$REL/journal-$MODO-boot1.txt" | grep -v ' ==> \|Container \|Network \|Volume ' | sed 's/^/     /' | tail -n 25 | tee -a "$OUT" >/dev/null

# --- religar -----------------------------------------------------------------------------------------------------
ligar boot2
if R=$(esperar_web 600); then ok "religada: minha-automacao.local ($R) e /up 200"; else falha "religada: /up não respondeu"; fi
tela boot2
desligar
env2=$(dfs "cat /opt/minha-automacao/.env" | sha256sum | cut -c1-16)
[ "$env1" = "$env2" ] && ok "religada: mesmo .env (mesmos segredos, hash $env2)" || falha "religada: .env mudou ($env1 → $env2)"
journal -b 0 -u minha-automacao-primeiro-boot -u minha-automacao-registro > "$REL/journal-$MODO-boot2.txt"
if grep -q "minha-automacao: instalando" "$REL/journal-$MODO-boot2.txt"; then falha "religada: reinstalou"; else ok "religada: o primeiro boot não rodou de novo"; fi
grep -iE 'skipped|condition|minha-automacao:' "$REL/journal-$MODO-boot2.txt" | sed 's/^/     /' | tail -n 8 | tee -a "$OUT" >/dev/null

log "fim ($MODO): $FALHAS falha(s)"
[ "$FALHAS" = 0 ]
