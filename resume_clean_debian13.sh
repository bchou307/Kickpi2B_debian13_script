#!/bin/bash
set -euo pipefail

WORKDIR=/mnt/storage/build-debian13
OLD_IMG="${WORKDIR}/kickpi-k2b-debian13-trixie.img"
IMG="${WORKDIR}/kickpi-k2b-debian13-trixie-clean.img"
IMG_ZST="${IMG}.zst"
MNT=/mnt/deb13_build
LOG="${WORKDIR}/build_clean.log"
DONE_FLAG="${WORKDIR}/build_clean.done"

exec > >(tee "$LOG") 2>&1

LOOP=""
cleanup() {
  set +e
  for d in run sys proc dev/pts dev; do
    mountpoint -q "${MNT}/${d}" && umount -l "${MNT}/${d}"
  done
  mountpoint -q "$MNT" && umount "$MNT"
  rmdir "$MNT" 2>/dev/null || true
  if [ -n "$LOOP" ]; then
    losetup -d "$LOOP" 2>/dev/null || true
  fi
}
trap cleanup EXIT

echo "=== [1/6] ATTACH EXISTING DEBOOTSTRAP IMAGE & CLEAN PERSONAL REMNANTS ==="
date '+%F %T'
rm -f "$DONE_FLAG" "$IMG_ZST" "${WORKDIR}/SHA256SUMS"
if [ -f "$OLD_IMG" ] && [ ! -f "$IMG" ]; then
  mv "$OLD_IMG" "$IMG"
fi
[ -f "$IMG" ]

LOOP=$(losetup --show -Pf "$IMG")
echo "LOOP=$LOOP"
NEW_UUID=$(blkid -s UUID -o value "${LOOP}p1")
echo "ROOT_UUID=$NEW_UUID"

mkdir -p "$MNT"
mount "${LOOP}p1" "$MNT"

# Sanity check: verify debootstrap base & hardware base exist
test -L "${MNT}/lib"
test -f "${MNT}/boot/vmlinuz-5.4.125"
test -f "${MNT}/boot/dtb/sunxi/overlay/kickpi-k2b-sd-50mhz-overlay.dtbo"
test -d "${MNT}/usr/lib/modules/5.4.125"
echo "Base & hardware check: OK"

# Remove personal /mnt/storage mountpoint if created earlier
rmdir "${MNT}/mnt/storage" 2>/dev/null || true

# Clean hostname / hosts / fstab / autoEnv
echo "kickpi-k2b" > "${MNT}/etc/hostname"
cat <<'HOSTSEOF' > "${MNT}/etc/hosts"
127.0.0.1   localhost
127.0.1.1   kickpi-k2b

::1         localhost ip6-localhost ip6-loopback
ff02::1     ip6-allnodes
ff02::2     ip6-allrouters
HOSTSEOF

cat <<FSTABEOF > "${MNT}/etc/fstab"
# <file system>                           <mount point>  <type>  <options>                                     <dump> <pass>
UUID=${NEW_UUID}                          /              ext4    defaults,noatime,commit=600,errors=remount-ro 0      1
tmpfs                                     /tmp           tmpfs   defaults,nosuid                               0      0
FSTABEOF

cat <<AUTOENVEOF > "${MNT}/boot/autoEnv"
rootdev=UUID=${NEW_UUID}
rootfstype=ext4
AUTOENVEOF

# Fix APT sources: use HTTP temporarily until ca-certificates is installed
rm -f "${MNT}/etc/apt/sources.list"
mkdir -p "${MNT}/etc/apt/sources.list.d" "${MNT}/etc/apt/apt.conf.d"
cat <<'APTEOF' > "${MNT}/etc/apt/sources.list.d/debian.sources"
Types: deb
URIs: http://deb.debian.org/debian
Suites: trixie trixie-updates
Components: main contrib non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: http://deb.debian.org/debian-security
Suites: trixie-security
Components: main contrib non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
APTEOF

cat <<'NOREC' > "${MNT}/etc/apt/apt.conf.d/99-norecommends"
APT::Install-Recommends "false";
APT::Install-Suggests "false";
NOREC

