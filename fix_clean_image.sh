#!/bin/bash
# Applies review fixes to the clean KickPi K2B Debian 13 image, then re-packs it.
set -euo pipefail
WORKDIR=/mnt/storage/build-debian13
IMG="$WORKDIR/kickpi-k2b-debian13-trixie-clean.img"
MNT=/mnt/deb13_fix
LOOP=""
cleanup() {
  set +e
  for d in run sys proc dev/pts dev; do mountpoint -q "$MNT/$d" && umount -l "$MNT/$d"; done
  mountpoint -q "$MNT" && umount "$MNT"
  rmdir "$MNT" 2>/dev/null
  [ -n "$LOOP" ] && losetup -d "$LOOP"
}
trap cleanup EXIT

# Backup original once
[ -f "$IMG.orig" ] || cp --sparse=always "$IMG" "$IMG.orig"

LOOP=$(losetup --show -Pf "$IMG")
mkdir -p "$MNT"; mount "${LOOP}p1" "$MNT"

# 1. Remove duplicate first-boot ssh keygen (Debian's sshd-keygen.service handles it)
rm -f "$MNT/etc/systemd/system/kickpi-ssh-keygen.service" \
      "$MNT/etc/systemd/system/multi-user.target.wants/kickpi-ssh-keygen.service"

# 2. zramswap: don't 'modprobe -r zram' (zram is built into this kernel)
mkdir -p "$MNT/etc/systemd/system/zramswap.service.d"
cat > "$MNT/etc/systemd/system/zramswap.service.d/builtin-zram.conf" <<'EOF'
[Service]
ExecStop=
ExecReload=
ExecStop=/bin/sh -c 'swapoff /dev/zram0 || true; echo 1 > /sys/block/zram0/reset || true'
EOF

# 3. Wi-Fi module ordering
mkdir -p "$MNT/etc/modprobe.d"
cat > "$MNT/etc/modprobe.d/kickpi-wifi.conf" <<'EOF'
softdep swt6621s_wifi pre: sunxi_rfkill skw_sdio_lite
EOF

# 4. Resize script: only clear the flag on success
cat > "$MNT/usr/local/sbin/kickpi-resize-rootfs.sh" <<'EOF'
#!/bin/bash
set -e
ROOT_PART=$(findmnt -no SOURCE /)
case "$ROOT_PART" in
  /dev/mmcblk*p[0-9]*)
    DISK="${ROOT_PART%p*}"
    PART_NUM="${ROOT_PART##*p}"
    ;;
  /dev/sd[a-z][0-9]*|/dev/vd[a-z][0-9]*)
    DISK="${ROOT_PART%%[0-9]*}"
    PART_NUM="${ROOT_PART##*[!0-9]}"
    ;;
  *)
    rm -f /etc/kickpi-firstboot-resize
    exit 0
    ;;
esac

# growpart exits 1 (NOCHANGE) when already at max size; treat as success
rc=0; growpart "$DISK" "$PART_NUM" || rc=$?
[ "$rc" -le 1 ] || { echo "growpart failed ($rc); will retry next boot" >&2; exit "$rc"; }
resize2fs "$ROOT_PART"
rm -f /etc/kickpi-firstboot-resize
EOF
chmod 755 "$MNT/usr/local/sbin/kickpi-resize-rootfs.sh"

# 5. Apply pending updates
cp -L /etc/resolv.conf "$MNT/etc/resolv.conf"
printf '#!/bin/sh\nexit 101\n' > "$MNT/usr/sbin/policy-rc.d"; chmod +x "$MNT/usr/sbin/policy-rc.d"
for d in dev dev/pts proc sys run; do mount --bind "/$d" "$MNT/$d"; done
chroot "$MNT" /bin/bash -euo pipefail -c '
export DEBIAN_FRONTEND=noninteractive LANG=C LC_ALL=C
apt-get update
apt-get -y upgrade
apt-get -y autoremove --purge
apt-get clean
rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*
'
rm -f "$MNT/usr/sbin/policy-rc.d" "$MNT/etc/resolv.conf"
# keep machine-id empty & no host keys
truncate -s 0 "$MNT/etc/machine-id"; rm -f "$MNT"/etc/ssh/ssh_host_* "$MNT/var/lib/dbus/machine-id"
chroot "$MNT" systemctl daemon-reload 2>/dev/null || true

for d in run sys proc dev/pts dev; do umount "$MNT/$d"; done
umount "$MNT"; rmdir "$MNT"
e2fsck -fn "${LOOP}p1"
losetup -d "$LOOP"; LOOP=""

cd "$WORKDIR"
zstd -T0 -6 -f "$IMG" -o "$IMG.zst"
zstd -t "$IMG.zst"
sha256sum "$(basename "$IMG")" "$(basename "$IMG").zst" > SHA256SUMS
chmod a+rX "$WORKDIR"/*
echo "DONE"
