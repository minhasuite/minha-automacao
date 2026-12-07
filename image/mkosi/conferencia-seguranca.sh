#!/usr/bin/env bash
# Conferência de segurança no rootfs gerado, antes de virar disco: falha (saída 1) se achar segredo, senha ou SSH.
# Comum às duas imagens prontas: a do mini PC (mkosi.finalize, rootfs em $BUILDROOT) e a do Raspberry Pi
# (image/rpi, último passo do pi-gen). O relatório vai para o arquivo $2, que o build põe ao lado do .img.xz.
#
#   conferencia-seguranca.sh <rootfs> <relatorio.txt>
set -euo pipefail
R="${1:?uso: conferencia-seguranca.sh <rootfs> <relatorio>}"
REL="${2:?uso: conferencia-seguranca.sh <rootfs> <relatorio>}"
falha=0
exec > >(tee "$REL") 2>&1
{
  echo "# Conferência de segurança da imagem (rootfs gerado)"
  echo
  echo "## Arquivos que não podem existir"
  for p in opt/minha-automacao/.env opt/minha-automacao root/.ssh/authorized_keys usr/sbin/sshd etc/ssh/sshd_config; do
    if [ -e "$R/$p" ]; then echo "FALHA: /$p existe"; falha=1; else echo "ok: /$p não existe"; fi
  done
  chaves=$(find "$R/root" "$R/home" -name authorized_keys 2>/dev/null | sed "s#^$R##" || true)
  if [ -n "$chaves" ]; then echo "FALHA: chave SSH autorizada em $chaves"; falha=1; else echo "ok: nenhum authorized_keys em /root e /home"; fi
  hostkeys=$(find "$R/etc/ssh" -name 'ssh_host_*_key' 2>/dev/null | sed "s#^$R##" || true)
  if [ -n "$hostkeys" ]; then echo "FALHA: chave de host SSH na imagem: $hostkeys"; falha=1; else echo "ok: nenhuma chave de host SSH"; fi
  echo
  echo "## Senhas (/etc/shadow: só '*' ou '!' no lugar da senha)"
  com_senha=$(awk -F: '$2 !~ /^[!*]/ && $2 != "" {print $1}' "$R/etc/shadow" || true)
  vazia=$(awk -F: '$2 == "" {print $1}' "$R/etc/shadow" || true)
  echo "root: $(awk -F: '$1=="root"{print ($2 ~ /^[!*]/ ? "bloqueado" : "COM SENHA")}' "$R/etc/shadow")"
  if [ -n "$com_senha$vazia" ]; then echo "FALHA: contas com senha ou senha vazia: $com_senha $vazia"; falha=1; else echo "ok: nenhuma conta com senha"; fi
  echo
  echo "## Segredos no sistema (grep -r fora das imagens Docker guardadas)"
  pad='SECRET_KEY_BASE=[0-9a-fA-F]{16}|INTEGRATOR_TOKEN=[A-Za-z0-9_-]{16}|ma_inst_[A-Za-z0-9_-]{16}|gh[pousr]_[A-Za-z0-9]{30}|github_pat_[A-Za-z0-9_]{20}|BEGIN [A-Z ]*PRIVATE KEY'
  achou=$(grep -rIlE "$pad" "$R" --exclude-dir=proc --exclude-dir=sys --exclude-dir=imagens 2>/dev/null \
            | sed "s#^$R##" | grep -v '^/usr/share/doc/' || true)
  if [ -n "$achou" ]; then echo "FALHA:"; echo "$achou"; falha=1; else echo "ok: nada (padrões: $pad)"; fi
  echo
  echo "## Segredos nas imagens Docker guardadas (grep -a nos .tar do docker save)"
  for t in "$R"/var/lib/minha-automacao/imagens/*.tar; do
    [ -e "$t" ] || continue
    n=$(grep -acE 'SECRET_KEY_BASE=[0-9a-fA-F]{16}|INTEGRATOR_TOKEN=[A-Za-z0-9_-]{16}|ma_inst_[A-Za-z0-9_-]{16}|gh[pousr]_[A-Za-z0-9]{30}|github_pat_[A-Za-z0-9_]{20}' "$t" || true)
    k=$(grep -ac 'BEGIN [A-Z ]*PRIVATE KEY' "$t" || true)
    echo "$(basename "$t"): tokens/segredos=$n; 'BEGIN ... PRIVATE KEY'=$k (código e testes de bibliotecas, ex. gems openssl/web-push e o ImageMagick; não são segredos da instalação, que nascem no primeiro boot)"
    [ "$n" = 0 ] || falha=1
  done
  echo
  echo "## Imagens guardadas"
  cat "$R/usr/lib/minha-automacao/imagens.txt" 2>/dev/null || echo "(sem lista)"
  echo
  [ "$falha" = 0 ] && echo "RESULTADO: ok" || echo "RESULTADO: FALHA"
}
exit "$falha"
