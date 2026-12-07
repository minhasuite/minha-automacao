#!/bin/bash -e
# PARTUUID sem ler o .img (ainda não existe): o id do disco (MBR) é sorteado aqui e o montar-disco.sh grava o mesmo.
IMGID=00000000
while [ "$IMGID" = 00000000 ]; do IMGID=$(od -An -N4 -tx4 /dev/urandom | tr -d ' \n'); done
echo "$IMGID" > "${STAGE_WORK_DIR}/disk-id"

sed -i "s/BOOTDEV/PARTUUID=${IMGID}-01/" "${ROOTFS_DIR}/etc/fstab"
sed -i "s/ROOTDEV/PARTUUID=${IMGID}-02/" "${ROOTFS_DIR}/etc/fstab"
sed -i "s/ROOTDEV/PARTUUID=${IMGID}-02/" "${ROOTFS_DIR}/boot/firmware/cmdline.txt"
