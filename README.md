# fpcmon

Perbaikan fingerprint sensor Lenovo **FPC 10a5:9800** (FPC Match-on-Host)
di Fedora, terutama untuk login KDE Plasma (`plasmalogin`), lock screen,
dan `sudo`.

> English summary: this repo fixes an FPC 10a5:9800 fingerprint device on
> Fedora/KDE Plasma. It installs Lenovo's libfprint/libfpcbep driver package,
> adds a small libgusb 0.1.0 compatibility shim, configures `pam_fprintd` for
> plasmalogin, and repairs the `libfprint-2.so.2` SONAME symlink that can
> still point to the old backup after replacing the library. The proprietary
> Lenovo archive is downloaded at install time and is not bundled.

Di Windows/Hello sidik jari biasa dipakai. Di Fedora/libfprint upstream,
`fprintd-list` sering memberi `No devices available` karena driver
`fpcmoh` belum ada. Proyek ini memasang biner driver/lib matcher dari paket
resmi Lenovo, menambah shim kompatibilitas libgusb, memodifikasi PAM
plasmalogin, dan memastikan symlink libfprint menunjuk ke biner baru.

## Cepat

Syarat: Fedora (uji di 45), KDE Plasma/plasmalogin, sensor 10a5:9800,
akses sudo, dan internet (atau arsip `r1slm02w.zip` lokal).

```bash
git clone https://github.com/ghaniyyrahmans/fpcmon.git
cd fpcmon

sudo ./install.sh                 # pasang CLI + file pendukung
sudo fpcmon install --yes
fpcmon enroll            # sebagai user biasa, BUKAN sudo
fpcmon verify
```

Setelah itu uji login (logout/login), lock/unlock, dan:

```bash
sudo -k && sudo true
```

Kalau unduh resmi Lenovo gagal, pakai arsip lokal:

```bash
sudo fpcmon install --yes --zip /path/to/r1slm02w.zip
```

Kalau hanya ingin memeriksa status tanpa mengubah apa pun:

```bash
fpcmon doctor
```

CLI juga bisa dijalankan langsung dari repo tanpa menginstal:

```bash
sudo ./fpcmon install --yes
./fpcmon enroll
```

`install.sh` hanya menginstal CLI/file pendukung; driver tetap memerlukan
`fpcmon install --yes` (root). `enroll`/`verify` harus dijalankan
sebagai pengguna biasa, bukan `sudo`.

## CLI

| Perintah | Fungsi | Root? |
|---|---|---|
| `fpcmon doctor [--json]` | Cek sensor, libfprint/fpcmoh, symlink, shim/dropin, PAM, fprintd, versionlock. Tidak mengubah sistem. | Tidak |
| `fpcmon install --yes [--zip PATH] [--keep-workdir]` | Pasang driver Lenovo, shim, udev, drop-in, PAM, lock libfprint, perbaiki symlink. | Ya |
| `fpcmon uninstall` | Kembalikan libfprint/PAM/udev, hapus shim/dropin/versionlock. | Ya |
| `fpcmon fix-symlink` | Perbaiki `/usr/lib64/libfprint-2.so.2` ke `libfprint-2.so.2.0.0`, restart fprintd. | Ya |
| `fpcmon repair [--zip PATH]` | Install ulang file + perbaiki symlink setelah update distro merusaknya. | Ya |
| `fpcmon enroll` | Daftarkan sidik jari (`fprintd-enroll`). | Tidak (user) |
| `fpcmon verify` | Uji sidik jari terdaftar (`fprintd-verify`). | Tidak (user) |
| `fpcmon --version` | Versi CLI. | — |

`doctor` keluar 0 bila tidak ada error, 1 bila ada error; peringatan tidak
menyebabkan exit 1. Format `--json` berguna untuk skrip/monitoring.

## Yang diperbaiki dan mengapa

1. **Driver fpcmoh.** libfprint Fedora 45 (1.94.100) belum mendukung
   10a5:9800; driver `fpcmoh` belum merge upstream. Paket resmi Lenovo
   (`r1slm02w.zip`) memuat libfprint 1.94.4 + `libfpcbep.so` (matcher
   proprietary FPC) yang sudah mendukung sensor.
