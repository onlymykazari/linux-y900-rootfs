#!/usr/bin/env bash
# Verify Y900 (TB522FU) safety guardrails before/after Omarchy operations.
set -euo pipefail

ROOT="/"
while (( $# > 0 )); do
  case "$1" in
    --root)
      ROOT="${2:?--root requires a directory}"
      shift 2
      ;;
    -h|--help)
      echo "Usage: $0 [--root <dir>]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

ROOT="${ROOT%/}"
FAILURES=0
WARNINGS=0

pass() { printf '[PASS] %s\n' "$1"; }
warn() { printf '[WARN] %s\n' "$1"; WARNINGS=$((WARNINGS + 1)); }
fail() { printf '[FAIL] %s\n' "$1"; FAILURES=$((FAILURES + 1)); }

IGNORE_CONF="${ROOT}/etc/pacman.d/tb522fu-omarchy.conf"
PACMAN_CONF="${ROOT}/etc/pacman.conf"
PANEL_CONF="${ROOT}/etc/modprobe.d/tb522fu-panel-retained.conf"
ATH12K_CONF="${ROOT}/etc/modprobe.d/90-y900-ath12k.conf"

REQUIRED_IGNORE=(
  linux-aarch64
  linux-firmware-qcom
  linux-firmware-atheros
  ath12k-board-fallback
  kernel-modules-hook
  mesa
  vulkan-freedreno
  power-profiles-daemon
  upower
  omarchy-power-profiles-daemon
  omarchy-boot-secure
)

echo "=== Y900 Omarchy Guard (root=${ROOT:-/}) ==="

