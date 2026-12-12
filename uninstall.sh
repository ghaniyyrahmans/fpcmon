#!/usr/bin/env bash
# ============================================================================
# uninstall.sh — hapus driver/PAM dan CLI/support fpcmon.
# Untuk hanya membatalkan driver/PAM tapi tetap memakai CLI:
#   sudo fpcmon uninstall
# ============================================================================
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

if [[ $EUID -ne 0 ]]; then
  echo "Jalankan dengan sudo: sudo ./uninstall.sh"
  exit 1
fi

if command -v fpcmon >/dev/null 2>&1; then
  fpcmon uninstall
elif [[ -x "$ROOT/scripts/fpc-engine.sh" ]]; then
  "$ROOT/scripts/fpc-engine.sh" uninstall
else
  echo "[ERROR] fpcmon tidak ditemukan dan engine tidak ada di $ROOT" >&2
  exit 1
fi

rm -rf /usr/local/lib/fpcmon
rm -f /usr/local/bin/fpcmon
echo
echo "CLI/support dan driver/PAM dibersihkan."