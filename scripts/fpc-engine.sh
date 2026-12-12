#!/usr/bin/env bash
# ============================================================================
# fpc-engine.sh — engine instal/uninstall/check untuk fpc-fingerprint-fedora
#
# Sensor: FPC 10a5:9800 (FPC Match-on-Host), umum di ThinkPad E14/E15/IdeaBook.
# Fedora 45 (uji), KDE Plasma Login (plasmalogin).
#
# Kenapa perlu skrip ini:
#   - libfprint upstream belum mendukung 10a5:9800 (driver fpcmoh belum merge).
#   - Paket resmi Lenovo (r1slm02w.zip) memasang libfprint 1.94.4 + libfpcbep
#     yang mendukung sensor, tapi dibuild dengan libgusb API lama
#     (LIBGUSB_0.1.0), sedangkan Fedora 45 hanya punya LIBGUSB_0.2.8.
#   - Skrip ini memasang shim kompatibilitas libgusb, aturan udev, drop-in
#     systemd, pam_fprintd di plasmalogin, dan memperbaiki symlink SONAME
#     libfprint-2.so.2 (sering tertinggal di file .bak setelah mengganti lib).
#   - dnf versionlock mengunci libfprint agar pembaruan tidak menimpa biner.
#
# Penggunaan:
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
LOG="/var/log/fpc-fingerprint.log"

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
Penggunaan: bash $0 [install|uninstall|check] [opsi]

  install    (default) memasang driver FPC 10a5:9800 + shim + PAM
  uninstall mengembalikan libfprint/PAM/udev seperti semula
  check      menampilkan status saat ini (tidak mengubah apa pun)

Opsi install:
  --yes                  jangan tanya konfirmasi
  --zip PATH             pakai r1slm02w.zip lokal (jika unduh gagal)
  --keep-workdir         simpan direktori kerja sementara
  -h, --help             tampilkan bantuan ini

Catatan: install/uninstall perlu root, misalnya:
  sudo bash $0 install --yes
  sudo bash $0 uninstall
  bash $0 check
EOF
}

cleanup() {
  if [[ -n "${WORKDIR:-}" && -d "$WORKDIR" ]]; then
    if [[ "${KEEP_WORKDIR:-0}" == "1" ]]; then
      info "Direktori kerja disimpan: $WORKDIR"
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

  # Fallback: kompilasi dari sumber bila ada.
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
    info "Cadangan dibuat: $b"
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
      warn "Symlink $link menunjuk ke '$current'; mengarahkan ke '$target'."
      ln -sfn "$target" "$link"
    fi
  else
    ln -sfn "$target" "$link"
  fi
}

prepare_bundle() {
  local zip
  if [[ -n "$ZIP_OPT" ]]; then
    [[ -f "$ZIP_OPT" ]] || die "File zip tidak ditemukan: $ZIP_OPT"
    zip="$ZIP_OPT"
    info "Memakai paket driver: $zip"
  elif zip="$(find_zip)"; then
    info "Memakai paket driver: $zip"
  else
    section "Mengunduh driver resmi Lenovo"
    zip="${WORKDIR}/r1slm02w.zip"
    info "URL: https://download.lenovo.com/pccbbs/mobiles/r1slm02w.zip"
    curl -fL --retry 3 --connect-timeout 20 -o "$zip" \
      "https://download.lenovo.com/pccbbs/mobiles/r1slm02w.zip" \
      || die "Unduh gagal. Periksa koneksi, atau pakai --zip /path/r1slm02w.zip."
  fi

  section "Mengekstrak paket"
  unzip -oq "$zip" -d "$WORKDIR" || die "Gagal mengekstrak $zip"

  LIBFPRINT_SRC="$(find "$WORKDIR" -path '*/install_libfprint/*/libfprint-2.so.2.0.0' | head -n1)"
  LIBFPCBEP_SRC="$(find "$WORKDIR" -path '*/install_fpc/libfpcbep.so' | head -n1)"
  UDEV_SRC="$(find "$WORKDIR" -path '*/lib/udev/rules.d/60-libfprint-2-device-fpc.rules' | head -n1)"
  SHIM_SRC="$(find_shim)"

  [[ -f "$LIBFPRINT_SRC" ]] || die "libfprint-2.so.2.0.0 tidak ditemukan dalam paket."
  [[ -f "$LIBFPCBEP_SRC" ]] || die "libfpcbep.so tidak ditemukan dalam paket."
  [[ -f "$UDEV_SRC" ]] || die "Aturan udev fpc tidak ditemukan dalam paket."
  [[ -f "$SHIM_SRC" ]] || die "Shim libgusb010 tidak ditemukan (butuh driver/libgusb010-compat.so atau gusb010.c + gcc)."
}

