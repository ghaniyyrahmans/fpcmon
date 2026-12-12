#!/usr/bin/env bash
# ============================================================================
# fpc-engine.sh — install/uninstall/check engine for fpcmon
#
# Sensor: FPC 10a5:9800 (FPC Match-on-Host), common on ThinkPad E14/E15 and
# some IdeaBooks. Fedora 45 (tested), KDE Plasma Login (plasmalogin).
#
# Why this script is needed:
#   - Upstream libfprint does not support 10a5:9800 yet (the fpcmoh driver
#     has not been merged).
#   - The official Lenovo package (r1slm02w.zip) ships libfprint 1.94.4 +
#     libfpcbep that do support the sensor, but the binaries were built
#     against an old libgusb API (LIBGUSB_0.1.0), while Fedora 45 only
#     provides LIBGUSB_0.2.8.
#   - This script installs the libgusb compatibility shim, a udev rule, a
#     systemd drop-in, pam_fprintd in plasmalogin, and fixes the
#     libfprint-2.so.2 SONAME symlink (often left pointing at the .bak file
#     after replacing the library).
#   - dnf versionlock pins libfprint so updates do not overwrite the binary.
#
# Usage:
#   sudo bash fpc-engine.sh install --yes
#   sudo bash fpc-engine.sh install --yes --zip /path/r1slm02w.zip
#   sudo bash fpc-engine.sh uninstall
#   bash fpc-engine.sh check
# ============================================================================

set -uo pipefail

SENSOR_ID="10a5:9800"
LIBFPRINT="/usr/lib64/libfprint-2.so.2.0.0"
LIBFPRINT_SYMLINK="/usr/lib64/libfprint-2.so.2"
LIBFPCBEP="/usr/lib64/libfpcbep.so"
SHIM="/usr/lib64/libgusb010-compat.so"
UDEV_RULE="/etc/udev/rules.d/60-libfprint-2-device-fpc.rules"
PAM_SRC="/usr/lib/pam.d/plasmalogin"
PAM_DST="/etc/pam.d/plasmalogin"
DROPIN_DIR="/etc/systemd/system/fprintd.service.d"
DROPIN="${DROPIN_DIR}/zz-fpc-compat.conf"
LOG="/var/log/fpcmon.log"

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
DRIVER_DIR="${ROOT}/driver"
ZIP_CANDIDATES=(
  "${DRIVER_DIR}/r1slm02w.zip"
  "${SCRIPT_DIR}/r1slm02w.zip"
  "${ROOT}/r1slm02w.zip"
  "${HOME}/r1slm02w.zip"
)
SHIM_CANDIDATES=(
  "${DRIVER_DIR}/libgusb010-compat.so"
  "${SCRIPT_DIR}/libgusb010-compat.so"
  "${ROOT}/libgusb010-compat.so"
)

C_GREEN=$'\033[0;32m'
C_NC=$'\033[0m'

WORKDIR=""
LIBFPRINT_SRC=""
LIBFPCBEP_SRC=""
UDEV_SRC=""
SHIM_SRC=""
ZIP_OPT=""
KEEP_WORKDIR=0
YES=0

info()  { printf '[INFO] %s\n' "$*"; }
ok()    { printf '[ OK ] %s\n' "$*"; }
warn()  { printf '[WARN] %s\n' "$*" >&2; }
die()   { printf '[ERROR] %s\n' "$*" >&2; exit 1; }
section() { printf '\n== %s ==\n' "$*"; }

usage() {
  cat <<EOF
Usage: bash $0 [install|uninstall|check] [options]

  install    (default) install the FPC 10a5:9800 driver + shim + PAM
  uninstall  restore the original libfprint/PAM/udev
  check      show the current status (read-only)

Install options:
  --yes                  do not ask for confirmation
  --zip PATH             use a local r1slm02w.zip (if download fails)
  --keep-workdir         keep the temporary workdir
  -h, --help             show this help

Note: install/uninstall require root, e.g.:
  sudo bash $0 install --yes
  sudo bash $0 uninstall
  bash $0 check
EOF
}

