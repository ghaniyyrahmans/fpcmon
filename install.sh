#!/usr/bin/env bash
# ============================================================================
# install.sh — pasang CLI fpcmon dan file pendukungnya.
# Skrip ini TIDAK memasang driver sidik jari; jalankan:
#   sudo fpcmon install --yes
# setelah ini, untuk mendaftarkan sidik jari:
#   fpcmon enroll
# ============================================================================
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="/usr/local/lib/fpcmon"

if [[ $EUID -ne 0 ]]; then
  echo "Ini menginstal ke /usr/local/lib/fpcmon dan /usr/local/bin."
  echo "Jalankan dengan sudo: sudo ./install.sh"
  echo "Untuk cek status tanpa root: ./fpcmon doctor"
  exit 1
fi

install -d "$INSTALL_DIR"
cp -a "$ROOT/fpcmon" "$ROOT/fpc_fingerprint" "$ROOT/scripts" "$ROOT/driver" "$ROOT/systemd" "$INSTALL_DIR/"
chmod +x "$INSTALL_DIR/fpcmon" "$INSTALL_DIR/scripts/"*.sh
ln -sfn "$INSTALL_DIR/fpcmon" /usr/local/bin/fpcmon

echo
"$INSTALL_DIR/fpcmon" doctor || true
echo
echo "CLI terpasang: $(command -v fpcmon || echo /usr/local/bin/fpcmon)"
echo "Kalau doctor menampilkan error, normal sebelum driver dipasang."
echo "Pasang driver : sudo fpcmon install --yes"
echo "Daftarkan jari: fpcmon enroll"