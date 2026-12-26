# linux-y900-rootfs

Multi-distro **rootfs builder** for the **Lenovo Legion Tab Y900 13" (`TB522FU` / SM8750)**, paired with kernel branch [`onlymykazari/linux` (`y900/main`)](https://github.com/onlymykazari/linux/tree/y900/main).

## Layout

- `common/overlay/`: Open-source board configs, audio topology (`TB522FU-tplg.bin`), and ALSA UCM2 profiles shared by every distro.
- `common/system/`: Shared TB522FU system fixes and rescue tools:
  - `y900-usb-gadget.service` + `y900-usb-gadget-setup`: Composite USB **ACM serial + CDC-NCM Ethernet** (`172.16.42.1/24`, native & driverless on Windows 11 and macOS, `no-gw` so it never hijacks host internet).
  - `00-y900-ath12k-sleep`: Cleanly unbinds/rebinds `ath12k_wifi7_pci` (`0000:01:00.0`) around `deep` suspend/resume to prevent the kernel 7.4 MHI state `0x1` wedge.
  - `zram-swap.service`: Cycle-free 4G LZ4 ZRAM swap unit (`DefaultDependencies=no`, `WantedBy=swap.target`).
  - `90-y900-ath12k.conf` (`wowlan_enable=0`), `10-y900-run-mode.conf` (`z /run 0755 root root -`).
- `common/scripts/`: Image packing & firmware helper scripts (`firmware-manifest.tsv`, `make-firmware-overlay.sh`, `pack-image.sh`, `make-bootimg.sh`, `make-root-id.sh`).
- `distros/omarchy/`: **TRUE Omarchy 4 (`quattro`)** recipe (Hyprland Lua overrides, Landlock-enabled `pacman.conf`, UFW, PipeWire HiFi, Chinese fonts, guard script, `y900-omarchy-firstboot`).
- `distros/arch-minimal/`: Minimal Arch Linux ARM + `common/` recipe.

## Adding a new distro

Create `distros/<name>/build.sh` that layers `common/overlay/` and `common/system/` onto your base rootfs and outputs `$OUT/y900-<name>-rootfs.tar.zst` + `SHA256SUMS`, then add `<name>` to `.github/workflows/build-rootfs.yml`.

## Local image packing (proprietary firmware stays local)

This repository **never** ships Lenovo/Qualcomm proprietary firmware blobs (`adsp.mdt`, `bdwlan.elf`, etc.). Extract them locally from your own tablet backup using `common/scripts/make-firmware-overlay.sh`, then combine with a CI-built rootfs tarball:

```bash
bash common/scripts/pack-image.sh \
  y900-omarchy-rootfs.tar.zst \
  y900-vendor-fw-tb522fu.tar.gz \
  arch.img 32G ext4
```

(`btrfs` is also supported as the 5th argument for kernels with `CONFIG_BTRFS_FS=y`, such as `onlymykazari/linux` branch `y900/main`.)

## First boot notes

- Default `root` password in fresh CI images is `arch` (change immediately after login).
- For `omarchy`, create your daily user and finalize Omarchy with: `y900-omarchy-firstboot <username>`.
- Wired fallback SSH is always ready over USB-C: `ssh root@172.16.42.1`.
