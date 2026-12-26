#!/usr/bin/env bash
# Phase 1b-2 ISO-faithful installer: deploy TRUE Omarchy 4 (quattro) onto a
# clean, root-only Y900 (TB522FU) Stage 1a Arch ARM64 base.
#
# Mirrors upstream omarchy-iso target-side orchestration:
#   1. Deploy pacman guardrails + /usr/share/omarchy-platform/displays.conf
#   2. Install omarchy-keyring -> omarchy-settings -> omarchy + omarchy-nvim
#      and the full filtered aarch64 default package set BEFORE useradd -m
#   3. Create target user (automatically seeding genuine /etc/skel/**) or
#      explicitly resync /etc/skel/. with --existing-user
#   4. Install Y900 helper binaries
#   5. Run root-side finalization (omarchy-apply-system equivalent)
#   6. Run official user-side finalization:
#      omarchy-provision-user --force --first-install
#   7. Layer Y900 Hyprland Lua overrides
#   8. Verify guardrails and print first-login checklist
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OMARCHY_PORT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
GUARD_SCRIPT="$SCRIPT_DIR/y900-omarchy-guard.sh"
OMARCHY_KEY="68B3537F39A313B3E574D06777193F152BDBE6A6"
export OMARCHY_PATH="${OMARCHY_PATH:-/usr/share/omarchy}"

TARGET_USER=""
EXISTING_USER=0
AUTOLOGIN=0
DRY_RUN=0
SKIP_PACKAGES=0
FORCE=0