check_distro() {
  grep -q '^ID=fedora' /etc/os-release || die "Skrip ini hanya untuk Fedora."
  info "Deteksi: $(. /etc/os-release; printf '%s' "$PRETTY_NAME")"
}

check_prereqs() {
  section "Memeriksa paket awal"
  dnf install -y fprintd fprintd-pam unzip curl >/dev/null \
    || die "Gagal menginstal paket fprintd/fprintd-pam/unzip/curl."
  [[ -f /usr/lib64/security/pam_fprintd.so ]] \
    || die "pam_fprintd.so tidak ditemukan; pastikan paket fprintd-pam terpasang."
}

check_sensor() {
  section "Memeriksa sensor"
  if ! sensor_present; then
    die "Sensor 10a5:9800 tidak terdeteksi. Cek 'lsusb', BIOS/UEFI, dan koneksi USB."
  fi
  lsusb | grep '10a5:9800' | sed 's/^/[INFO] /'
}

install_files() {
  section "Memasang library driver"
  backup_file "$LIBFPRINT"
  backup_file "$LIBFPCBEP"
  backup_file "$UDEV_RULE"

  install -m 0755 "$LIBFPRINT_SRC" "$LIBFPRINT"
  fix_libfprint_symlink
  install -m 0755 "$LIBFPCBEP_SRC" "$LIBFPCBEP"
  install -m 0644 "$UDEV_SRC" "$UDEV_RULE"
  install -m 0755 "$SHIM_SRC" "$SHIM"
  info "libfprint/libfpcbep/udev rule/shim dipasang."

  install -d "$DROPIN_DIR"
  cat > "$DROPIN" <<EOF
# Ditambahkan fpc-fingerprint: libfprint Lenovo butuh simbol libgusb 0.1.0.
[Service]
Environment=LD_PRELOAD=${SHIM}
EOF
  info "Drop-in systemd dibuat: $DROPIN"
}

install_pam() {
  section "Mengonfigurasi PAM untuk plasmalogin"
  if [[ ! -f "$PAM_SRC" ]]; then
    warn "$PAM_SRC tidak ditemukan; lewati konfigurasi PAM login."
    return 0
  fi

  backup_file "$PAM_DST"
  local tmp
  tmp="$(mktemp /tmp/plasmalogin.XXXXXX)" || die "Tidak bisa membuat file PAM sementara."
  # Sisipkan pam_fprintd setelah baris auth pertama (pam_selinux_permit),
  # sebelum substack password-auth.
  awk '{ print; if (!done && $0 ~ /^auth[[:space:]]/) {
           print "auth sufficient pam_fprintd.so timeout=10 max-tries=2";
           done=1
         } }' "$PAM_SRC" > "$tmp"
  chmod 0644 "$tmp"
  mv -f "$tmp" "$PAM_DST"
  chown root:root "$PAM_DST" 2>/dev/null || true
  ok "pam_fprintd ditambahkan ke $PAM_DST"
}

restart_services() {
  section "Memuat ulang udev dan fprintd"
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
  section "Mengunci versi libfprint"
  if ! rpm -q python3-dnf-plugin-versionlock >/dev/null 2>&1; then
    dnf install -y python3-dnf-plugin-versionlock >/dev/null 2>&1 \
      || warn "Gagal memasang plugin versionlock; lewati penguncian."
  fi
  if rpm -q python3-dnf-plugin-versionlock >/dev/null 2>&1; then
    if ! dnf versionlock list 2>/dev/null | grep -q '^libfprint'; then
      dnf versionlock add libfprint >/dev/null 2>&1 \
        && ok "libfprint dikunci (dnf versionlock)." \
        || warn "Gagal mengunci libfprint; tanyakan manual jika perlu."
    else
      ok "libfprint sudah dikunci."
    fi
  fi
}

