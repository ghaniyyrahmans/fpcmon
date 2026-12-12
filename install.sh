#!/usr/bin/env bash
# ============================================================================
# install.sh — pasang CLI fpc-fingerprint dan file pendukungnya.
# Skrip ini TIDAK memasang driver sidik jari; jalankan:
#   sudo fpc-fingerprint install --yes
# setelah ini, untuk mendaftarkan sidik jari:
#   fpc-fingerprint enroll
# ============================================================================
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="/usr/local/lib/fpc-fingerprint"

if [[ $EUID -ne 0 ]]; then
  echo "Ini menginstal ke /usr/local/lib/fpc-fingerprint dan /usr/local/bin."
  echo "Jalankan dengan sudo: sudo ./install.sh"
  echo "Untuk cek status tanpa root: ./fpc-fingerprint doctor"
  exit 1
fi

install -d "$INSTALL_DIR"
cp -a "$ROOT/fpc-fingerprint" "$ROOT/fpc_fingerprint" "$ROOT/scripts" "$ROOT/driver" "$ROOT/systemd" "$INSTALL_DIR/"
chmod +x "$INSTALL_DIR/fpc-fingerprint" "$INSTALL_DIR/scripts/"*.sh
ln -sfn "$INSTALL_DIR/fpc-fingerprint" /usr/local/bin/fpc-fingerprint

echo
"$INSTALL_DIR/fpc-fingerprint" doctor || true
echo
echo "CLI terpasang: $(command -v fpc-fingerprint || echo /usr/local/bin/fpc-fingerprint)"
echo "Kalau doctor menampilkan error, normal sebelum driver dipasang."
echo "Pasang driver : sudo fpc-fingerprint install --yes"
echo "Daftarkan jari: fpc-fingerprint enroll"