usage() {
  cat <<USAGE
Usage: $0 --user <username> [--existing-user] [--autologin] [--dry-run] [--skip-packages] [--force]

Options:
  --user <username>  Target non-root daily user (created AFTER omarchy-settings
                     installs /etc/skel/**, matching omarchy-iso).
  --existing-user    Allow running when <username> already exists; backs up
                     .bashrc/.config and copies /etc/skel/. into their home.
  --autologin        Pass --autologin to omarchy-system-login (default: prompt
                     via greetd splash login screen).
  --dry-run          Print every command without modifying the system.
  --skip-packages    Skip pacman-key and package installation steps.
  --force            Skip /etc/y900-arch-root and /etc/tb522fu/board check.
  -h, --help         Show this help text.
USAGE
}

while (( $# > 0 )); do
  case "$1" in
    --user) TARGET_USER="${2:?--user requires a username}"; shift 2 ;;
    --existing-user) EXISTING_USER=1; shift ;;
    --autologin) AUTOLOGIN=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --skip-packages) SKIP_PACKAGES=1; shift ;;
    --force) FORCE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ -z "$TARGET_USER" ]]; then
  echo "Error: --user <username> is required." >&2
  usage >&2
  exit 2
fi

if [[ "$TARGET_USER" == "root" ]]; then
  echo "Error: --user must be a non-root username." >&2
  exit 2
fi

if [[ ! "$TARGET_USER" =~ ^[a-z_][a-z0-9_-]*[$]?$ ]]; then
  echo "Error: invalid Linux username '$TARGET_USER'." >&2
  exit 2
fi

run() {
  if (( DRY_RUN )); then
    printf '[DRY-RUN]'
    printf ' %q' "$@"
    printf '\n'
  else
    "$@"
  fi
}

if (( ! FORCE )) && [[ ! -f /etc/y900-arch-root && ! -f /etc/tb522fu/board ]]; then
  echo "Refusing to run: neither /etc/y900-arch-root nor /etc/tb522fu/board exists (use --force to override)." >&2
  exit 1
fi

if (( ! DRY_RUN && EUID != 0 )); then
  echo "Error: run as root." >&2
  exit 1
fi

USER_EXISTS=0
if id "$TARGET_USER" >/dev/null 2>&1; then
  USER_EXISTS=1
  if (( ! EXISTING_USER )); then
    echo "Error: user '$TARGET_USER' already exists." >&2
    echo "Omarchy 4 seeds /etc/skel/** during useradd -m after omarchy-settings is installed." >&2
    echo "Pick a fresh username, or re-run with --existing-user to back up and resync /etc/skel/. into their home." >&2
    exit 1
  fi
fi

filter_packages() {
  local exclude_file="$OMARCHY_PORT_DIR/packages/exclude.list"
  local tmp_raw
  tmp_raw="$(mktemp)"

  if command -v omarchy-pkg-defaults >/dev/null 2>&1; then
    omarchy-pkg-defaults aarch64 > "$tmp_raw"
  else
    local -a list_files=()
    local -a skip_files=()
    local f
    for f in \
      /usr/share/omarchy/install/omarchy-base.packages \
      /usr/share/omarchy/install/omarchy-aarch64.packages; do
      [[ -f "$f" ]] && list_files+=("$f")
    done
    if (( ${#list_files[@]} == 0 )); then
      rm -f "$tmp_raw"
      return 0
    fi
    [[ -f /usr/share/omarchy/install/omarchy-x86_64-only.packages ]] && \
      skip_files+=("/usr/share/omarchy/install/omarchy-x86_64-only.packages")
    if (( ${#skip_files[@]} > 0 )); then
      awk '
        FNR == NR {
          sub(/[[:space:]]*#.*/, "")
          gsub(/^[[:space:]]+|[[:space:]]+$/, "")
          if ($0 != "") skip[$0] = 1
          next
        }
        {
          sub(/[[:space:]]*#.*/, "")
          gsub(/^[[:space:]]+|[[:space:]]+$/, "")
          if ($0 != "" && !skip[$0] && !seen[$0]++) print $0
        }
      ' <(cat "${skip_files[@]}") <(cat "${list_files[@]}") > "$tmp_raw"
    else
      cat "${list_files[@]}" > "$tmp_raw"
    fi
  fi

  awk '
    FNR == NR {
      sub(/[[:space:]]*#.*/, "")
      gsub(/^[[:space:]]+|[[:space:]]+$/, "")
      if ($0 != "") skip[$0] = 1
      next
    }
    {
      sub(/[[:space:]]*#.*/, "")
      gsub(/^[[:space:]]+|[[:space:]]+$/, "")
      if ($0 != "" && !skip[$0] && !seen[$0]++) print $0
    }
  ' "$exclude_file" "$tmp_raw"
  rm -f "$tmp_raw"
}

run_leaf() {
  local script="$1"
  if (( DRY_RUN )); then
    echo "[DRY-RUN] source $script"
    return 0
  fi
  if [[ -f "$script" ]]; then
    echo "[STEP] Running $script"
    bash -eE -c 'source "$1"' bash "$script"
  else
    echo "[WARN] Missing optional upstream script: $script" >&2
  fi
}

STAMP="$(date +%Y%m%d-%H%M%S)"
echo "=== Phase 1b-2: TRUE Omarchy 4 (quattro) Install on Y900 (user=$TARGET_USER) ==="

# ---------------------------------------------------------------------------
# Step 1: Pacman guardrails + Omarchy 4 platform root
# ---------------------------------------------------------------------------
echo "=== Step 1/8: Deploy pacman guardrails and /usr/share/omarchy-platform/ ==="
if [[ -f /etc/pacman.conf ]]; then
  run cp -a /etc/pacman.conf "/etc/pacman.conf.pre-omarchy-install-${STAMP}"
fi
if [[ -f /etc/pacman.d/mirrorlist ]]; then
  run cp -a /etc/pacman.d/mirrorlist "/etc/pacman.d/mirrorlist.pre-omarchy-install-${STAMP}"
fi
run install -d -m 0755 -o root -g root /etc/pacman.d
run install -m 0644 -o root -g root "$OMARCHY_PORT_DIR/etc/pacman.d/tb522fu-omarchy.conf" /etc/pacman.d/tb522fu-omarchy.conf
run install -m 0644 -o root -g root "$OMARCHY_PORT_DIR/etc/pacman.d/mirrorlist.omarchy" /etc/pacman.d/mirrorlist
run install -m 0644 -o root -g root "$OMARCHY_PORT_DIR/etc/pacman.conf.y900" /etc/pacman.conf

# Official Omarchy 4 platform root (must be root-owned, non-symlink directories)
run install -d -m 0755 -o root -g root /usr/share/omarchy-platform
run install -m 0644 -o root -g root "$OMARCHY_PORT_DIR/platform/displays.conf" /usr/share/omarchy-platform/displays.conf

# y900/loom10 initramfs mounts /run as 1777; Omarchy sudo grant safety requires 0755.
# Use tmpfiles type 'z' so chmod applies to the already-existing /run mountpoint.
run chmod 0755 /run
if (( DRY_RUN )); then
  echo "[DRY-RUN] write /etc/tmpfiles.d/10-y900-run-mode.conf (z /run 0755 root root -)"
  echo "[DRY-RUN] fix zram-swap.service DefaultDependencies=no / WantedBy=swap.target if needed"
else
  install -d -m 0755 -o root -g root /etc/tmpfiles.d
  printf 'z /run 0755 root root -\n' > /etc/tmpfiles.d/10-y900-run-mode.conf
  chmod 0644 /etc/tmpfiles.d/10-y900-run-mode.conf

  # y900/omarchy1 keeps in-tree snd-q6apm and uses standard TB522FU-tplg.bin directly.

  # Break systemd boot ordering cycle in stock y900-porting zram-swap.service
  # (Before=swap.target + WantedBy=multi-user.target without DefaultDependencies=no).
  if [[ -f /etc/systemd/system/zram-swap.service ]] && ! grep -q '^DefaultDependencies=no' /etc/systemd/system/zram-swap.service; then
    cat > /etc/systemd/system/zram-swap.service <<'ZRAM_EOF'
[Unit]
Description=Configure 4G LZ4 ZRAM swap
DefaultDependencies=no
After=systemd-modules-load.service
Before=swap.target
Conflicts=shutdown.target
Before=shutdown.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/bash -c 'modprobe zram 2>/dev/null || true; echo lz4 > /sys/block/zram0/comp_algorithm; echo 4G > /sys/block/zram0/disksize; mkswap /dev/zram0; swapon -p 100 /dev/zram0'
ExecStop=/bin/bash -c 'swapoff /dev/zram0 || true; echo 1 > /sys/block/zram0/reset || true'

[Install]
WantedBy=swap.target
ZRAM_EOF
    chmod 0644 /etc/systemd/system/zram-swap.service
    systemctl daemon-reload
    systemctl disable zram-swap.service
    systemctl enable zram-swap.service
  fi
fi

if (( DRY_RUN )); then
  echo "[DRY-RUN] bash $GUARD_SCRIPT"
else
  bash "$GUARD_SCRIPT"
fi

# ---------------------------------------------------------------------------
# Step 2: Packages in strict ISO order BEFORE user creation
# ---------------------------------------------------------------------------
echo "=== Step 2/8: Install Omarchy 4 packages in ISO order (before useradd) ==="
if (( ! SKIP_PACKAGES )); then
  if (( DRY_RUN )); then
    echo "[DRY-RUN] if ! pacman -Q omarchy-keyring; then pacman-key --init && --recv-keys && --lsign-key; fi"
  elif ! pacman -Q omarchy-keyring >/dev/null 2>&1; then
    run pacman-key --init
    run pacman-key --recv-keys "$OMARCHY_KEY"
    run pacman-key --lsign-key "$OMARCHY_KEY"
  else
    echo "[OK] omarchy-keyring already installed; skipping keyserver bootstrap."
  fi
  run pacman -Sy --disable-download-timeout --noconfirm
  run pacman -S --disable-download-timeout --needed --noconfirm omarchy-keyring
  run pacman -S --disable-download-timeout --needed --noconfirm omarchy-settings
  run pacman -S --disable-download-timeout --needed --noconfirm omarchy omarchy-nvim maplemono-nf-cn-basic pipewire-jack

  if (( DRY_RUN )); then
    echo "[DRY-RUN] omarchy-pkg-defaults aarch64 | filter against packages/exclude.list"
    echo "[DRY-RUN] pacman -S --disable-download-timeout --needed --noconfirm <filtered-aarch64-defaults> <packages/y900-extras.list>"
  else
    mapfile -t filtered_pkgs < <(filter_packages)
    mapfile -t extra_pkgs < <(sed -e 's/[[:space:]]*#.*$//' -e '/^[[:space:]]*$/d' "$OMARCHY_PORT_DIR/packages/y900-extras.list")
    if (( ${#filtered_pkgs[@]} > 0 )); then
      pacman -S --disable-download-timeout --needed --noconfirm "${filtered_pkgs[@]}"
    fi
    if (( ${#extra_pkgs[@]} > 0 )); then
      pacman -S --disable-download-timeout --needed --noconfirm "${extra_pkgs[@]}"
    fi
  fi
fi

# ---------------------------------------------------------------------------
# Step 3: User creation / /etc/skel seeding AFTER omarchy-settings
# ---------------------------------------------------------------------------
echo "=== Step 3/8: Create user (seeding /etc/skel/** from omarchy-settings) ==="
if (( ! USER_EXISTS )); then
  run useradd -m -G wheel,video,input,audio,render -s /bin/bash "$TARGET_USER"
  if (( DRY_RUN )); then
    echo "[DRY-RUN] passwd $TARGET_USER (interactive if tty, else temp password 'arch' via chpasswd)"
  elif [[ -t 0 ]]; then
    echo "Set login password for '$TARGET_USER':"
    passwd "$TARGET_USER"
  else
    echo "${TARGET_USER}:arch" | chpasswd
    echo "[WARN] Non-interactive session: set temporary password 'arch' for '$TARGET_USER'. Change it immediately with: passwd $TARGET_USER" >&2
  fi
else
  if (( DRY_RUN )); then
    echo "[DRY-RUN] back up ~${TARGET_USER}/{.bashrc,.config} if present"
    echo "[DRY-RUN] cp -af /etc/skel/. ~${TARGET_USER}/"
    echo "[DRY-RUN] chown -R ${TARGET_USER}:${TARGET_USER} ~${TARGET_USER}"
  else
    USER_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
    if [[ -f "$USER_HOME/.bashrc" ]]; then
      cp -a "$USER_HOME/.bashrc" "$USER_HOME/.bashrc.pre-omarchy-${STAMP}"
    fi
    if [[ -d "$USER_HOME/.config" ]]; then
      cp -a "$USER_HOME/.config" "$USER_HOME/.config.pre-omarchy-${STAMP}"
    fi
    cp -af /etc/skel/. "$USER_HOME"/
    chown -R "$TARGET_USER:$TARGET_USER" "$USER_HOME"
  fi
fi

# Ensure %wheel sudo access exists
if (( DRY_RUN )); then
  echo "[DRY-RUN] ensure %wheel sudoers rule (create /etc/sudoers.d/10-y900-wheel and validate with visudo -cf if absent)"
else
  if ! grep -Eqs '^[[:space:]]*%wheel[[:space:]]+ALL=\(ALL(:ALL)?\)[[:space:]]+' /etc/sudoers /etc/sudoers.d/*; then
    install -d -m 0750 /etc/sudoers.d
    printf '%%wheel ALL=(ALL:ALL) ALL\n' > /etc/sudoers.d/10-y900-wheel.tmp
    chmod 0440 /etc/sudoers.d/10-y900-wheel.tmp
    visudo -cf /etc/sudoers.d/10-y900-wheel.tmp
    mv -f /etc/sudoers.d/10-y900-wheel.tmp /etc/sudoers.d/10-y900-wheel
  fi
fi

# ---------------------------------------------------------------------------
# Step 4: Install Y900 helper binaries
# ---------------------------------------------------------------------------
echo "=== Step 4/8: Install Y900 helper binaries ==="
run install -d -m 0755 /usr/local/libexec /usr/local/bin
run install -m 0755 "$OMARCHY_PORT_DIR/libexec/tb522fu-sidekeys-hypr" /usr/local/libexec/tb522fu-sidekeys-hypr
run install -m 0755 "$OMARCHY_PORT_DIR/scripts/y900-omarchy-guard.sh" /usr/local/bin/y900-omarchy-guard
run install -m 0755 "$OMARCHY_PORT_DIR/scripts/y900-omarchy-update.sh" /usr/local/bin/y900-omarchy-update

# ---------------------------------------------------------------------------
# Step 5: Root-side ISO finalization (omarchy-apply-system equivalent)
# ---------------------------------------------------------------------------
echo "=== Step 5/8: Run root-side ISO finalization (omarchy-apply-system equivalent) ==="
export OMARCHY_INSTALL_USER="$TARGET_USER"
export OMARCHY_FIRST_INSTALL=1
export OMARCHY_UPGRADE=0
export OMARCHY_PATH="${OMARCHY_PATH:-/usr/share/omarchy}"
export OMARCHY_INSTALL="${OMARCHY_PATH}/install"
export PATH="$OMARCHY_PATH/bin:$PATH"

# Upstream install/config/ leaves (explicitly skipping pacman-keyring.sh, snapper.sh,
# enable-services.sh, and firewall.sh — y900/loom10 lacks CONFIG_NFT_COMPAT and
# CONFIG_NETFILTER_XT_MATCH_LIMIT, so ufw sets INPUT DROP without ACCEPT rules).
CONFIG_STEPS=(
  theme-system.sh
  browser-policy.sh
  increase-lockout-limit.sh
  lockscreen-pam.sh
  ssh-command-path.sh
  ssh-keepalive.sh
  docker.sh
  ntsync.sh
  locale.sh
  language.sh
  region.sh
)
for step in "${CONFIG_STEPS[@]}"; do
  run_leaf "$OMARCHY_INSTALL/config/$step"
done

# Y900-safe equivalent of upstream install/config/enable-services.sh
# (omits linux-modules-cleanup.service and omarchy-shutdown-ramfs.timer)
run systemctl enable \
  cups.socket \
  cups.path \
  avahi-daemon.service \
  docker.socket \
  systemd-resolved.service \
  NetworkManager.service \
  power-profiles-daemon.service \
  systemd-oomd.service
run systemctl mask NetworkManager-wait-online.service
# Prevent plymouthd from blocking boot on console=ttyGS0 when USB serial host DTR is absent.
run systemctl mask plymouth-start.service plymouth-read-write.service plymouth-quit.service plymouth-quit-wait.service

# y900/loom10 lacks CONFIG_NFT_COMPAT and XT_MATCH_LIMIT; enabling ufw
# sets INPUT DROP while failing to load ACCEPT rules, blackholing Wi-Fi/SSH.
# Use a drop-in instead of overwriting omarchy-settings-owned /etc/systemd/system/ufw.service.
if (( DRY_RUN )); then
  echo "[DRY-RUN] set ENABLED=no in /etc/ufw/ufw.conf, disable ufw.service, and write ufw.service.d/99-y900-disable.conf"
else
  if [[ -f /etc/ufw/ufw.conf ]]; then
    sed -i 's/^ENABLED=.*/ENABLED=no/' /etc/ufw/ufw.conf
  fi
  systemctl disable --now ufw.service 2>/dev/null || true
  install -d -m 0755 -o root -g root /etc/systemd/system/ufw.service.d
  printf '[Unit]\nConditionPathExists=!/etc/tb522fu/board\n' > /etc/systemd/system/ufw.service.d/99-y900-disable.conf
  chmod 0644 /etc/systemd/system/ufw.service.d/99-y900-disable.conf
  systemctl daemon-reload
fi

# Y900-safe upstream install/hardware/ leaves (explicitly skipping fix-ath12k-board-data.sh)
HARDWARE_STEPS=(
  network.sh
  set-wireless-regdom.sh
  bluetooth-privacy.sh
  bluetooth.sh
)
for step in "${HARDWARE_STEPS[@]}"; do
  run_leaf "$OMARCHY_INSTALL/hardware/$step"
done

# Login screen: greetd + default/splash/greeter + omarchy-system-login
run_leaf "$OMARCHY_INSTALL/login/greetd.sh"
LOGIN_ARGS=("$TARGET_USER")
if (( AUTOLOGIN )); then
  LOGIN_ARGS+=(--autologin)
fi
if (( DRY_RUN )); then
  echo "[DRY-RUN] omarchy-system-login ${LOGIN_ARGS[*]}"
else
  omarchy-system-login "${LOGIN_ARGS[@]}"
fi

# Free VT1 for greetd while keeping USB serial gadget rescue enabled
run systemctl disable getty@tty1.service

# Install Y900 USB composite gadget (ACM serial + CDC-NCM Ethernet @ 172.16.42.1)
# and ath12k_wifi7_pci sleep/wake unbind/rebind hook.
run install -m 0755 -o root -g root "$OMARCHY_PORT_DIR/system/usr/local/sbin/y900-usb-gadget-setup" /usr/local/sbin/y900-usb-gadget-setup
run install -m 0644 -o root -g root "$OMARCHY_PORT_DIR/system/etc/systemd/system/y900-usb-gadget.service" /etc/systemd/system/y900-usb-gadget.service
run install -d -m 0755 -o root -g root /etc/NetworkManager/dnsmasq-shared.d
run install -m 0644 -o root -g root "$OMARCHY_PORT_DIR/system/etc/NetworkManager/dnsmasq-shared.d/y900-usb0-no-gw.conf" /etc/NetworkManager/dnsmasq-shared.d/y900-usb0-no-gw.conf
run install -d -m 0755 -o root -g root /usr/lib/systemd/system-sleep
run install -m 0755 -o root -g root "$OMARCHY_PORT_DIR/system/usr/lib/systemd/system-sleep/00-y900-ath12k-sleep" /usr/lib/systemd/system-sleep/00-y900-ath12k-sleep
run rm -f /usr/lib/systemd/system-sleep/00-y900-ath12k-wowlan-disable
run systemctl enable y900-usb-gadget.service

# Udev reload (explicitly skipping post-install/pacman.sh which runs omarchy-apply-pacman)
run_leaf "$OMARCHY_INSTALL/post-install/udev.sh"

# Mask/disable units incompatible with Android boot_b v4 and initramfs-unpacked modules
# (omarchy-shutdown-ramfs.timer is owned by omarchy-settings; disable via drop-in)
run systemctl mask linux-modules-cleanup.service
if (( DRY_RUN )); then
  echo "[DRY-RUN] disable omarchy-shutdown-ramfs.timer and write omarchy-shutdown-ramfs.timer.d/99-y900-disable.conf"
else
  systemctl disable --now omarchy-shutdown-ramfs.timer 2>/dev/null || true
  install -d -m 0755 -o root -g root /etc/systemd/system/omarchy-shutdown-ramfs.timer.d
  printf '[Unit]\nConditionPathExists=!/etc/tb522fu/board\n' > /etc/systemd/system/omarchy-shutdown-ramfs.timer.d/99-y900-disable.conf
  chmod 0644 /etc/systemd/system/omarchy-shutdown-ramfs.timer.d/99-y900-disable.conf
  systemctl daemon-reload
fi

# Verify pacman.conf still includes tb522fu-omarchy.conf after root steps
if (( DRY_RUN )); then
  echo "[DRY-RUN] verify /etc/pacman.conf still includes /etc/pacman.d/tb522fu-omarchy.conf"
else
  if ! grep -Eq '^[[:space:]]*Include[[:space:]]*=[[:space:]]*/etc/pacman\.d/tb522fu-omarchy\.conf[[:space:]]*$' /etc/pacman.conf; then
    echo "[WARN] Restoring /etc/pacman.conf from pacman.conf.y900 after root finalization." >&2
    install -m 0644 -o root -g root "$OMARCHY_PORT_DIR/etc/pacman.conf.y900" /etc/pacman.conf
  fi
fi

# ---------------------------------------------------------------------------
# Step 6: User-side ISO finalization (official omarchy-provision-user)
# ---------------------------------------------------------------------------
echo "=== Step 6/8: Run official omarchy-provision-user --force --first-install ==="
run su - "$TARGET_USER" -c 'OMARCHY_PATH=/usr/share/omarchy /usr/bin/omarchy-provision-user --force --first-install'

# ---------------------------------------------------------------------------
# Step 7: Layer Y900 Hyprland Lua overrides
# ---------------------------------------------------------------------------
echo "=== Step 7/8: Layer Y900 Hyprland Lua overrides ==="
if (( DRY_RUN )); then
  echo "[DRY-RUN] install omarchy/config/hypr/{monitors,input,autostart}.lua to ~${TARGET_USER}/.config/hypr/"
else
  USER_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
  HYPR_DIR="$USER_HOME/.config/hypr"
  install -d -m 0755 -o "$TARGET_USER" -g "$TARGET_USER" "$HYPR_DIR"
  for lua_file in monitors.lua input.lua autostart.lua; do
    if [[ -f "$HYPR_DIR/$lua_file" ]]; then
      cp -a "$HYPR_DIR/$lua_file" "$HYPR_DIR/${lua_file}.bak-${STAMP}"
    fi
    install -m 0644 -o "$TARGET_USER" -g "$TARGET_USER" \
      "$OMARCHY_PORT_DIR/config/hypr/$lua_file" "$HYPR_DIR/$lua_file"
  done
fi

# ---------------------------------------------------------------------------
# Step 8: Final guardrail verification & first-login checklist
# ---------------------------------------------------------------------------
echo "=== Step 8/8: Final guardrail verification ==="
if (( DRY_RUN )); then
  echo "[DRY-RUN] bash $GUARD_SCRIPT"
else
  bash "$GUARD_SCRIPT"
fi

cat <<EOF

=== TRUE Omarchy 4 Install Complete ===
Next steps:
  1. Reboot the tablet into the Omarchy 4 greetd splash login screen (VT1).
     (USB serial rescue remains available on ttyGS0.)
  2. Log in as '$TARGET_USER' to enter omarchy-system-session.
     First login automatically triggers omarchy-provision-first-run.
  3. After first login completes, verify:
       omarchy-done check finalize-user
       omarchy-done check first-run-user
       sudo y900-omarchy-guard
  4. For future updates, always run:
       y900-omarchy-update
EOF