cleanup() {
  if [[ -n "${WORKDIR:-}" && -d "$WORKDIR" ]]; then
    if [[ "${KEEP_WORKDIR:-0}" == "1" ]]; then
      info "Workdir kept: $WORKDIR"
    else
      rm -rf "$WORKDIR"
    fi
  fi
}
trap cleanup EXIT

sensor_present() {
  lsusb 2>/dev/null | grep -q '10a5:9800'
}

find_zip() {
  local z
  for z in "${ZIP_CANDIDATES[@]}"; do
    if [[ -f "$z" ]]; then
      printf '%s\n' "$z"
      return 0
    fi
  done
  return 1
}

find_shim() {
  local s
  for s in "${SHIM_CANDIDATES[@]}"; do
    if [[ -f "$s" ]]; then
      printf '%s\n' "$s"
      return 0
    fi
  done

  # Fallback: build from source if available.
  local src="${DRIVER_DIR}/gusb010.c"
  local map="${DRIVER_DIR}/gusb010.map"
  if [[ -f "$src" && -f "$map" ]] && command -v gcc >/dev/null 2>&1; then
    local out="${WORKDIR}/libgusb010-compat.so"
    if gcc -shared -fPIC "$src" -o "$out" -ldl -Wl,--version-script="$map" 2>/dev/null; then
      printf '%s\n' "$out"
      return 0
    fi
  fi
  return 1
}

backup_file() {
  local f="$1" b="$1.bak"
  if [[ -f "$f" && ! -f "$b" ]]; then
    cp -a "$f" "$b"
    info "Backup created: $b"
  fi
}

fix_libfprint_symlink() {
  local link="$LIBFPRINT_SYMLINK"
  local target
  target="$(basename "$LIBFPRINT")"
  if [[ -L "$link" ]]; then
    local current
    current="$(readlink "$link")"
    if [[ "$current" != "$target" ]]; then
      warn "Symlink $link points to '$current'; repointing to '$target'."
      ln -sfn "$target" "$link"
    fi
  else
    ln -sfn "$target" "$link"
  fi
}

prepare_bundle() {
  local zip
  if [[ -n "$ZIP_OPT" ]]; then
    [[ -f "$ZIP_OPT" ]] || die "Zip file not found: $ZIP_OPT"
    zip="$ZIP_OPT"
    info "Using driver package: $zip"
  elif zip="$(find_zip)"; then
    info "Using driver package: $zip"
  else
    section "Downloading the official Lenovo driver"
    zip="${WORKDIR}/r1slm02w.zip"
    info "URL: https://download.lenovo.com/pccbbs/mobiles/r1slm02w.zip"
    curl -fL --retry 3 --connect-timeout 20 -o "$zip" \
      "https://download.lenovo.com/pccbbs/mobiles/r1slm02w.zip" \
      || die "Download failed. Check the connection, or use --zip /path/r1slm02w.zip."
  fi

  section "Extracting the package"
  unzip -oq "$zip" -d "$WORKDIR" || die "Failed to extract $zip"

  LIBFPRINT_SRC="$(find "$WORKDIR" -path '*/install_libfprint/*/libfprint-2.so.2.0.0' | head -n1)"
  LIBFPCBEP_SRC="$(find "$WORKDIR" -path '*/install_fpc/libfpcbep.so' | head -n1)"
  UDEV_SRC="$(find "$WORKDIR" -path '*/lib/udev/rules.d/60-libfprint-2-device-fpc.rules' | head -n1)"
  SHIM_SRC="$(find_shim)"

  [[ -f "$LIBFPRINT_SRC" ]] || die "libfprint-2.so.2.0.0 not found in the package."
  [[ -f "$LIBFPCBEP_SRC" ]] || die "libfpcbep.so not found in the package."
  [[ -f "$UDEV_SRC" ]] || die "FPC udev rule not found in the package."
  [[ -f "$SHIM_SRC" ]] || die "libgusb010 shim not found (needs driver/libgusb010-compat.so or gusb010.c + gcc)."
}

check_distro() {
  grep -q '^ID=fedora' /etc/os-release || die "This script only supports Fedora."
  info "Detected: $(. /etc/os-release; printf '%s' "$PRETTY_NAME")"
}

