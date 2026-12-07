#!/bin/bash -e
# Fim da imagem do Raspberry Pi (image/rpi, issues#164): o 05-finalise do pi-gen (commit fixado no
# image/rpi/Containerfile) até a limpeza do rootfs; depois, no lugar do fstrim/losetup, a conferência de segurança
# comum às duas imagens (image/mkosi/conferencia-seguranca.sh), o disco por montar-disco.sh, o .img.xz com os
# SHA-256 e os campos do Raspberry Pi Imager (<nome>.os.json).
IMG_FILE="${STAGE_WORK_DIR}/${IMG_FILENAME}${IMG_SUFFIX}.img"
OS_JSON_FILE="${DEPLOY_DIR}/${IMG_FILENAME}${IMG_SUFFIX}.os.json"
DOWNLOAD_FILE="${DEPLOY_DIR}/${IMG_FILENAME}${IMG_SUFFIX}.img.xz"

on_chroot <<- EOF
	update-initramfs -k all -c
	if hash hardlink 2>/dev/null; then
		hardlink -t /usr/share/doc
	fi
	if [ -f /usr/lib/systemd/system/apt-listchanges.service ]; then
		python3 -m apt_listchanges.populate_database --profile apt
		systemctl disable apt-listchanges.timer
	fi
	install -m 755 -o systemd-timesync -g systemd-timesync -d /var/lib/systemd/timesync
	install -m 644 -o systemd-timesync -g systemd-timesync /dev/null /var/lib/systemd/timesync/clock
EOF

if [ -f "${ROOTFS_DIR}/etc/initramfs-tools/update-initramfs.conf" ]; then
	sed -i 's/^update_initramfs=.*/update_initramfs=yes/' "${ROOTFS_DIR}/etc/initramfs-tools/update-initramfs.conf"
	sed -i 's/^MODULES=.*/MODULES=dep/' "${ROOTFS_DIR}/etc/initramfs-tools/initramfs.conf"
fi

rm -f "${ROOTFS_DIR}/usr/bin/qemu-arm-static"
if [ "${USE_QEMU}" != "1" ] && [ -e "${ROOTFS_DIR}/etc/ld.so.preload.disabled" ]; then
	mv "${ROOTFS_DIR}/etc/ld.so.preload.disabled" "${ROOTFS_DIR}/etc/ld.so.preload"
fi
rm -f "${ROOTFS_DIR}/etc/network/interfaces.dpkg-old" "${ROOTFS_DIR}/etc/apt/sources.list~" "${ROOTFS_DIR}/etc/apt/trusted.gpg~"
rm -f "${ROOTFS_DIR}/etc/passwd-" "${ROOTFS_DIR}/etc/group-" "${ROOTFS_DIR}/etc/shadow-" "${ROOTFS_DIR}/etc/gshadow-"
rm -f "${ROOTFS_DIR}/etc/subuid-" "${ROOTFS_DIR}/etc/subgid-"
rm -f "${ROOTFS_DIR}"/var/cache/debconf/*-old "${ROOTFS_DIR}"/var/lib/dpkg/*-old
rm -f "${ROOTFS_DIR}"/usr/share/icons/*/icon-theme.cache
rm -f "${ROOTFS_DIR}/var/lib/dbus/machine-id"
echo "uninitialized" > "${ROOTFS_DIR}/etc/machine-id"
ln -nsf /proc/mounts "${ROOTFS_DIR}/etc/mtab"
find "${ROOTFS_DIR}/var/log/" -type f -exec cp /dev/null {} \;
rm -f "${ROOTFS_DIR}/root/.vnc/private.key" "${ROOTFS_DIR}/etc/vnc/updateid"

update_issue "$(basename "${EXPORT_DIR}")"
install -m 644 "${ROOTFS_DIR}/etc/rpi-issue" "${ROOTFS_DIR}/boot/firmware/issue.txt"
if ! [ -L "${ROOTFS_DIR}/boot/issue.txt" ]; then
	ln -s firmware/issue.txt "${ROOTFS_DIR}/boot/issue.txt"
fi

# proc, dev, sys, run e tmp do on_chroot saem antes de copiar o rootfs para o disco.
unmount "${ROOTFS_DIR}"

mkdir -p "${DEPLOY_DIR}"
bash "${MA_IMAGE_DIR}/mkosi/conferencia-seguranca.sh" "${ROOTFS_DIR}" "${DEPLOY_DIR}/conferencia-seguranca.txt"
bash "${MA_IMAGE_DIR}/rpi/montar-disco.sh" "${ROOTFS_DIR}" "${IMG_FILE}" "$(cat "${STAGE_WORK_DIR}/disk-id")"

# Uma passada no .img: SHA-256 do bruto (extract_sha256 do Imager) e do .img.xz (image_download_sha256).
rm -f "${DOWNLOAD_FILE}" "${STAGE_WORK_DIR}/sha.fifo"
mkfifo "${STAGE_WORK_DIR}/sha.fifo"
sha256sum < "${STAGE_WORK_DIR}/sha.fifo" | cut -d' ' -f1 > "${STAGE_WORK_DIR}/raw.sha256" &
pid=$!
(
	set -o pipefail
	tee "${STAGE_WORK_DIR}/sha.fifo" < "${IMG_FILE}" \
		| xz --compress --threads 0 --memlimit-compress=50% -"${COMPRESSION_LEVEL}" --stdout > "${DOWNLOAD_FILE}"
)
wait "$pid"
rm -f "${STAGE_WORK_DIR}/sha.fifo"
(cd "${DEPLOY_DIR}" && sha256sum "$(basename "${DOWNLOAD_FILE}")" > "$(basename "${DOWNLOAD_FILE}").sha256")

cat > "${OS_JSON_FILE}" <<- EOF
	{
	  "image_filename": "$(basename "${DOWNLOAD_FILE}")",
	  "release_date": "${IMG_DATE}",
	  "extract_size": $(stat -c %s "${IMG_FILE}"),
	  "extract_sha256": "$(cat "${STAGE_WORK_DIR}/raw.sha256")",
	  "image_download_size": $(stat -c %s "${DOWNLOAD_FILE}"),
	  "image_download_sha256": "$(cut -d' ' -f1 "${DOWNLOAD_FILE}.sha256")"
	}
EOF
# O .img bruto é grande e não sai daqui (o term do pi-gen procuraria loop device nele).
rm -f "${IMG_FILE}" "${STAGE_WORK_DIR}/raw.sha256"
