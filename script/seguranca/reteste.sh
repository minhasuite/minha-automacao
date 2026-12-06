#!/usr/bin/env bash
# Reteste ao vivo da revisão de segurança (docs/seguranca.md, parte 4) contra a instância LOCAL do
# `bin/rails seguranca:ambiente` (nunca a casa nem a demonstração). Precisa de curl e ruby.
#   PORT=<porta do Puma> LANIP=<IP da máquina na LAN, fora de TRUSTED_PROXIES> script/seguranca/reteste.sh
# Cada linha sai OK ou FALHA com o item do checklist. Rodar com o servidor recém-subido (os limites
# por IP ficam no cache: um segundo reteste no mesmo minuto já começa travado).
set -u
B="http://127.0.0.1:$PORT"; LAN="http://$LANIP:$PORT"
ok() { echo "OK   $*"; }; ko() { echo "FALHA $*"; }
check() { [ "$2" = "$3" ] && ok "$1 ($2)" || ko "$1 (esperado $3, veio $2)"; }
token() { curl -s -b "$1" -c "$1" "$B$2" | grep -o '<meta name="csrf-token" content="[^"]*"' | head -1 | sed 's/.*content="//;s/"$//'; }
login() { local j=$1; rm -f $j; local t; t=$(token $j /entrar)
  curl -s -o /dev/null -w '%{http_code}' -b $j -c $j -H "X-Forwarded-For: 203.0.113.$RANDOM" --data-urlencode "authenticity_token=$t" -d "email=$2&password=12345678" "$B/entrar"; }
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }

check "1.1 login web do membro" "$(login /tmp/j1 seg.membro@teste.com)" 302
check "1.1 tela da conta logado" "$(code -b /tmp/j1 $B/configuracoes/conta)" 200
cp /tmp/j1 /tmp/j1-copia
t=$(token /tmp/j1 /configuracoes/conta)
check "1.19 Sair" "$(code -b /tmp/j1 -c /tmp/j1 -X POST --data-urlencode "authenticity_token=$t" -d _method=delete $B/sair)" 302
check "1.19 cookie copiado antes do Sair" "$(code -b /tmp/j1-copia $B/configuracoes/conta)" 302
check "1.19 Sair noutro navegador não derruba este" "$(login /tmp/j2 seg.membro@teste.com; login /tmp/j3 seg.membro@teste.com >/dev/null; t=$(token /tmp/j3 /configuracoes/conta); code -b /tmp/j3 -X POST --data-urlencode "authenticity_token=$t" -d _method=delete $B/sair >/dev/null; code -b /tmp/j2 $B/configuracoes/conta)" "302200"

check "2.1 membro muda o acesso remoto" "$(t=$(token /tmp/j2 /configuracoes/conta); code -b /tmp/j2 -X POST --data-urlencode "authenticity_token=$t" -d _method=patch -d provider=cloudflare $B/configuracoes/acesso-remoto)" 404
login /tmp/ja seg.admin@teste.com >/dev/null
check "4.2 administrador vê o acesso remoto" "$(code -b /tmp/ja $B/configuracoes/acesso-remoto)" 200

# 4.1 IP real: pela LAN (IP do host, fora de TRUSTED_PROXIES) o X-Forwarded-For não troca o contador
for i in 1 2 3 4 5; do code -X POST -H "X-Forwarded-For: 198.51.100.$i" -d "email=seg.dono@teste.com&password=errada123" $LAN/api/v1/auth/login >/dev/null; done
check "4.1 LAN forjando X-Forwarded-For: 6º login" "$(code -X POST -H 'X-Forwarded-For: 198.51.100.77' -d 'email=seg.dono@teste.com&password=errada123' $LAN/api/v1/auth/login)" 429
for i in 1 2 3 4 5; do code -X POST -H "X-Forwarded-For: 192.0.2.10" -d "email=seg.dono@teste.com&password=errada123" $B/api/v1/auth/login >/dev/null; done
check "4.1 proxy confiável, mesmo cliente: 6º login" "$(code -X POST -H 'X-Forwarded-For: 192.0.2.10' -d 'email=seg.dono@teste.com&password=errada123' $B/api/v1/auth/login)" 429
check "4.1 proxy confiável, outro cliente: contador próprio" "$(code -X POST -H 'X-Forwarded-For: 192.0.2.11' -d 'email=seg.dono@teste.com&password=errada123' $B/api/v1/auth/login)" 401

# 4.3 cabeçalhos
H=$(curl -s -D - -o /dev/null -H 'X-Forwarded-Proto: https' $B/entrar)
echo "$H" | grep -qi '^strict-transport-security: max-age=31536000' && ok "4.3 HSTS por https (túnel)" || ko "4.3 HSTS por https"
echo "$H" | grep -qi '^x-frame-options: SAMEORIGIN' && ok "4.3 X-Frame-Options" || ko "4.3 X-Frame-Options"
echo "$H" | grep -qi '^x-content-type-options: nosniff' && ok "4.3 nosniff" || ko "4.3 nosniff"
curl -s -D - -o /dev/null $LAN/entrar | grep -qi '^strict-transport-security' && ko "4.3 HSTS por http na LAN" || ok "4.3 sem HSTS por http na LAN"

# 1.26 ponte do app
ACC=$(curl -s -X POST -H 'X-Forwarded-For: 192.0.2.50' -d 'email=seg.membro@teste.com&password=12345678' $B/api/v1/auth/login | ruby -rjson -e 'puts JSON.parse(STDIN.read).dig("data","access_token")')
ponte() {
  local url; url=$(curl -s -X POST -H "Authorization: Bearer $ACC" --data-urlencode "to=$1" $B/api/v1/screen/bridge | ruby -rjson -e 'puts JSON.parse(STDIN.read).dig("data","url")')
  curl -s -o /dev/null -w '%{redirect_url}' "$B$(echo "$url" | sed -E 's#^https?://[^/]+##')"
}
check "1.26 ponte para host de fora cai no início" "$(ponte https://atacante.example.net/x)" "$B/"
check "1.26 ponte para caminho da instalação" "$(ponte /configuracoes/conta)" "$B/configuracoes/conta"
check "1.4 API: token do app segue depois do Sair da web" "$(code -H "Authorization: Bearer $ACC" $B/api/v1/me)" 200
check "2.6 chave de integração sem cabeçalho certo" "$(code -H 'X-Api-Key: invalida' $B/api/v1/sites)" 401
check "1.6 cadastro com a instalação em uso" "$(code -X POST -H 'X-Forwarded-For: 192.0.2.60' -d 'name=x&email=novo@teste.com&password=12345678' $B/api/v1/auth/signup)" 403
