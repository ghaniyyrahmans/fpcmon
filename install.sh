#!/usr/bin/env bash
# ============================================================================
# install.sh — install the fpcmon CLI and its support files.
# This script does NOT install the fingerprint driver; run afterwards:
#   sudo fpcmon install --yes
# then, to enroll a finger:
#   fpcmon enroll
# ============================================================================
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="/usr/local/lib/fpcmon"

if [[ $EUID -ne 0 ]]; then
  echo "This installs to /usr/local/lib/fpcmon and /usr/local/bin."
  echo "Run with sudo: sudo ./install.sh"
  echo "To check status without root: ./fpcmon doctor"
  exit 1
fi

install -d "$INSTALL_DIR"
cp -a "$ROOT/fpcmon" "$ROOT/fpcmon_pkg" "$ROOT/scripts" "$ROOT/driver" "$ROOT/systemd" "$INSTALL_DIR/"
chmod +x "$INSTALL_DIR/fpcmon" "$INSTALL_DIR/scripts/"*.sh
ln -sfn "$INSTALL_DIR/fpcmon" /usr/local/bin/fpcmon

echo
"$INSTALL_DIR/fpcmon" doctor || true
echo
echo "CLI installed at: $(command -v fpcmon || echo /usr/local/bin/fpcmon)"
echo "If doctor reports errors, that is normal before the driver is installed."
echo "Install the driver: sudo fpcmon install --yes"
echo "Enroll a finger   : fpcmon enroll"