#!/bin/bash -e
# Minha Automação no Raspberry Pi OS Lite 64 bits (image/rpi, issues#164). Os arquivos vêm de files/raiz/, que o
# image/rpi/build.sh monta com os MESMOS arquivos da imagem do mini PC (image/mkosi/mkosi.extra: primeiro boot,
# units de registro e de código, daemon.json, journald, apt) + o install.sh, as imagens Docker arm64 da versão e o
# /etc/minha-automacao/imagem.conf (o que muda no Pi: /boot/firmware). Nada de segredo, chave ou senha.

rsync -rlpt files/raiz/ "${ROOTFS_DIR}/"
chmod 700 "${ROOTFS_DIR}/var/lib/minha-automacao"

# cloud-init (vem no Lite) fica desligado: o Imager não personaliza esta imagem e nada cria usuário no boot.
mkdir -p "${ROOTFS_DIR}/etc/cloud"
touch "${ROOTFS_DIR}/etc/cloud/cloud-init.disabled"

# Tela do primeiro boot limpa como na x86: as mensagens do MA no tty1 (console=tty1 já é o último).
CMDLINE="${ROOTFS_DIR}/boot/firmware/cmdline.txt"
for opt in quiet loglevel=3 systemd.show_status=error; do
	grep -qw -- "$opt" "$CMDLINE" || sed -i "1 s/\$/ $opt/" "$CMDLINE"
done

on_chroot << EOF
set -e
systemctl enable docker.service avahi-daemon.service unattended-upgrades.service apt-daily.timer apt-daily-upgrade.timer \
  minha-automacao-primeiro-boot.service minha-automacao-codigo-console.service minha-automacao-registro.service
systemctl enable NetworkManager-wait-online.service 2>/dev/null || true
# Nada espera teclado: sem o assistente de usuário do Raspberry Pi OS e sem login no tty1 (não há conta com senha;
# o getty apagaria a pergunta do código e o "instalação pronta").
systemctl mask userconfig.service getty@tty1.service
# Sem SSH (como na x86): manutenção pela tela e pelo acesso remoto do MA.
systemctl disable ssh.service 2>/dev/null || true
DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq ssh openssh-server
# Sem senha: root e o usuário que o pi-gen exige ficam bloqueados ('*', sem hash), sem shell e fora do sudo.
usermod -p '*' root
passwd -l root >/dev/null
usermod -p '*' -s /usr/sbin/nologin "${FIRST_USER_NAME}"
passwd -l "${FIRST_USER_NAME}" >/dev/null
gpasswd -d "${FIRST_USER_NAME}" sudo >/dev/null 2>&1 || true
rm -f /etc/sudoers.d/010_pi-nopasswd
# Chave igual em toda máquina não vai: o certificado "snakeoil" (se algum pacote gerou) sai.
rm -f /etc/ssl/private/ssl-cert-snakeoil.key /etc/ssl/certs/ssl-cert-snakeoil.pem
apt-get clean
EOF