cat <<'POLICY' > "${MNT}/usr/sbin/policy-rc.d"
#!/bin/sh
exit 101
POLICY
chmod +x "${MNT}/usr/sbin/policy-rc.d"

cp -L /etc/resolv.conf "${MNT}/etc/resolv.conf"

for d in dev dev/pts proc sys run; do
  mount --bind "/${d}" "${MNT}/${d}"
done

echo "=== [2/6] INSTALL MINIMAL CLEAN DEBIAN 13 PACKAGES ==="
chroot "$MNT" /bin/bash -euo pipefail -c '
export DEBIAN_FRONTEND=noninteractive
export PATH=/usr/sbin:/usr/bin:/sbin:/bin

apt-get update
apt-get install -y --no-install-recommends \
  systemd-sysv dbus udev kmod locales tzdata ca-certificates sudo chrony \
  openssh-server network-manager wpasupplicant rfkill iw iproute2 iputils-ping \
  parted e2fsprogs zram-tools cloud-guest-utils vim-tiny

# Switch APT sources to HTTPS now that ca-certificates is installed, and verify
sed -i "s|http://deb.debian.org|https://deb.debian.org|g" /etc/apt/sources.list.d/debian.sources
apt-get update

# Locale & UTC timezone
sed -i "s/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/" /etc/locale.gen
locale-gen
printf "LANG=en_US.UTF-8\n" > /etc/default/locale
ln -sf /usr/share/zoneinfo/UTC /etc/localtime
echo "UTC" > /etc/timezone

depmod -a 5.4.125

# Enable core services & mask non-existent ttyS0 getty
systemctl enable ssh NetworkManager chrony zramswap
systemctl mask serial-getty@ttyS0.service
'

echo "=== [3/6] CONFIGURE GENERIC HARDWARE, NETWORK, FIRSTBOOT & DEFAULT USERS ==="
# Hardware Wi-Fi kernel modules
mkdir -p "${MNT}/etc/modules-load.d"
cat <<'MODEOF' > "${MNT}/etc/modules-load.d/kickpi-hardware.conf"
sunxi_rfkill
skw_sdio_lite
swt6621s_wifi
MODEOF

# Journald size cap (protect eMMC/SD flash)
mkdir -p "${MNT}/etc/systemd/journald.conf.d"
cat <<'JEOF' > "${MNT}/etc/systemd/journald.conf.d/size-limit.conf"
[Journal]
SystemMaxUse=50M
MaxRetentionSec=14day
JEOF

# ZRAM swap (zstd 50%)
cat <<'ZRAMEOF' > "${MNT}/etc/default/zramswap"
ALGO=zstd
PERCENT=50
PRIORITY=100
ZRAMEOF

# NetworkManager generic stability tweaks (NO personal Wi-Fi profiles)
mkdir -p "${MNT}/etc/NetworkManager/conf.d" "${MNT}/etc/NetworkManager/system-connections"
rm -rf "${MNT}/etc/NetworkManager/system-connections/"*
cp -a /etc/NetworkManager/conf.d/10-override-wifi-random-mac-disable.conf "${MNT}/etc/NetworkManager/conf.d/"
cp -a /etc/NetworkManager/conf.d/20-override-wifi-powersave-disable.conf "${MNT}/etc/NetworkManager/conf.d/"