check_prereqs() {
  section "Checking base packages"
  dnf install -y fprintd fprintd-pam unzip curl >/dev/null \
    || die "Failed to install fprintd/fprintd-pam/unzip/curl."
  [[ -f /usr/lib64/security/pam_fprintd.so ]] \
    || die "pam_fprintd.so not found; make sure the fprintd-pam package is installed."
}

check_sensor() {
  section "Checking the sensor"
  if ! sensor_present; then
    die "Sensor 10a5:9800 not detected. Check 'lsusb', BIOS/UEFI, and the USB connection."
  fi
  lsusb | grep '10a5:9800' | sed 's/^/[INFO] /'
}

install_files() {
  section "Installing the driver libraries"
  backup_file "$LIBFPRINT"
  backup_file "$LIBFPCBEP"
  backup_file "$UDEV_RULE"

  install -m 0755 "$LIBFPRINT_SRC" "$LIBFPRINT"
  fix_libfprint_symlink
  install -m 0755 "$LIBFPCBEP_SRC" "$LIBFPCBEP"
  install -m 0644 "$UDEV_SRC" "$UDEV_RULE"
  install -m 0755 "$SHIM_SRC" "$SHIM"
  info "libfprint/libfpcbep/udev rule/shim installed."

  install -d "$DROPIN_DIR"
  cat > "$DROPIN" <<EOF
# Added by fpcmon: Lenovo's libfprint needs libgusb 0.1.0 symbols.
[Service]
Environment=LD_PRELOAD=${SHIM}
EOF
  info "systemd drop-in created: $DROPIN"
}

install_pam() {
  section "Configuring PAM for plasmalogin"
  if [[ ! -f "$PAM_SRC" ]]; then
    warn "$PAM_SRC not found; skipping login PAM configuration."
    return 0
  fi

  backup_file "$PAM_DST"
  local tmp
  tmp="$(mktemp /tmp/plasmalogin.XXXXXX)" || die "Cannot create a temporary PAM file."
  # Insert pam_fprintd after the first auth line (pam_selinux_permit),
  # before the password-auth substack.
  awk '{ print; if (!done && $0 ~ /^auth[[:space:]]/) {
           print "auth sufficient pam_fprintd.so timeout=10 max-tries=2";
           done=1
         } }' "$PAM_SRC" > "$tmp"
  chmod 0644 "$tmp"
  mv -f "$tmp" "$PAM_DST"
  chown root:root "$PAM_DST" 2>/dev/null || true
  ok "pam_fprintd added to $PAM_DST"
}

restart_services() {
  section "Reloading udev and fprintd"
  if command -v restorecon >/dev/null 2>&1; then
    restorecon -Fv "$LIBFPRINT" "$LIBFPCBEP" "$SHIM" "$UDEV_RULE" 2>/dev/null || true
  fi
  ldconfig
  udevadm control --reload-rules
  udevadm trigger
  systemctl daemon-reload
  systemctl restart fprintd
  sleep 2
}

lock_package() {
  section "Pinning the libfprint version"
  if ! rpm -q python3-dnf-plugin-versionlock >/dev/null 2>&1; then
    dnf install -y python3-dnf-plugin-versionlock >/dev/null 2>&1 \
      || warn "Failed to install the versionlock plugin; skipping pinning."
  fi
  if rpm -q python3-dnf-plugin-versionlock >/dev/null 2>&1; then
    if ! dnf versionlock list 2>/dev/null | grep -q '^libfprint'; then
      dnf versionlock add libfprint >/dev/null 2>&1 \
        && ok "libfprint pinned (dnf versionlock)." \
        || warn "Failed to pin libfprint; do it manually if needed."
    else
      ok "libfprint already pinned."
    fi
  fi
}

