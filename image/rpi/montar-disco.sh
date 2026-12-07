#!/usr/bin/env bash
# Disco do Raspberry Pi a partir do rootfs pronto, SEM loop device e sem mount (image/rpi, issues#164): o
# export-image do pi-gen usa losetup + mount, que o podman sem root do runner não tem. Aqui cada partição nasce num
# arquivo (FAT32 com mtools; ext4 com mke2fs -d) e vai para o lugar com dd. Mesmo layout do pi-gen: MBR, partição 1
# FAT32 "bootfs" de 512 MiB (/boot/firmware), partição 2 ext4 "rootfs" do tamanho do conteúdo + folga (o Raspberry
# Pi OS cresce até o fim do disco no primeiro boot), alinhadas em 8 MiB, PARTUUID = <id do disco>-01/-02.
#
#   montar-disco.sh <rootfs> <saida.img> <id do disco, 8 hex>
set -euo pipefail
ROOTFS="${1:?uso: montar-disco.sh <rootfs> <saida.img> <id>}"
IMG="${2:?uso: montar-disco.sh <rootfs> <saida.img> <id>}"
ID="${3:?uso: montar-disco.sh <rootfs> <saida.img> <id>}"
[[ "$ID" =~ ^[0-9a-f]{8}$ ]] || { echo "montar-disco: id do disco inválido: $ID" >&2; exit 2; }
[ -d "$ROOTFS/boot/firmware" ] || { echo "montar-disco: $ROOTFS não tem boot/firmware" >&2; exit 2; }
for c in mkfs.vfat mcopy mke2fs sfdisk; do command -v "$c" >/dev/null || { echo "montar-disco: falta $c" >&2; exit 2; }; done

TRAB=$(mktemp -d "$(dirname "$IMG")/disco.XXXXXX")
trap 'rm -rf "$TRAB"' EXIT

MIB=$((1024 * 1024))
ALIGN=$((8 * MIB))
BOOT_SIZE=$((512 * MIB))
alinhar() { echo $(( ($1 + ALIGN - 1) / ALIGN * ALIGN )); }

# Raiz sem o conteúdo da partição de boot e sem o cache do apt (cópia por hardlink: não ocupa espaço).
STAGING="$TRAB/raiz"
cp -alx "$ROOTFS" "$STAGING"
find "$STAGING/boot/firmware" -mindepth 1 -delete
[ -d "$STAGING/var/cache/apt/archives" ] && find "$STAGING/var/cache/apt/archives" -mindepth 1 -delete
ROOT_SIZE=$(du -x --apparent-size -s --block-size=1 "$STAGING" | cut -f1)
ROOT_MARGIN=$(( ROOT_SIZE / 5 + 200 * MIB ))

BOOT_START=$ALIGN
BOOT_PART=$(alinhar "$BOOT_SIZE")
ROOT_START=$(( BOOT_START + BOOT_PART ))
ROOT_PART=$(alinhar $(( ROOT_SIZE + ROOT_MARGIN )))
IMG_SIZE=$(( ROOT_START + ROOT_PART ))

# Partição 1: FAT32 "bootfs" (o mesmo rótulo do pi-gen) com o /boot/firmware inteiro.
truncate -s "$BOOT_PART" "$TRAB/boot.img"
mkfs.vfat -n bootfs -F 32 -s 1 "$TRAB/boot.img" >/dev/null 2>&1 # avisa do rótulo em minúscula, como no pi-gen
find "$ROOTFS/boot/firmware" -mindepth 1 -maxdepth 1 -print0 | xargs -0 -r -I{} mcopy -s -p -m -Q -i "$TRAB/boot.img" {} ::/

# Partição 2: ext4 "rootfs" sem 64bit e sem huge_file (compatível com gravadores antigos, como o pi-gen).
truncate -s "$ROOT_PART" "$TRAB/root.img"
mke2fs -q -t ext4 -b 4096 -L rootfs -O ^64bit,^huge_file -d "$STAGING" "$TRAB/root.img"
rm -rf "$STAGING"

# Disco: MBR com o id (PARTUUID), as duas partições e o stub que para se alguém der boot por BIOS (o parted antigo
# do primeiro boot reescreveria um MBR zerado com outro id, quebrando o PARTUUID; ver o export-image do pi-gen).
rm -f "$IMG"
truncate -s "$IMG_SIZE" "$IMG"
sfdisk -q "$IMG" <<TAB
label: dos
label-id: 0x$ID
unit: sectors

start=$(( BOOT_START / 512 )), size=$(( BOOT_PART / 512 )), type=c
start=$(( ROOT_START / 512 )), size=$(( ROOT_PART / 512 )), type=83
TAB
printf '\xfa\xf4\xeb\xfd' | dd of="$IMG" conv=notrunc status=none
dd if="$TRAB/boot.img" of="$IMG" bs=1M seek=$(( BOOT_START / MIB )) conv=notrunc,sparse status=none
dd if="$TRAB/root.img" of="$IMG" bs=1M seek=$(( ROOT_START / MIB )) conv=notrunc,sparse status=none
echo "disco: $(basename "$IMG") $(( IMG_SIZE / MIB )) MiB (boot $(( BOOT_PART / MIB )) MiB, raiz $(( ROOT_PART / MIB )) MiB, id $ID)"
