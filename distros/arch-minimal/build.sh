#!/usr/bin/env bash
# Native ARM64 builder for minimal Y900 (TB522FU) Arch Linux ARM rootfs tarball.
# Usage (as root on aarch64):
#   sudo bash distros/arch-minimal/build.sh [OUT_DIR]
set -euo pipefail

[[ "$(id -u)" -eq 0 ]] || { echo "must run as root" >&2; exit 1; }
ARCH="$(uname -m)"
[[ "$ARCH" == "aarch64" ]] || { echo "expected aarch64 runner, got $ARCH" >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
OUT_DIR="${1:-$REPO_ROOT/out}"
mkdir -p "$OUT_DIR"

WORK="$(mktemp -d /tmp/y900-arch-min.XXXXXX)"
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

BASE_TAR="$WORK/ArchLinuxARM-aarch64-latest.tar.gz"
curl --http1.1 -fL --retry 5 --retry-delay 3 \
  -o "$BASE_TAR" \
  "http://os.archlinuxarm.org/os/ArchLinuxARM-aarch64-latest.tar.gz"

tar -xzf "$BASE_TAR" -C "$ROOTFS" --numeric-owner --same-owner
chown 0:0 "$ROOTFS"
chmod 755 "$ROOTFS"
cp -a --no-preserve=ownership "$REPO_ROOT/common/overlay/." "$ROOTFS/"
cp -a --no-preserve=ownership "$REPO_ROOT/common/system/." "$ROOTFS/"
chmod 0600 "$ROOTFS/etc/NetworkManager/system-connections/y900-usb-ncm.nmconnection"
chmod 0755 \
  "$ROOTFS/usr/local/sbin/y900-usb-gadget-setup" \
  "$ROOTFS/usr/lib/systemd/system-sleep/00-y900-ath12k-sleep"
mkdir -p "$ROOTFS/usr/lib/modules" "$ROOTFS/etc"
printf 'board=lenovo-tb522fu\nroot=arch\n' > "$ROOTFS/etc/y900-arch-root"

HASH="$(openssl passwd -6 -salt y900 arch)"
awk -F: -v h="$HASH" 'BEGIN{OFS=":"} $1=="root"{$2=h} {print}' "$ROOTFS/etc/shadow" > "$WORK/shadow.new"
chmod 600 "$WORK/shadow.new"
mv "$WORK/shadow.new" "$ROOTFS/etc/shadow"

mount --bind "$ROOTFS" "$ROOTFS"
mount --bind /dev "$ROOTFS/dev"
mount -t devpts devpts "$ROOTFS/dev/pts"
mount -t proc proc "$ROOTFS/proc"
mount -t sysfs sysfs "$ROOTFS/sys"
rm -f "$ROOTFS/etc/resolv.conf"
cp /etc/resolv.conf "$ROOTFS/etc/resolv.conf"

chroot "$ROOTFS" /bin/bash -euo pipefail -c '
  sed -i "s/^CheckSpace/# CheckSpace/" /etc/pacman.conf
  pacman-key --init
  pacman-key --populate archlinuxarm
  pacman -Syu --noconfirm --ask 4
  pacman -S --needed --noconfirm networkmanager dnsmasq openssh sudo iw wireless-regdb
  systemctl enable NetworkManager.service sshd.service serial-getty@ttyGS0.service y900-usb-gadget.service zram-swap.service
  sed -i "s/^# CheckSpace/CheckSpace/" /etc/pacman.conf
  rm -rf /var/cache/pacman/pkg/*
'

cp -f "$REPO_ROOT/common/overlay/etc/resolv.conf" "$ROOTFS/etc/resolv.conf"
for mp in dev/pts dev proc sys; do
  umount -lf "$ROOTFS/$mp" || true
done
umount -lf "$ROOTFS" || true

OUT_TAR="$OUT_DIR/y900-arch-minimal-rootfs.tar.zst"
tar --numeric-owner --xattrs --acls -I 'zstd -T0 -10' -cf "$OUT_TAR" -C "$ROOTFS" .
(cd "$OUT_DIR" && sha256sum "$(basename "$OUT_TAR")" > SHA256SUMS && ls -lh && cat SHA256SUMS)