cat <<'IFACEEOF' > "${MNT}/etc/network/interfaces"
source /etc/network/interfaces.d/*
auto lo
iface lo inet loopback
IFACEEOF

# First-boot unique SSH host key generation service
cat <<'SSHKEYSVC' > "${MNT}/etc/systemd/system/kickpi-ssh-keygen.service"
[Unit]
Description=Generate unique SSH host keys on first boot
Before=ssh.service
ConditionPathExists=!/etc/ssh/ssh_host_ed25519_key

[Service]
Type=oneshot
ExecStart=/usr/bin/ssh-keygen -A
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
SSHKEYSVC

# First-boot rootfs auto-resize script & service
cat <<'RESIZESCRIPT' > "${MNT}/usr/local/sbin/kickpi-resize-rootfs.sh"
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

growpart "$DISK" "$PART_NUM" || true
resize2fs "$ROOT_PART" || true
rm -f /etc/kickpi-firstboot-resize
RESIZESCRIPT
chmod 755 "${MNT}/usr/local/sbin/kickpi-resize-rootfs.sh"

cat <<'RESIZESVC' > "${MNT}/etc/systemd/system/kickpi-resize-rootfs.service"
[Unit]
Description=Expand root filesystem on first boot
After=local-fs.target
ConditionPathExists=/etc/kickpi-firstboot-resize

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/kickpi-resize-rootfs.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
RESIZESVC

touch "${MNT}/etc/kickpi-firstboot-resize"
chroot "$MNT" systemctl enable kickpi-ssh-keygen.service kickpi-resize-rootfs.service

# Generic default user: root (kickpi) + kickpi (kickpi, sudo)
chroot "$MNT" /bin/bash -euo pipefail -c '
echo "root:kickpi" | chpasswd
if ! id kickpi >/dev/null 2>&1; then
  useradd -m -u 1000 -G sudo,users,netdev -s /bin/bash kickpi
fi
echo "kickpi:kickpi" | chpasswd
'

# Allow initial SSH login with default credentials (document to harden after first login)
mkdir -p "${MNT}/etc/ssh/sshd_config.d"
cat <<'SSHEOF' > "${MNT}/etc/ssh/sshd_config.d/99-kickpi-default.conf"
# Default settings for first-time headless setup.
# Recommended after first login: change passwords, add SSH keys, and set PermitRootLogin no.
PermitRootLogin yes
PasswordAuthentication yes
PubkeyAuthentication yes
SSHEOF

echo "=== [4/6] CLEANUP, PRIVACY AUDIT & IMAGE STATS ==="
rm -f "${MNT}/usr/sbin/policy-rc.d"
rm -f "${MNT}/etc/ssh/ssh_host_"*
rm -f "${MNT}/etc/resolv.conf"
rm -f "${MNT}/var/lib/dbus/machine-id"
truncate -s 0 "${MNT}/etc/machine-id"
rm -f "${MNT}/root/.bash_history"

chroot "$MNT" /bin/bash -c 'apt-get autoremove -y --purge && apt-get clean && rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*'

echo "--- Privacy Audit (must be empty) ---"
grep -rnE "${PRIVACY_PATTERN:-__set_PRIVACY_PATTERN__}" "${MNT}/etc" "${MNT}/home" "${MNT}/root" 2>/dev/null || echo "PRIVACY_AUDIT_CLEAN"

echo "--- OS Release & Package Count ---"
cat "${MNT}/etc/os-release" | grep -E "^(PRETTY_NAME|VERSION_CODENAME)="
echo "Installed packages: $(chroot "$MNT" dpkg-query -f '.\n' -W | wc -l)"
df -h "$MNT"
ls -la "${MNT}/boot/dtb/sunxi/overlay/"

echo "=== [5/6] UNMOUNT & FSCK ==="
for d in run sys proc dev/pts dev; do
  umount "${MNT}/${d}"
done
umount "$MNT"
rmdir "$MNT"

e2fsck -fn "${LOOP}p1"
losetup -d "$LOOP"
LOOP=""

echo "=== [6/6] COMPRESS (.zst), DROP_CACHES VERIFY & SHA256 ==="
zstd -T0 -6 -f "$IMG" -o "$IMG_ZST"
sync
echo 3 > /proc/sys/vm/drop_caches
zstd -t -v "$IMG_ZST"

# Remove old personal build script/log so build dir is clean
rm -f "${WORKDIR}/build_debian13.sh" "${WORKDIR}/build.log"

cd "$WORKDIR"
sha256sum "$(basename "$IMG")" "$(basename "$IMG_ZST")" > SHA256SUMS
chmod -R a+rX "$WORKDIR"
sync

echo "=== CLEAN BUILD COMPLETE ==="
ls -lh "$WORKDIR"
cat "${WORKDIR}/SHA256SUMS"
date '+%F %T'
echo "0" > "$DONE_FLAG"