verify_install() {
  section "Memverifikasi"

  local resolved
  resolved="$(readlink -f "$LIBFPRINT_SYMLINK" 2>/dev/null || true)"
  if [[ "$resolved" != "$LIBFPRINT" ]]; then
    die "Symlink $LIBFPRINT_SYMLINK menunjuk ke ${resolved:-<tidak ada>}, bukan $LIBFPRINT. Perbaiki: ln -sf $(basename "$LIBFPRINT") $LIBFPRINT_SYMLINK"
  fi

  if ! strings "$LIBFPRINT" 2>/dev/null | grep -q 'fpcmoh'; then
    die "libfprint terpasang tidak memuat driver fpcmoh. Pastikan paket Lenovo benar."
  fi

  if [[ ! -f "$LIBFPCBEP" || ! -f "$SHIM" || ! -f "$DROPIN" ]]; then
    die "Dependency libfpcbep/shim/dropin tidak lengkap."
  fi

  local user="${SUDO_USER:-$(logname 2>/dev/null || echo root)}"
  local out rootout
  out="$(runuser -u "$user" -- fprintd-list "$user" 2>&1 || true)"
  printf '%s\n' "$out"

  if grep -q 'No devices available' <<<"$out"; then
    rootout="$(fprintd-list root 2>&1 || true)"
    printf '%s\n' "$rootout"
    if grep -q 'No devices available' <<<"$rootout"; then
      die "Sensor masih tidak terdeteksi oleh libfprint. Cek: journalctl -u fprintd -n 100"
    fi
    warn "Akun pengguna tidak melihat device, tetapi root melihat. Coba logout/login ulang."
  fi

  if [[ -f "$PAM_DST" ]] && ! grep -q 'pam_fprintd' "$PAM_DST"; then
    die "PAM plasmalogin tidak memuat pam_fprintd."
  fi

  ok "Verifikasi dasar berhasil."
}

print_next_steps() {
  local user="${SUDO_USER:-$(logname 2>/dev/null || echo root)}"
  cat <<EOF

${C_GREEN}Instalasi selesai.${C_NC}

Langkah berikutnya (sebagai pengguna biasa, tanpa sudo):
  1. Daftarkan sidik jari:
       fprintd-enroll ${user}
     Tempelkan/jarikan 3 kali pada masing-masing jari yang diminta.

  2. Uji verifikasi:
       fprintd-verify ${user}

  3. Uji login:
     - Logout, lalu login di layar Plasma Login.
     - Jika tidak ada prompt sidik jari, tekan Enter/klik Login lalu tempelkan jari;
       pam_fprintd akan menunggu sampai timeout=10 detik sebelum meminta password.
     - Bisa juga tes lock screen: lock sesi, lalu unlock dengan sidik jari.

  4. Uji sudo:
       sudo -k && sudo true

Jika ada yang gagal:
  - Log: sudo tail -n 200 ${LOG}
  - fprintd: journalctl -u fprintd -n 100 --no-pager
  - Cek CLI: fpc-fingerprint doctor
  - Kembalikan semula: sudo fpc-fingerprint uninstall
EOF
}

