# Shim kompatibilitas libgusb 0.1.0

`libgusb010-compat.so` adalah shim kecil yang dibuat untuk pemakaian dengan
libfprint versi 1.94.4 dari paket resmi Lenovo. Biner itu dibuild dengan
API libgusb versi lama (`LIBGUSB_0.1.0`), sedangkan Fedora 45 mengekspos
simbol yang sama sebagai `LIBGUSB_0.2.8`. Tanpa shim, libfprint Lenovo
gagal dimuat.

Shim ini **bukan** driver sidik jari. Ia hanya menyediakan enam simbol
`g_usb_interface_get_class/subclass/protocol/number` dan
`g_usb_device_get_interfaces/get_release`, lalu meneruskannya ke libgusb
0.2.x yang sudah terpasang. Dimuatnya dibatasi pada proses `fprintd`
melalui drop-in systemd `LD_PRELOAD`, bukan ke seluruh sistem.

Berkas:
- `libgusb010-compat.so` — biner shim (x86-64, bukan stripped).
- `gusb010.c` — sumber C shim.
- `gusb010.map` — version script untuk mengekspos simbol dengan nama
  `LIBGUSB_0.1.0`.

Membangun ulang (misalnya jika arsitektur berbeda):
```bash
gcc -shared -fPIC gusb010.c -o libgusb010-compat.so \
  -ldl -Wl,--version-script=gusb010.map
```

Lisensi: MIT lihat `../LICENSE`. Kode shim adalah hasil modifikasi/kompilasi
kita, bukan driver FPC dan bukan biner proprietary Lenovo. Arsip resmi
Lenovo (`r1slm02w.zip`) dan `libfpcbep.so` tidak disertakan dalam
repositori ini; installer mengunduhnya dari sumber resmi Lenovo atau
memakai `--zip` bila unduh gagal. Gunakan hanya bila Anda memiliki hak
guna terhadap arsip tersebut.