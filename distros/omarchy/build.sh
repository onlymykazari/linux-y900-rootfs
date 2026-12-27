#!/usr/bin/env bash
# Native ARM64 builder for Y900 (TB522FU) Omarchy 4 rootfs tarball.
# Does NOT include proprietary Lenovo vendor firmware (overlay locally via common/scripts/pack-image.sh).
#
# Usage (as root on aarch64):
#   sudo bash distros/omarchy/build.sh [OUT_DIR]
set -euo pipefail

[[ "$(id -u)" -eq 0 ]] || { echo "must run as root" >&2; exit 1; }
ARCH="$(uname -m)"
[[ "$ARCH" == "aarch64" ]] || { echo "expected aarch64 runner, got $ARCH" >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
OUT_DIR="${1:-$REPO_ROOT/out}"
mkdir -p "$OUT_DIR"

WORK="$(mktemp -d /tmp/y900-omarchy-build.XXXXXX)"
ROOTFS="$WORK/rootfs"
mkdir -p "$ROOTFS"

cleanup() {
  for mp in dev/pts dev proc sys; do
    if mountpoint -q "$ROOTFS/$mp" 2>/dev/null; then
      umount -lf "$ROOTFS/$mp" || true
    fi
  done
  if mountpoint -q "$ROOTFS" 2>/dev/null; then
    umount -lf "$ROOTFS" || true
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT

echo "=== [1/6] Download Arch Linux ARM base ==="
BASE_TAR="$WORK/ArchLinuxARM-aarch64-latest.tar.gz"
curl --http1.1 -fL --retry 5 --retry-delay 3 \
  -o "$BASE_TAR" \
  "http://os.archlinuxarm.org/os/ArchLinuxARM-aarch64-latest.tar.gz"

echo "=== [2/6] Extract base & layer common TB522FU configs ==="
tar -xzf "$BASE_TAR" -C "$ROOTFS" --numeric-owner --same-owner
chown 0:0 "$ROOTFS"
chmod 755 "$ROOTFS"
cp -a --no-preserve=ownership "$REPO_ROOT/common/overlay/." "$ROOTFS/"
cp -a --no-preserve=ownership "$REPO_ROOT/common/system/." "$ROOTFS/"
chmod 0600 "$ROOTFS/etc/NetworkManager/system-connections/y900-usb-ncm.nmconnection"
chmod 0755 \
  "$ROOTFS/usr/local/sbin/y900-usb-gadget-setup" \
  "$ROOTFS/usr/lib/systemd/system-sleep/00-y900-ath12k-sleep"
mkdir -p "$ROOTFS/usr/lib/modules" "$ROOTFS/etc" "$ROOTFS/usr/share/omarchy-platform" "$ROOTFS/usr/local/share/y900-omarchy"

printf 'board=lenovo-tb522fu\nroot=arch\n' > "$ROOTFS/etc/y900-arch-root"

# Default root password is "arch"; change immediately after first login.
HASH="$(openssl passwd -6 -salt y900 arch)"
awk -F: -v h="$HASH" 'BEGIN{OFS=":"} $1=="root"{$2=h} {print}' "$ROOTFS/etc/shadow" > "$WORK/shadow.new"
chmod 600 "$WORK/shadow.new"
mv "$WORK/shadow.new" "$ROOTFS/etc/shadow"

echo "=== [3/6] Layer Omarchy 4 pacman/platform files ==="
cp -a --no-preserve=ownership "$SCRIPT_DIR/." "$ROOTFS/usr/local/share/y900-omarchy/"
install -m 0644 -o root -g root "$SCRIPT_DIR/etc/pacman.d/tb522fu-omarchy.conf" "$ROOTFS/etc/pacman.d/tb522fu-omarchy.conf"
install -m 0644 -o root -g root "$SCRIPT_DIR/etc/pacman.d/mirrorlist.omarchy" "$ROOTFS/etc/pacman.d/mirrorlist"
install -m 0644 -o root -g root "$SCRIPT_DIR/etc/pacman.conf.y900" "$ROOTFS/etc/pacman.conf"
install -m 0644 -o root -g root "$SCRIPT_DIR/platform/displays.conf" "$ROOTFS/usr/share/omarchy-platform/displays.conf"

# First-boot helper for creating the daily user & running omarchy-provision-user.
cat > "$ROOTFS/usr/local/sbin/y900-omarchy-firstboot" <<'FB_EOF'
#!/usr/bin/env bash
set -euo pipefail
USER_NAME="${1:?usage: $0 <username>}"
if ! id "$USER_NAME" >/dev/null 2>&1; then
  useradd -m -G wheel,video,input,audio,render -s /bin/bash "$USER_NAME"
  echo "Set password for $USER_NAME:"
  passwd "$USER_NAME"
fi
cp -af /etc/skel/. "/home/$USER_NAME/"
chown -R "$USER_NAME:$USER_NAME" "/home/$USER_NAME"
su - "$USER_NAME" -c 'OMARCHY_PATH=/usr/share/omarchy /usr/bin/omarchy-provision-user --force --first-install'
install -d -m 0755 -o "$USER_NAME" -g "$USER_NAME" "/home/$USER_NAME/.config/hypr"
cp -f /usr/local/share/y900-omarchy/config/hypr/*.lua "/home/$USER_NAME/.config/hypr/"
chown "$USER_NAME:$USER_NAME" "/home/$USER_NAME/.config/hypr"/*.lua
omarchy-system-login "$USER_NAME"
FB_EOF
chmod 0755 "$ROOTFS/usr/local/sbin/y900-omarchy-firstboot"

echo "=== [4/6] Chroot install Omarchy 4 packages ==="
mount --bind "$ROOTFS" "$ROOTFS"
mount --bind /dev "$ROOTFS/dev"
mount -t devpts devpts "$ROOTFS/dev/pts"
mount -t proc proc "$ROOTFS/proc"
mount -t sysfs sysfs "$ROOTFS/sys"
rm -f "$ROOTFS/etc/resolv.conf"
cp /etc/resolv.conf "$ROOTFS/etc/resolv.conf"

chroot "$ROOTFS" /bin/bash -euo pipefail -c '
  export OMARCHY_PATH=/usr/share/omarchy
  # Disable Landlock sandbox and CheckSpace inside CI container chroot; real pacman.conf + IgnorePkg are restored at the end.
  sed -i "s/^CheckSpace/# CheckSpace/" /etc/pacman.conf
  sed -i "s/^DownloadUser = alpm$/# DownloadUser = alpm\nDisableSandbox/" /etc/pacman.conf
  # Allow initial mesa/vulkan-freedreno/ppd/upower installation on empty rootfs; block only incompatible packages.
  cat > /etc/pacman.d/tb522fu-omarchy.conf <<'IGN_EOF'
[options]
IgnorePkg = linux-aarch64 linux-firmware-qcom linux-firmware-atheros ath12k-board-fallback kernel-modules-hook omarchy-power-profiles-daemon omarchy-boot-secure
IGN_EOF

  pacman-key --init
  pacman-key --populate archlinuxarm
  pacman-key --recv-keys F0134EE680CAC571
  pacman-key --lsign-key F0134EE680CAC571

  # Remove stock Arch kernel if present (Y900 uses boot_b v4 image).
  if pacman -Q linux-aarch64 >/dev/null 2>&1; then
    pacman -Rdd --noconfirm linux-aarch64 || true
  fi

  pacman -Syu --disable-download-timeout --noconfirm --ask 4
  pacman -S --disable-download-timeout --needed --noconfirm omarchy-keyring
  pacman -S --disable-download-timeout --needed --noconfirm omarchy-settings
  pacman -S --disable-download-timeout --needed --noconfirm --ask 4 omarchy omarchy-nvim maplemono-nf-cn-basic pipewire-jack

  mapfile -t excludes < <(sed -e "s/[[:space:]]*#.*$//" -e "/^[[:space:]]*$/d" /usr/local/share/y900-omarchy/packages/exclude.list)
  mapfile -t defaults < <(omarchy-pkg-defaults aarch64)
  filtered=()
  for p in "${defaults[@]}"; do
    skip=0
    for ex in "${excludes[@]}"; do
      [[ "$p" == "$ex" ]] && { skip=1; break; }
    done
    (( skip )) || filtered+=("$p")
  done
  mapfile -t extras < <(sed -e "s/[[:space:]]*#.*$//" -e "/^[[:space:]]*$/d" /usr/local/share/y900-omarchy/packages/y900-extras.list)

  if (( ${#filtered[@]} > 0 )); then
    pacman -S --disable-download-timeout --needed --noconfirm --ask 4 "${filtered[@]}"
  fi
  if (( ${#extras[@]} > 0 )); then
    pacman -S --disable-download-timeout --needed --noconfirm "${extras[@]}"
  fi

  # Pre-configure UFW rules for SSH + USB NCM fallback before enabling.
  if command -v ufw >/dev/null 2>&1; then
    ufw allow 22/tcp comment allow-ssh || true
    ufw allow in on usb0 comment allow-usb-ncm || true
    sed -i "s/^ENABLED=.*/ENABLED=yes/" /etc/ufw/ufw.conf || true
  fi

  systemctl enable \
    cups.socket cups.path avahi-daemon.service docker.socket \
    systemd-resolved.service NetworkManager.service \
    power-profiles-daemon.service systemd-oomd.service \
    sshd.service bluetooth.service serial-getty@ttyGS0.service \
    y900-usb-gadget.service zram-swap.service ufw.service \
    y900-reboot-self.service
  systemctl mask NetworkManager-wait-online.service linux-modules-cleanup.service
  # Prevent plymouthd from blocking boot on console=ttyGS0 when USB serial host DTR is absent.
  systemctl mask plymouth-start.service plymouth-read-write.service plymouth-quit.service plymouth-quit-wait.service
  systemctl disable getty@tty1.service || true
  systemctl disable omarchy-shutdown-ramfs.timer || true

  install -d -m 0755 /etc/systemd/system/omarchy-shutdown-ramfs.timer.d
  printf "[Unit]\nConditionPathExists=!/etc/tb522fu/board\n" > /etc/systemd/system/omarchy-shutdown-ramfs.timer.d/99-y900-disable.conf

  # Restore Landlock DownloadUser=alpm and full IgnorePkg protection for target boot on y900/omarchy1 kernel.
  install -m 0644 /usr/local/share/y900-omarchy/etc/pacman.d/tb522fu-omarchy.conf /etc/pacman.d/tb522fu-omarchy.conf
  install -m 0644 /usr/local/share/y900-omarchy/etc/pacman.conf.y900 /etc/pacman.conf

  # Keep sshd root key login available during bring-up.
  sed -i "s/^#PermitRootLogin.*/PermitRootLogin prohibit-password/" /etc/ssh/sshd_config || true

  rm -rf /var/cache/pacman/pkg/*
'

# Restore static resolv.conf symlink/file from common overlay.
cp -f "$REPO_ROOT/common/overlay/etc/resolv.conf" "$ROOTFS/etc/resolv.conf"

# Unmount chroot virtual filesystems before packing.
for mp in dev/pts dev proc sys; do
  umount -lf "$ROOTFS/$mp" || true
done
umount -lf "$ROOTFS" || true

echo "=== [5/6] Guard check ==="
bash "$SCRIPT_DIR/scripts/y900-omarchy-guard.sh" --root "$ROOTFS"

echo "=== [6/6] Archive y900-omarchy-rootfs.tar.zst ==="
OUT_TAR="$OUT_DIR/y900-omarchy-rootfs.tar.zst"
tar --numeric-owner --xattrs --acls -I 'zstd -T0 -10' -cf "$OUT_TAR" -C "$ROOTFS" .
(cd "$OUT_DIR" && sha256sum "$(basename "$OUT_TAR")" > SHA256SUMS && ls -lh && cat SHA256SUMS)
