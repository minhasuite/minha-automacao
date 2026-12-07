#!/bin/bash -e
# Estágio do Minha Automação (image/rpi, issues#164): parte do Raspberry Pi OS Lite (stage2 do pi-gen).
if [ ! -d "${ROOTFS_DIR}" ]; then
	copy_previous
fi
