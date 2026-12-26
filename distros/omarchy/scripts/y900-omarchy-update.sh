#!/usr/bin/env bash
# Guarded wrapper around `omarchy update` for Lenovo Y900 (TB522FU).
# Ensures /etc/pacman.d/tb522fu-omarchy.conf remains included and
# omarchy-shutdown-ramfs.timer / linux-modules-cleanup.service stay masked after migrations/upgrades.
set -euo pipefail

DRY_RUN=0
PASS_ARGS=()
while (( $# > 0 )); do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help)
      echo "Usage: $0 [--dry-run] [omarchy-update args...]"
      exit 0
      ;;
    *)
      PASS_ARGS+=("$1")
      shift
      ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD_BIN="y900-omarchy-guard"
if ! command -v "$GUARD_BIN" >/dev/null 2>&1; then
  GUARD_BIN="$SCRIPT_DIR/y900-omarchy-guard.sh"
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

echo "=== Pre-update Y900 guardrail check ==="
if (( DRY_RUN )); then
  echo "[DRY-RUN] $GUARD_BIN"
else
  "$GUARD_BIN"
fi

STAMP="$(date +%Y%m%d-%H%M%S)"
PACMAN_BAK="/etc/pacman.conf.y900-bak-${STAMP}"
IGNORE_BAK="/etc/pacman.d/tb522fu-omarchy.conf.y900-bak-${STAMP}"

run sudo cp -a /etc/pacman.conf "$PACMAN_BAK"
run sudo cp -a /etc/pacman.d/tb522fu-omarchy.conf "$IGNORE_BAK"

UPDATE_RC=0
if (( DRY_RUN )); then
  echo "[DRY-RUN] omarchy update ${PASS_ARGS[*]}"
else
  omarchy update "${PASS_ARGS[@]}" || UPDATE_RC=$?
fi

echo "=== Post-update Y900 guardrail check ==="
if (( ! DRY_RUN )); then
  if ! grep -Eq '^[[:space:]]*Include[[:space:]]*=[[:space:]]*/etc/pacman\.d/tb522fu-omarchy\.conf[[:space:]]*$' /etc/pacman.conf; then
    echo "[WARN] omarchy update removed tb522fu-omarchy.conf include; restoring backup." >&2
    sudo cp -a "$PACMAN_BAK" /etc/pacman.conf
  fi
  if [[ ! -f /etc/pacman.d/tb522fu-omarchy.conf ]]; then
    echo "[WARN] tb522fu-omarchy.conf missing; restoring backup." >&2
    sudo cp -a "$IGNORE_BAK" /etc/pacman.d/tb522fu-omarchy.conf
  fi
  sudo systemctl mask omarchy-shutdown-ramfs.timer linux-modules-cleanup.service >/dev/null 2>&1 || true
  "$GUARD_BIN"
else
  echo "[DRY-RUN] restore Include line if stripped, re-mask omarchy-shutdown-ramfs.timer & linux-modules-cleanup.service, run $GUARD_BIN"
fi

exit "$UPDATE_RC"
