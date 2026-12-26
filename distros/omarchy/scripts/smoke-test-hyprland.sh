#!/usr/bin/env bash
# Phase 2 Go/No-Go gate: install minimal Hyprland + Aquamarine + greetd on top
# of a Y900 Line A Arch ARM64 base WITHOUT running the full Omarchy installer.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OMARCHY_PORT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
GUARD_SCRIPT="$SCRIPT_DIR/y900-omarchy-guard.sh"
OMARCHY_KEY="68B3537F39A313B3E574D06777193F152BDBE6A6"
SMOKE_PKGS=(hyprland aquamarine foot greetd xdg-desktop-portal-hyprland)

DRY_RUN=0
FORCE=0
while (( $# > 0 )); do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    --force) FORCE=1; shift ;;
    -h|--help)
      echo "Usage: $0 [--dry-run] [--force]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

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
  echo "Run as root (sudo)." >&2
  exit 1
fi

STAMP="$(date +%Y%m%d-%H%M%S)"
echo "=== Phase 2: Y900 Hyprland + Dual-DSI Smoke Test Setup ==="

# 1. Backup existing pacman config
if [[ -f /etc/pacman.conf ]]; then
  run cp -a /etc/pacman.conf "/etc/pacman.conf.pre-omarchy-${STAMP}"
fi
if [[ -f /etc/pacman.d/mirrorlist ]]; then
  run cp -a /etc/pacman.d/mirrorlist "/etc/pacman.d/mirrorlist.pre-omarchy-${STAMP}"
fi

# 2. Install TB522FU protection drop-in and Omarchy pacman.conf
run install -d -m 0755 /etc/pacman.d
run install -m 0644 "$OMARCHY_PORT_DIR/etc/pacman.d/tb522fu-omarchy.conf" /etc/pacman.d/tb522fu-omarchy.conf
run install -m 0644 "$OMARCHY_PORT_DIR/etc/pacman.d/mirrorlist.omarchy" /etc/pacman.d/mirrorlist
run install -m 0644 "$OMARCHY_PORT_DIR/etc/pacman.conf.y900" /etc/pacman.conf

# 3. Verify guardrails before touching packages
if (( DRY_RUN )); then
  echo "[DRY-RUN] bash $GUARD_SCRIPT"
else
  bash "$GUARD_SCRIPT"
fi

# 4. Import and trust Omarchy signing key (fallback for pacman-key bootstrap)
run pacman-key --init
run pacman-key --recv-keys "$OMARCHY_KEY"
run pacman-key --lsign-key "$OMARCHY_KEY"

# 5. Refresh databases and install ONLY the minimal smoke-test packages
run pacman -Sy --noconfirm
run pacman -S --needed --noconfirm omarchy-keyring "${SMOKE_PKGS[@]}"

cat <<'EOF'

=== Phase 2 Go/No-Go Dual-DSI Verification Checklist ===
Run Hyprland manually from tty1 (or via greetd) and verify ALL 5 items:
  1. Display:  3840x2560@120 Hz, scale 2.5/3 crisp, no split-panel tear/offset.
  2. Input:    Magnetic keyboard, touchpad (scroll/click), and touchscreen work.
  3. DPMS:     Screen blank -> wake restores both DSI halves cleanly.
  4. Suspend:  s2idle suspend -> resume restores display, touch, and Wi-Fi.
  5. Session:  greetd -> Hyprland -> logout -> re-login completes with no black screen.

Plan B fallback: if BOE NT36536E dual-DSI fails under Hyprland/Aquamarine even
after DPMS/DRM tuning, keep niri (which has DSI handoff) and port Omarchy's
CLI tools, themes, terminal, and agent workflow instead.
EOF