verify_install() {
  section "Verifying"

  local resolved
  resolved="$(readlink -f "$LIBFPRINT_SYMLINK" 2>/dev/null || true)"
  if [[ "$resolved" != "$LIBFPRINT" ]]; then
    die "Symlink $LIBFPRINT_SYMLINK points to ${resolved:-<missing>}, not $LIBFPRINT. Fix: ln -sf $(basename "$LIBFPRINT") $LIBFPRINT_SYMLINK"
  fi

  if ! strings "$LIBFPRINT" 2>/dev/null | grep -q 'fpcmoh'; then
    die "The installed libfprint does not contain the fpcmoh driver. Make sure the Lenovo package is correct."
  fi

  if [[ ! -f "$LIBFPCBEP" || ! -f "$SHIM" || ! -f "$DROPIN" ]]; then
    die "libfpcbep/shim/drop-in dependencies incomplete."
  fi

  local user="${SUDO_USER:-$(logname 2>/dev/null || echo root)}"
  local out rootout
  out="$(runuser -u "$user" -- fprintd-list "$user" 2>&1 || true)"
  printf '%s\n' "$out"

  if grep -q 'No devices available' <<<"$out"; then
    rootout="$(fprintd-list root 2>&1 || true)"
    printf '%s\n' "$rootout"
    if grep -q 'No devices available' <<<"$rootout"; then
      die "The sensor is still not detected by libfprint. Check: journalctl -u fprintd -n 100"
    fi
    warn "The user account does not see the device, but root does. Try logging out and back in."
  fi

  if [[ -f "$PAM_DST" ]] && ! grep -q 'pam_fprintd' "$PAM_DST"; then
    die "PAM plasmalogin does not contain pam_fprintd."
  fi

  ok "Basic verification passed."
}

print_next_steps() {
  local user="${SUDO_USER:-$(logname 2>/dev/null || echo root)}"
  cat <<EOF

${C_GREEN}Installation finished.${C_NC}

Next steps (as a regular user, without sudo):
  1. Enroll a finger:
       fpcmon enroll
     Press/rest the finger 3 times for each requested finger.

  2. Test verification:
       fpcmon verify

  3. Test login:
     - Log out, then log in on the Plasma Login screen.
     - If there is no fingerprint prompt, press Enter/click Login then touch
       the sensor; pam_fprintd waits up to timeout=10 seconds before asking
       for the password.
     - Also test the lock screen: lock the session, then unlock with your
       finger.

  4. Test sudo:
       sudo -k && sudo true

If anything fails:
  - Log: sudo tail -n 200 ${LOG}
  - fprintd: journalctl -u fprintd -n 100 --no-pager
  - Status check: fpcmon doctor
  - Roll back: sudo fpcmon uninstall
EOF
}

do_install() {
  check_distro
  check_prereqs
  check_sensor

  section "Summary of changes"
  cat <<EOF
  - Replacing ${LIBFPRINT} with the Lenovo binary (fpcmoh driver).
  - Fixing the ${LIBFPRINT_SYMLINK} symlink to ${LIBFPRINT}.
  - Installing ${LIBFPCBEP} (proprietary FPC matcher library).
  - Installing the ${SHIM} shim for libgusb 0.1.0 compatibility.
  - Adding the udev rule ${UDEV_RULE}.
  - Adding a systemd LD_PRELOAD drop-in for fprintd.
  - Adding pam_fprintd to ${PAM_DST}.
  - Pinning libfprint so dnf does not overwrite this binary.
  Every original file is copied to a .bak file before being changed.
EOF

  if [[ "$YES" != "1" ]]; then
    [[ -t 0 ]] || die "Run with --yes when there is no TTY."
    local ans
    read -r -p "Continue? [y/N] " ans
    [[ "${ans,,}" == y* ]] || die "Aborted."
  fi

  WORKDIR="$(mktemp -d /tmp/fpc-driver.XXXXXX)"
  prepare_bundle
  install_files
  install_pam
  restart_services
  lock_package
  verify_install
  print_next_steps
}