# 1. Check IgnorePkg protection file
if [[ -f "$IGNORE_CONF" ]]; then
  ignore_tokens="$(awk -F= '/^[[:space:]]*IgnorePkg[[:space:]]*=/{print $2}' "$IGNORE_CONF" | tr ' \t' '\n')"
  missing=()
  for pkg in "${REQUIRED_IGNORE[@]}"; do
    if ! grep -Fxq "$pkg" <<< "$ignore_tokens"; then
      missing+=("$pkg")
    fi
  done
  if (( ${#missing[@]} == 0 )); then
    pass "tb522fu-omarchy.conf protects all ${#REQUIRED_IGNORE[@]} required packages"
  else
    fail "tb522fu-omarchy.conf is missing IgnorePkg entries: ${missing[*]}"
  fi
else
  fail "missing $IGNORE_CONF"
fi

# 2. Check pacman.conf includes tb522fu-omarchy.conf and does not enable [y900]
if [[ -f "$PACMAN_CONF" ]]; then
  if grep -Eq '^[[:space:]]*Include[[:space:]]*=[[:space:]]*/etc/pacman\.d/tb522fu-omarchy\.conf[[:space:]]*$' "$PACMAN_CONF"; then
    pass "pacman.conf includes /etc/pacman.d/tb522fu-omarchy.conf"
  else
    fail "pacman.conf does not include /etc/pacman.d/tb522fu-omarchy.conf"
  fi

  if grep -Eq '^[[:space:]]*\[y900\][[:space:]]*$' "$PACMAN_CONF"; then
    fail "pacman.conf enables [y900] repo (conflicts with [omarchy] quickshell/desktop stack)"
  else
    pass "pacman.conf does not enable [y900]"
  fi
else
  fail "missing $PACMAN_CONF"
fi

# 3. Check panel keep_panel_on=1
if [[ -f "$PANEL_CONF" ]] && grep -Eq '^[[:space:]]*options[[:space:]]+panel_novatek_nt36536[[:space:]].*keep_panel_on=1' "$PANEL_CONF"; then
  pass "tb522fu-panel-retained.conf sets keep_panel_on=1"
else
  fail "missing keep_panel_on=1 in $PANEL_CONF"
fi

# 4. Check ath12k wowlan_enable=0
if [[ -f "$ATH12K_CONF" ]] && grep -Eq '^[[:space:]]*options[[:space:]]+ath12k[[:space:]].*wowlan_enable=0' "$ATH12K_CONF"; then
  pass "90-y900-ath12k.conf sets wowlan_enable=0"
else
  fail "missing wowlan_enable=0 in $ATH12K_CONF"
fi

# 5. Check Omarchy 4 platform root displays.conf
DISPLAYS_CONF="${ROOT}/usr/share/omarchy-platform/displays.conf"
if [[ -f "$DISPLAYS_CONF" ]]; then
  pass "omarchy-platform/displays.conf is installed"
else
  warn "missing $DISPLAYS_CONF (recommended for TB522FU DDC safety)"
fi

# 6. Live-system checks
if [[ -z "$ROOT" ]]; then
  if command -v systemctl >/dev/null 2>&1; then
    state="$(systemctl is-enabled omarchy-shutdown-ramfs.timer 2>/dev/null || true)"
    if [[ "$state" == "enabled" || "$state" == "enabled-runtime" ]]; then
      fail "omarchy-shutdown-ramfs.timer is $state (should be disabled/masked on TB522FU)"
    else
      pass "omarchy-shutdown-ramfs.timer is not enabled (${state:-not-found})"
    fi

    cleanup_state="$(systemctl is-enabled linux-modules-cleanup.service 2>/dev/null || true)"
    if [[ "$cleanup_state" == "enabled" || "$cleanup_state" == "enabled-runtime" ]]; then
      fail "linux-modules-cleanup.service is $cleanup_state (should be disabled/masked on TB522FU)"
    else
      pass "linux-modules-cleanup.service is not enabled (${cleanup_state:-not-found})"
    fi

    ufw_state="$(systemctl is-enabled ufw.service 2>/dev/null || true)"
    if [[ "$ufw_state" == "enabled" || "$ufw_state" == "enabled-runtime" ]]; then
      if modinfo nft_compat >/dev/null 2>&1; then
        if grep -q -- '--dport 22 -j ACCEPT' "${ROOT}/etc/ufw/user.rules" 2>/dev/null; then
          pass "ufw.service is enabled with nft_compat and SSH 22/tcp allowed"
        else
          fail "ufw.service is enabled but ${ROOT}/etc/ufw/user.rules lacks --dport 22 -j ACCEPT"
        fi
      else
        fail "ufw.service is $ufw_state (kernel lacks nft_compat; must stay disabled/masked)"
      fi
    elif modinfo nft_compat >/dev/null 2>&1; then
      pass "ufw.service is not enabled (${ufw_state:-not-found}; nft_compat is available if needed)"
    else
      pass "ufw.service is not enabled (${ufw_state:-not-found})"
    fi

    if [[ -x "${ROOT}/usr/lib/systemd/system-sleep/00-y900-ath12k-sleep" ]]; then
      pass "00-y900-ath12k-sleep hook is installed and executable"
    else
      warn "missing executable ${ROOT}/usr/lib/systemd/system-sleep/00-y900-ath12k-sleep"
    fi

    gadget_state="$(systemctl is-enabled y900-usb-gadget.service 2>/dev/null || true)"
    if [[ "$gadget_state" == "enabled" || "$gadget_state" == "enabled-runtime" ]]; then
      pass "y900-usb-gadget.service is enabled (ACM + NCM wired fallback)"
    else
      warn "y900-usb-gadget.service is ${gadget_state:-not-found}"
    fi
  fi

  if command -v pacman >/dev/null 2>&1; then
    for bad_pkg in limine omarchy-power-profiles-daemon omarchy-boot-secure ath12k-board-fallback kernel-modules-hook; do
      if pacman -Q "$bad_pkg" >/dev/null 2>&1; then
        warn "incompatible package installed: $bad_pkg"
      fi
    done
  fi
fi

echo "Summary: failures=$FAILURES warnings=$WARNINGS"
if (( FAILURES > 0 )); then
  exit 1
fi
