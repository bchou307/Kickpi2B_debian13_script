# KickPi K2B — Debian 13 (Trixie) Clean Image & Builder Scripts

Minimal, clean **Debian 13 (Trixie) `arm64`** headless system image and image-building scripts for the **KickPi K2B** (Allwinner H618) SBC.

> 面向 **KickPi K2B (Allwinner H618)** 的精简纯净 **Debian 13 (Trixie) arm64** 镜像及构建脚本。镜像文件请前往 [Releases](https://github.com/bchou307/Kickpi2B_debian13_script/releases) 下载。

---

## Download Image / 镜像下载

Pre-built compressed image (`kickpi-k2b-debian13-trixie-clean.img.zst`, ~306 MiB compressed / 2.0 GiB raw) and checksums are available on the **[GitHub Releases](https://github.com/bchou307/Kickpi2B_debian13_script/releases)** page.

Verify integrity after downloading:

```bash
sha256sum -c SHA256SUMS --ignore-missing
```

---

## Image Highlights / 镜像特性

- **OS:** Debian GNU/Linux 13 (`trixie`), `arm64`, minimal headless install (~193 packages, ~427 MiB used)
- **Kernel & Hardware:** Vendor kernel `5.4.125` with KickPi K2B DTB overlays (including `kickpi-k2b-sd-50mhz-overlay.dtbo`)
- **Wi-Fi Ready:** `NetworkManager` + `wpasupplicant` with `sunxi_rfkill`, `skw_sdio_lite`, `swt6621s_wifi` modules, `modprobe` `softdep` ordering, and powersave / random-MAC stability overrides
- **First-Boot Ready:**
  - Empty `/etc/machine-id` and no pre-baked SSH host keys (unique keys generated on first boot)
  - Automatic root partition & ext4 filesystem expansion (`kickpi-resize-rootfs.service`)
- **Flash-Friendly & Tuning:**
  - `zram-tools` swap (`zstd`, 50% RAM, builtin-zram service override)
  - `systemd-journald` capped at `50M` / `14day`
  - `ext4` mounted with `defaults,noatime,commit=600,errors=remount-ro`
  - `chrony` time synchronization, `en_US.UTF-8` locale, `UTC` timezone
- **APT Sources:** HTTPS `deb822` config (`/etc/apt/sources.list.d/debian.sources`) with `main contrib non-free-firmware`, `trixie`, `trixie-updates`, and `trixie-security` (`Install-Recommends` disabled)

---

## Flashing to SD Card / 刷写到 TF 卡

### Linux / macOS

Decompress and flash directly to your SD card (replace `/dev/sdX` with your actual SD card device):

```bash
zstdcat kickpi-k2b-debian13-trixie-clean.img.zst | sudo dd of=/dev/sdX bs=4M status=progress conv=fsync
```

### Windows

1. Decompress `kickpi-k2b-debian13-trixie-clean.img.zst` (using 7-Zip / PeaZip / `zstd`).
2. Flash the `.img` file using **BalenaEtcher**, **Rufus**, or **Raspberry Pi Imager** (Use custom image).

---

## Default Credentials & First Login / 默认账号

- **Hostname:** `kickpi-k2b`
- **Root:** `root` / `kickpi`
- **User (sudo):** `kickpi` / `kickpi`

SSH password and root login are enabled by default for headless setup (`/etc/ssh/sshd_config.d/99-kickpi-default.conf`).

**Recommended after first login:**

```bash
passwd
sudo passwd root
# Connect to Wi-Fi if needed:
sudo nmcli device wifi connect "<SSID>" password "<PASSWORD>"
# After adding your SSH public key, harden SSH:
sudo rm /etc/ssh/sshd_config.d/99-kickpi-default.conf
sudo systemctl reload ssh
```

---

## Repository Contents / 仓库说明

| File | Description |
|---|---|
| `resume_clean_debian13.sh` | Main chroot customization & packaging script. Expects an existing base image containing the debootstrap rootfs, KickPi K2B bootloader, kernel `5.4.125`, and DTB overlays. |
| `fix_clean_image.sh` | Post-build fixes (removes duplicate SSH keygen unit, adds builtin-zram stop override, Wi-Fi module `softdep`, retry-safe rootfs resize script, runs `apt-get upgrade`, and repacks `.img.zst` + `SHA256SUMS`). |
| `SHA256SUMS` | SHA-256 checksums for the published clean image and `.zst` archive. |
| `LICENSE` | GNU General Public License v3.0. |

> **Note for builders:** `resume_clean_debian13.sh` defaults to `WORKDIR=/mnt/storage/build-debian13` and copies two NetworkManager Wi-Fi override configs from `/etc/NetworkManager/conf.d/` on the build host. Adjust paths as needed when reusing on another machine.

---

## License

Licensed under the [GNU General Public License v3.0](LICENSE).
