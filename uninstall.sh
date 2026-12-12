#!/usr/bin/env bash
# ============================================================================
# uninstall.sh — remove the driver/PAM and the fpcmon CLI/support files.
# To roll back only the driver/PAM but keep the CLI:
#   sudo fpcmon uninstall
# ============================================================================
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

if [[ $EUID -ne 0 ]]; then
  echo "Run with sudo: sudo ./uninstall.sh"
  exit 1
fi

if command -v fpcmon >/dev/null 2>&1; then
  fpcmon uninstall
elif [[ -x "$ROOT/scripts/fpc-engine.sh" ]]; then
  "$ROOT/scripts/fpc-engine.sh" uninstall
else
  echo "[ERROR] fpcmon not found and no engine in $ROOT" >&2
  exit 1
fi

rm -rf /usr/local/lib/fpcmon
rm -f /usr/local/bin/fpcmon
echo
echo "CLI/support and driver/PAM removed."