do_install() {
  check_distro
  check_prereqs
  check_sensor

  section "Ringkasan perubahan"
  cat <<EOF
  - Mengganti ${LIBFPRINT} dengan biner Lenovo (driver fpcmoh).
  - Memperbaiki symlink ${LIBFPRINT_SYMLINK} ke ${LIBFPRINT}.
  - Memasang ${LIBFPCBEP} (pustaka matcher proprietary FPC).
  - Memasang shim ${SHIM} untuk kompatibilitas libgusb 0.1.0.
  - Menambah aturan udev ${UDEV_RULE}.
  - Menambah drop-in systemd LD_PRELOAD untuk fprintd.
  - Menambah pam_fprintd di ${PAM_DST}.
  - Mengunci paket libfprint agar dnf tidak menimpa biner ini.
  Semua file asli dipindah ke file .bak sebelum diubah.
EOF

  if [[ "$YES" != "1" ]]; then
    [[ -t 0 ]] || die "Jalankan dengan --yes jika tidak ada TTY."
    local ans
    read -r -p "Lanjutkan? [y/N] " ans
    [[ "${ans,,}" == y* ]] || die "Dibatalkan."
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
  section "Mengembalikan konfigurasi"

  if [[ -f "${LIBFPCBEP}.bak" ]]; then
    cp -a "${LIBFPCBEP}.bak" "$LIBFPCBEP"
  else
    rm -f "$LIBFPCBEP"
  fi

  if [[ -f "${LIBFPRINT}.bak" ]]; then
    cp -a "${LIBFPRINT}.bak" "$LIBFPRINT"
  else
    dnf reinstall -y libfprint >/dev/null 2>&1 || die "Gagal memasang ulang libfprint."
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

  ok "Uninstall selesai. Cek: fprintd-list ${SUDO_USER:-$USER} (seharusnya kembali ke 'No devices available' bila sensor tidak didukung oleh libfprint resmi)."
}

do_check() {
  local user="${SUDO_USER:-$USER}"
  section "Sensor"
  if sensor_present; then
    lsusb | grep '10a5:9800' | sed 's/^/  /'
  else
    echo "  10a5:9800 TIDAK terdeteksi"
  fi

  section "libfprint"
  if [[ -f "$LIBFPRINT" ]]; then
    echo "  path  : $LIBFPRINT"
    echo "  size  : $(stat -c%s "$LIBFPRINT") bytes"
    echo "  fpcmoh: $(strings "$LIBFPRINT" 2>/dev/null | grep -c 'fpcmoh' || true)"
  else
    echo "  $LIBFPRINT tidak ada"
  fi

  section "symlink libfprint"
  if [[ -L "$LIBFPRINT_SYMLINK" ]]; then
    echo "  $LIBFPRINT_SYMLINK -> $(readlink "$LIBFPRINT_SYMLINK")"
    echo "  resolved: $(readlink -f "$LIBFPRINT_SYMLINK" 2>/dev/null || true)"
  else
    echo "  $LIBFPRINT_SYMLINK bukan symlink atau tidak ada"
  fi

  section "libfpcbep / shim / drop-in"
  [[ -f "$LIBFPCBEP" ]] && ls -l "$LIBFPCBEP" || echo "  libfpcbep: tidak ada"
  [[ -f "$SHIM" ]] && ls -l "$SHIM" || echo "  shim: tidak ada"
  [[ -f "$DROPIN" ]] && { echo "  drop-in:"; sed 's/^/    /' "$DROPIN"; } || echo "  drop-in: tidak ada"

  section "PAM plasmalogin"
  if [[ -f "$PAM_DST" ]]; then
    grep -n 'pam_fprintd' "$PAM_DST" || echo "  pam_fprintd tidak ditemukan"
  else
    echo "  $PAM_DST tidak ada"
  fi

  section "fprintd"
  echo "  aktif: $(systemctl is-active fprintd 2>/dev/null || true)"
  echo "  fprintd-list $user:"
  if [[ $EUID -eq 0 ]]; then
    runuser -u "$user" -- fprintd-list "$user" 2>&1 | sed 's/^/    /' || true
  else
    fprintd-list "$user" 2>&1 | sed 's/^/    /' || true
  fi
}

# ---------------------------------------------------------------------------
# Argumen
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
      [[ $# -ge 2 ]] || die "--zip butuh path"
      ZIP_OPT="$2"
      shift 2
      ;;
    --keep-workdir) KEEP_WORKDIR=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "Argumen tidak dikenal: $1 (gunakan --help)" ;;
  esac
done

if [[ "$ACTION" == "check" ]]; then
  do_check
  exit 0
fi

if [[ $EUID -ne 0 ]]; then
  die "Instalasi/perbaikan perlu root. Jalankan: sudo bash $0 $ACTION"
fi

# Log untuk akses root.
if [[ "$ACTION" == "install" || "$ACTION" == "uninstall" ]]; then
  mkdir -p "$(dirname "$LOG")"
  exec > >(tee -a "$LOG") 2>&1
fi

case "$ACTION" in
  install) do_install ;;
  uninstall) do_uninstall ;;
esac