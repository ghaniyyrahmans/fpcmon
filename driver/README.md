# libgusb 0.1.0 compatibility shim

`libgusb010-compat.so` is a small shim for use with libfprint 1.94.4 from
the official Lenovo package. Those binaries were built against the old
libgusb API (`LIBGUSB_0.1.0`), while Fedora 45 exposes the same symbols as
`LIBGUSB_0.2.8`. Without the shim, Lenovo's libfprint fails to load.

This shim is **not** a fingerprint driver. It only provides six symbols
(`g_usb_interface_get_class/subclass/protocol/number` and
`g_usb_device_get_interfaces/get_release`) and forwards them to the
installed libgusb 0.2.x. It is loaded only into the `fprintd` process via a
systemd `LD_PRELOAD` drop-in, not system-wide.

Files:
- `libgusb010-compat.so` — prebuilt shim binary (x86-64, not stripped).
- `gusb010.c` — C source of the shim.
- `gusb010.map` — version script exporting the symbols under the
  `LIBGUSB_0.1.0` name.

Rebuilding (e.g. for a different architecture):
```bash
gcc -shared -fPIC gusb010.c -o libgusb010-compat.so \
  -ldl -Wl,--version-script=gusb010.map
```

License: MIT, see `../LICENSE`. The shim code is our own compilation, not an
FPC driver and not proprietary Lenovo code. The official Lenovo archive
(`r1slm02w.zip`) and `libfpcbep.so` are not included in this repository;
the installer downloads them from Lenovo's official source or uses `--zip`
when the download fails. Use it only if you have the right to use that
archive.