do_uninstall() {
  check_distro
  section "Restoring the configuration"

  if [[ -f "${LIBFPCBEP}.bak" ]]; then
    cp -a "${LIBFPCBEP}.bak" "$LIBFPCBEP"
  else
    rm -f "$LIBFPCBEP"
  fi

  if [[ -f "${LIBFPRINT}.bak" ]]; then
    cp -a "${LIBFPRINT}.bak" "$LIBFPRINT"
  else
    dnf reinstall -y libfprint >/dev/null 2>&1 || die "Failed to reinstall libfprint."
  fi
  fix_libfprint_symlink

  if [[ -f "${UDEV_RULE}.bak" ]]; then
    cp -a "${UDEV_RULE}.bak" "$UDEV_RULE"
  else
    rm -f "$UDEV_RULE"
  fi

  rm -f "$SHIM"
  rm -f "$DROPIN"
  rmdir "$DROPIN_DIR" 2>/dev/null || true

  if [[ -f "${PAM_DST}.bak" ]]; then
    cp -a "${PAM_DST}.bak" "$PAM_DST"
  else
    rm -f "$PAM_DST"
  fi

  if rpm -q python3-dnf-plugin-versionlock >/dev/null 2>&1; then
    dnf versionlock delete libfprint >/dev/null 2>&1 || true
  fi

  if command -v restorecon >/dev/null 2>&1; then
    restorecon -Fv "$LIBFPRINT" "$LIBFPCBEP" "$UDEV_RULE" 2>/dev/null || true
  fi
  ldconfig
  udevadm control --reload-rules
  udevadm trigger
  systemctl daemon-reload
  systemctl restart fprintd
  sleep 2

  ok "Uninstall finished. Check: fprintd-list ${SUDO_USER:-$USER} (it should go back to 'No devices available' if the stock libfprint does not support the sensor)."
}

do_check() {
  local user="${SUDO_USER:-$USER}"
  section "Sensor"
  if sensor_present; then
    lsusb | grep '10a5:9800' | sed 's/^/  /'
  else
    echo "  10a5:9800 NOT detected"
  fi

  section "libfprint"
  if [[ -f "$LIBFPRINT" ]]; then
    echo "  path  : $LIBFPRINT"
    echo "  size  : $(stat -c%s "$LIBFPRINT") bytes"
    echo "  fpcmoh: $(strings "$LIBFPRINT" 2>/dev/null | grep -c 'fpcmoh' || true)"
  else
    echo "  $LIBFPRINT missing"
  fi

  section "libfprint symlink"
  if [[ -L "$LIBFPRINT_SYMLINK" ]]; then
    echo "  $LIBFPRINT_SYMLINK -> $(readlink "$LIBFPRINT_SYMLINK")"
    echo "  resolved: $(readlink -f "$LIBFPRINT_SYMLINK" 2>/dev/null || true)"
  else
    echo "  $LIBFPRINT_SYMLINK is not a symlink or is missing"
  fi

  section "libfpcbep / shim / drop-in"
  [[ -f "$LIBFPCBEP" ]] && ls -l "$LIBFPCBEP" || echo "  libfpcbep: missing"
  [[ -f "$SHIM" ]] && ls -l "$SHIM" || echo "  shim: missing"
  [[ -f "$DROPIN" ]] && { echo "  drop-in:"; sed 's/^/    /' "$DROPIN"; } || echo "  drop-in: missing"

  section "PAM plasmalogin"
  if [[ -f "$PAM_DST" ]]; then
    grep -n 'pam_fprintd' "$PAM_DST" || echo "  pam_fprintd not found"
  else
    echo "  $PAM_DST missing"
  fi

  section "fprintd"
  echo "  active: $(systemctl is-active fprintd 2>/dev/null || true)"
  echo "  fprintd-list $user:"
  if [[ $EUID -eq 0 ]]; then
    runuser -u "$user" -- fprintd-list "$user" 2>&1 | sed 's/^/    /' || true
  else
    fprintd-list "$user" 2>&1 | sed 's/^/    /' || true
  fi
}

# ---------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------
ACTION="install"
ZIP_OPT=""
KEEP_WORKDIR=0
YES=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    install|uninstall|check|--check) ACTION="$1"; shift ;;
    --yes) YES=1; shift ;;
    --zip)
      [[ $# -ge 2 ]] || die "--zip requires a path"
      ZIP_OPT="$2"
      shift 2
      ;;
    --keep-workdir) KEEP_WORKDIR=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "Unknown argument: $1 (use --help)" ;;
  esac
done

if [[ "$ACTION" == "check" ]]; then
  do_check
  exit 0
fi

if [[ $EUID -ne 0 ]]; then
  die "Install/repair requires root. Run: sudo bash $0 $ACTION"
fi

# Log for root-run actions.
if [[ "$ACTION" == "install" || "$ACTION" == "uninstall" ]]; then
  mkdir -p "$(dirname "$LOG")"
  exec > >(tee -a "$LOG") 2>&1
fi

case "$ACTION" in
  install) do_install ;;
  uninstall) do_uninstall ;;
esac