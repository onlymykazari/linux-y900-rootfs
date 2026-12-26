#!/usr/bin/env bash
# Combine a CI-built y900-<distro>-rootfs.tar.zst with your local proprietary
# TB522FU vendor firmware overlay into a flashable ext4 or btrfs image.
#
# Usage:
#   pack-image.sh ROOTFS_TARBALL VENDOR_FW_TAR_OR_DIR OUTPUT_IMG [SIZE=32G] [FS_TYPE=ext4|btrfs]
#
# Pass "-" for VENDOR_FW_TAR_OR_DIR only for dry-run inspection (hardware
# blocks such as GPU/audio/Wi-Fi/BT/touch will not load without firmware).
set -euo pipefail

ROOTFS_TAR=${1:?usage: $0 ROOTFS_TARBALL VENDOR_FW_TAR_OR_DIR OUTPUT_IMG [SIZE=32G] [FS_TYPE=ext4|btrfs]}
FW_SRC=${2:?usage: $0 ROOTFS_TARBALL VENDOR_FW_TAR_OR_DIR OUTPUT_IMG [SIZE=32G] [FS_TYPE=ext4|btrfs]}
OUT_IMG=${3:?usage: $0 ROOTFS_TARBALL VENDOR_FW_TAR_OR_DIR OUTPUT_IMG [SIZE=32G] [FS_TYPE=ext4|btrfs]}
SIZE=${4:-32G}
FS_TYPE=${5:-ext4}

for c in fakeroot tar zstd sha256sum blkid; do
  command -v "$c" >/dev/null || { echo "missing host tool: $c" >&2; exit 1; }
done
[[ -f "$ROOTFS_TAR" ]] || { echo "missing rootfs tarball: $ROOTFS_TAR" >&2; exit 1; }

case "$FS_TYPE" in
  ext4)
    command -v mke2fs >/dev/null || { echo "missing host tool: mke2fs" >&2; exit 1; }
    command -v debugfs >/dev/null || { echo "missing host tool: debugfs" >&2; exit 1; }
    ;;
  btrfs)
    command -v mkfs.btrfs >/dev/null || { echo "missing host tool: mkfs.btrfs" >&2; exit 1; }
    ;;
  *)
    echo "unsupported FS_TYPE: $FS_TYPE (use ext4 or btrfs)" >&2
    exit 2
    ;;
esac

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/merged"

export ROOTFS_TAR FW_SRC WORK
fakeroot bash -c '
set -euo pipefail
tar --numeric-owner --xattrs --acls -I zstd -xf "$ROOTFS_TAR" -C "$WORK/merged"
if [[ "$FW_SRC" != "-" ]]; then
  if [[ -d "$FW_SRC" ]]; then
    if [[ -d "$FW_SRC/usr/lib/firmware" ]]; then
      cp -a "$FW_SRC/usr/lib/firmware/." "$WORK/merged/usr/lib/firmware/"
    else
      cp -a "$FW_SRC/." "$WORK/merged/usr/lib/firmware/"
    fi
  elif [[ -f "$FW_SRC" ]]; then
    mkdir -p "$WORK/fw"
    tar --numeric-owner -xf "$FW_SRC" -C "$WORK/fw"
    if [[ -d "$WORK/fw/usr/lib/firmware" ]]; then
      cp -a "$WORK/fw/usr/lib/firmware/." "$WORK/merged/usr/lib/firmware/"
    else
      cp -a "$WORK/fw/." "$WORK/merged/usr/lib/firmware/"
    fi
  else
    echo "missing firmware source: $FW_SRC" >&2
    exit 1
  fi
fi
mkdir -p "$WORK/merged/usr/lib/modules" "$WORK/merged/etc"
if [[ ! -f "$WORK/merged/etc/y900-arch-root" ]]; then
  printf "board=lenovo-tb522fu\nroot=arch\n" > "$WORK/merged/etc/y900-arch-root"
fi
tar --numeric-owner -czf "$WORK/merged.tar.gz" -C "$WORK/merged" .
'

rm -f "$OUT_IMG"
truncate -s "$SIZE" "$OUT_IMG"

if [[ "$FS_TYPE" == "ext4" ]]; then
  mke2fs -q -t ext4 -L arch -d "$WORK/merged.tar.gz" "$OUT_IMG"
  [[ "$(blkid -p -o value -s LABEL "$OUT_IMG")" == "arch" ]] || { echo "ext4 label mismatch" >&2; exit 1; }
  debugfs -R 'stat /etc/y900-arch-root' "$OUT_IMG" >/dev/null 2>&1 || { echo "missing /etc/y900-arch-root" >&2; exit 1; }
else
  mkdir -p "$WORK/btrfs_root"
  tar --numeric-owner -xzf "$WORK/merged.tar.gz" -C "$WORK/btrfs_root"
  mkfs.btrfs -q -L arch -r "$WORK/btrfs_root" "$OUT_IMG"
  [[ "$(blkid -p -o value -s LABEL "$OUT_IMG")" == "arch" ]] || { echo "btrfs label mismatch" >&2; exit 1; }
fi

echo "Packed image: $OUT_IMG ($(stat -c %s "$OUT_IMG") bytes, fs=$FS_TYPE, label=arch)"
sha256sum "$OUT_IMG"