2. **Shim libgusb.** Biner Lenovo dibuild dengan API libgusb 0.1.0
   (`LIBGUSB_0.1.0`), sedangkan Fedora 45 punya 0.2.8. Tanpa shim, libfprint
   Lenovo gagal dimuat. `libgusb010-compat.so` hanya meneruskannya ke
   libgusb 0.2.x; dimuat ke `fprintd` lewat drop-in systemd, bukan ke
   seluruh sistem.
3. **PAM plasmalogin.** `/etc/pam.d/system-auth` sering sudah memuat
   `pam_fprintd` untuk sudo/lock, tetapi `plasmalogin` memakai
   `password-auth` sehingga login tidak memakai sidik jari. Installer
   menambahkan:
   ```
   auth sufficient pam_fprintd.so timeout=10 max-tries=2
   ```
   setelah baris `auth` pertama dan sebelum `substack password-auth`.
4. **Symlink SONAME.** Setelah `/usr/lib64/libfprint-2.so.2.0.0` diganti,
   `/usr/lib64/libfprint-2.so.2` bisa masih menunjuk ke
   `libfprint-2.so.2.0.0.bak` (lib lama). fprintd memakai symlink, bukan
   file `.so.2.0.0` langsung, sehingga ia tetap memakai lib lama dan
   melaporkan `No devices available`. Ini bug yang terjadi pada skrip
   versi awal. Engine sekarang memanggil `fix_libfprint_symlink()` setelah
   instalasi dan memverifikasi target symlink di `verify_install()`; CLI
   punya `fix-symlink` untuk memperbaiki cepat.
5. **Versionlock.** `dnf versionlock add libfprint` mencegah pembaruan
   dnf menimpa biner Lenovo. Jika Fedora sudah memberi libfprint yang
   mendukung sensor, hapus kunci lalu pasang ulang libfprint distro sesuai
   kebutuhan.

## Yang dipasang

- `/usr/lib64/libfprint-2.so.2.0.0` — biner Lenovo (asli → `.bak`)
- `/usr/lib64/libfprint-2.so.2` — symlink ke `libfprint-2.so.2.0.0`
- `/usr/lib64/libfpcbep.so` — matcher proprietary FPC (asli → `.bak`)
- `/usr/lib64/libgusb010-compat.so` — shim kompatibilitas
- `/etc/udev/rules.d/60-libfprint-2-device-fpc.rules` (asli → `.bak`)
- `/etc/systemd/system/fprintd.service.d/zz-fpc-compat.conf` — `LD_PRELOAD` shim untuk fprintd
- `/etc/pam.d/plasmalogin` — baris `pam_fprintd` (asli → `.bak`)
- `dnf versionlock libfprint`
- Log: `/var/log/fpcmon.log`

Semua file yang diganti/disimpan diberi suffix `.bak` bila belum ada.
`uninstall` memulihkan dari `.bak`; bila `.bak` tidak ada, libfprint
dipasang ulang dari RPM. `uninstall` juga menghapus shim, drop-in, aturan
udev tambahan, dan versionlock.

## Uji

Setelah instal, sebagai user biasa:

```bash
fpcmon enroll     # ikuti 3 swipe per jari
fpcmon verify     # uji sidik jari terdaftar
```

Uji login:

- Logout, lalu login di layar Plasma Login.
- Jika tidak ada prompt sidik jari, tekan Enter/klik Login lalu tempelkan
  jari; `pam_fprintd` menunggu 10 detik sebelum meminta password.
- Coba lock screen dan unlock dengan sidik jari.
- Coba `sudo -k && sudo true`.

Jika login tidak memakai sidik jari: pastikan baris `pam_fprintd` ada di
file PAM service yang aktif (`loginctl` menampilkan `Service=`), bukan hanya
`system-auth`. Jalankan ulang `sudo fpcmon install --yes` agar
`/etc/pam.d/plasmalogin` dibuat ulang dari sumber paket. Perhatikan bahwa
installer memuat ulang fprintd dan meminta konfirmasi; simpan pekerjaan
sebelum itu.

## Troubleshooting

**`No devices available` setelah install**
1. `fpcmon doctor` — lihat apakah libfprint memuat `fpcmoh` dan
   symlink menunjuk ke `.so.2.0.0`.
2. `sudo fpcmon fix-symlink` — perbaiki symlink, restart fprintd.
3. `sudo fpcmon install --yes` — pasang ulang dengan engine yang
   sudah memperbaiki symlink.
