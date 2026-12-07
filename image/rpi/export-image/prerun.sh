#!/bin/bash -e
# Exportação do pi-gen sem loop device (image/rpi, issues#164). O prerun original cria o .img, faz losetup e monta as
# partições (o podman sem root do runner não deixa). Aqui o rootfs do estágio só vira uma pasta; os passos 00–03 do
# pi-gen rodam nela como sempre, e o 04/05 daqui sorteiam o id do disco e montam o disco com montar-disco.sh.
rm -rf "${ROOTFS_DIR}"
mkdir -p "${ROOTFS_DIR}"
rsync -aHAXx --numeric-ids --exclude var/cache/apt/archives "${EXPORT_ROOTFS_DIR}/" "${ROOTFS_DIR}/"
