#!/usr/bin/env bash
# Dentro do container do image/rpi/Containerfile (chamado pelo image/rpi/build.sh): stage0–stage2 do pi-gen
# (Raspberry Pi OS Lite) + o estágio do MA (/trab/stage-ma) e a exportação sem loop device (/trab/export-image).
#   /ma    = image/ do repo (só leitura)   /trab = pasta de trabalho (config, stage-ma, saída em out/)
set -euo pipefail
cd /pi-gen
# Só o estágio do MA vira imagem (o stage2 exportaria o Lite puro).
touch stage2/SKIP_IMAGES
# Exportação: os passos 00–03 do pi-gen como estão; prerun, 04 e 05 do MA (sem losetup nem mount).
mkdir -p /trab/export-image
cp -a export-image/00-allow-rerun export-image/01-user-rename export-image/02-set-sources export-image/03-network /trab/export-image/
cp -a /ma/rpi/export-image/. /trab/export-image/
./build.sh -c /trab/config