4. `journalctl -u fprintd -n 100 --no-pager` dan
   `dmesg | grep -iE 'fpc|fingerprint|10a5'`.
5. Pastikan sensor terdeteksi: `lsusb | grep 10a5:9800`.

**Enroll gagal**
- `fprintd-list "$USER"` harus menunjukkan device, bukan `No devices available`.
- Coba jari lain; pastikan jari bersih dan fusible sensor tidak terhalangi.
- Lihat log instalasi dan `journalctl -u fprintd`.
- Jangan flash firmware sembarangan; FW sensor saat ini
  `27.26.23.18`. Gunakan installer resmi Lenovo bila memang perlu.

**Login tidak memakai sidik jari**
- Cek `loginctl` service aktif dan `/etc/pam.d/<service>`.
- Jalankan ulang installer; itu membuat ulang `/etc/pam.d/plasmalogin`.
- Beberapa versi Plasma Login tidak menampilkan indikator sidik jari;
  coba tekan Enter/klik Login lalu swipe.
- Untuk sudo/lock, pastikan `/etc/pam.d/system-auth` memuat `pam_fprintd`
  dan `authselect current` menampilkan `with-fingerprint` bila relevan.
  Installer ini fokus ke login plasmalogin; jangan mengubah PAM lain
  tanpa backup.

**dnf menimpa libfprint**
- Cek `dnf versionlock list`; pastikan `libfprint` ada.
- Jika ingin upgrade libfprint dari Fedora: `sudo dnf versionlock delete libfprint`,
  lalu pasang ulang libfprint distro dan evaluasi shim/PAM. Installer
  versi ini mengunci libfprint agar biner Lenovo tidak tertimpa.

**Setelah update Fedora/dnf besar, fingerprint rusak lagi**
Update bisa menimpa libfprint atau PAM. Perbaiki sekali jalan:
```bash
sudo fpcmon repair            # install ulang file + perbaiki symlink + verifikasi
fpcmon doctor                 # pastikan semua OK
```
Bila unduh Lenovo gagal, tambahkan `--zip /path/to/r1slm02w.zip`. `repair`
memakai jalur instalasi yang sama (idempoten) dan tidak menyentuh data
sidik jari di `/var/lib/fprint`.

**Uninstall/rollback**
```bash
sudo fpcmon uninstall     # driver/PAM/udev/shim/versionlock
./uninstall.sh                     # juga menghapus CLI/support di /usr/local
```
Jika install gagal total dan tidak ada `.bak`, `uninstall` mencoba
memasang ulang libfprint dari RPM. Simpan hasil enroll? Data sidik jari
ada di `/var/lib/fprint`; uninstall driver tidak selalu menghapusnya, tetapi
fingerprints lama tidak akan dipakai tanpa libfprint yang mendukungnya.

## Keamanan dan lisensi

- Proyek ini mengganti library sistem dan memodifikasi PAM. Gunakan di
  mesin yang bisa direset/backup. Tidak ada jaminan resmi dari Lenovo/Fedora.
- Arsip resmi Lenovo `r1slm02w.zip` dan `libfpcbep.so` bersifat proprietary
  dan **tidak disertakan** dalam repositori. Installer mengunduhnya dari
  URL resmi Lenovo atau memakai `--zip`. Gunakan hanya bila Anda memiliki
  hak guna terhadap arsip tersebut.
- Shim `libgusb010-compat.so` dan kode CLI/engine diizinkan MIT; lihat
  `LICENSE`. Shim bukan driver sidik jari.
- Jangan pernah memasukkan kredensial, kunci, atau arsip proprietary ke
  repo publik. `.gitignore` mengabaikan `*.zip`, `*.bak`, dan `*.log`.

## Pengembangan/uji

```bash
python3 tests/test_cli.py
python3 tests/test_install_harness.py   # Fedora + unshare -Ur; sandbox, tidak menyentuh sistem
```

`tests/test_install_harness.py` membuat root palsu, paket sintetis, dan stub
`dnf/systemctl/runuser/fprintd-list`, lalu menguji install/uninstall:
symlink libfprint, backup, PAM, drop-in, shim, dan pemulihan. CI menjalankan
syntax check, CLI test, dan harness (dilewati di non-Fedora).

## Lisensi

Kode CLI/engine/shim: MIT (`LICENSE`). Biner/arsip proprietary Lenovo tidak
disertakan; lihat catatan pada `LICENSE` dan `driver/README.md`.