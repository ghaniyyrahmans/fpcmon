# fpcmon

Fix the Lenovo **FPC 10a5:9800** fingerprint sensor (FPC Match-on-Host) on
Fedora — mainly for KDE Plasma login (`plasmalogin`), lock screen, and
`sudo`. Works where Windows Hello works but Linux shows `No devices
available`.

It works with many machines that ship this sensor: ThinkPad E14/E15, some
IdeaBooks, and other laptops with an FPC Match-on-Host controller. Run
`fpcmon doctor` on your machine to see if yours matches.

## What it does

1. **fpcmoh driver.** Fedora's libfprint does not support 10a5:9800 yet
   (the `fpcmoh` driver is not merged upstream). The official Lenovo
   package (`r1slm02w.zip`) ships libfprint 1.94.4 + `libfpcbep.so` that do
   support it.
2. **libgusb shim.** The Lenovo binaries were built against libgusb 0.1.0
   (`LIBGUSB_0.1.0`) while Fedora 45 provides 0.2.8. A small shim,
   `libgusb010-compat.so`, forwards the old symbols to the new libgusb; it
   is loaded only into `fprintd` via a systemd drop-in, not system-wide.
3. **PAM plasmalogin.** `/etc/pam.d/system-auth` often already has
   `pam_fprintd` for sudo/lock, but `plasmalogin` uses `password-auth`, so
   login does not offer fingerprint. The installer adds:
   ```
   auth sufficient pam_fprintd.so timeout=10 max-tries=2
   ```
   after the first `auth` line and before the `substack password-auth`.
4. **SONAME symlink.** After `/usr/lib64/libfprint-2.so.2.0.0` is replaced,
   `/usr/lib64/libfprint-2.so.2` may still point at
   `libfprint-2.so.2.0.0.bak` (the old library). fprintd loads via the
   symlink, so it keeps using the old lib and reports
   `No devices available`. The engine now always fixes the symlink and
   verifies it.
5. **Versionlock.** `dnf versionlock add libfprint` keeps updates from
   overwriting the Lenovo binary.

## Quick start

Requirements: Fedora (tested on 45), KDE Plasma/plasmalogin, the 10a5:9800
sensor, sudo access, and internet (or a local `r1slm02w.zip`).

```bash
git clone https://github.com/ghaniyyrahmans/fpcmon.git
cd fpcmon

sudo ./install.sh                 # install the CLI + support files
sudo fpcmon install --yes         # install the driver + shim + PAM
fpcmon enroll                     # as a regular user, NOT sudo
fpcmon verify
```

Then test login (log out/in), lock/unlock, and:

```bash
sudo -k && sudo true
```

If the Lenovo download fails, use a local archive:

```bash
sudo fpcmon install --yes --zip /path/to/r1slm02w.zip
```

To just check the status without changing anything:

```bash
fpcmon doctor
```

The CLI can also be run straight from the repo without installing:

```bash
sudo ./fpcmon install --yes
./fpcmon enroll
```

`install.sh` only installs the CLI/support files; the driver still needs
`fpcmon install --yes` (root). `enroll`/`verify` must run as a regular
user, not `sudo`.

## CLI

| Command | What it does | Root? |
|---|---|---|
| `fpcmon doctor [--json]` | Check sensor, libfprint/fpcmoh, symlink, shim/drop-in, PAM, fprintd, versionlock. Read-only. | No |
| `fpcmon install --yes [--zip PATH] [--keep-workdir]` | Install the Lenovo driver, shim, udev rule, drop-in, PAM; pin libfprint; fix the symlink. | Yes |
| `fpcmon repair [--zip PATH]` | Reinstall files + fix the symlink after a distro update breaks it. | Yes |
| `fpcmon uninstall` | Restore libfprint/PAM/udev; remove shim/drop-in/versionlock. | Yes |
| `fpcmon fix-symlink` | Repair `/usr/lib64/libfprint-2.so.2` to `libfprint-2.so.2.0.0`, restart fprintd. | Yes |
| `fpcmon enroll` | Enroll a finger (`fprintd-enroll`). | No (user) |
| `fpcmon verify` | Test an enrolled finger (`fprintd-verify`). | No (user) |
| `fpcmon -V` | Version. | — |

`doctor` exits 0 when there are no errors and 1 when there are; warnings do
not affect the exit code. `--json` is for scripts/monitoring.

## What gets installed

- `/usr/lib64/libfprint-2.so.2.0.0` — Lenovo binary (original → `.bak`)
- `/usr/lib64/libfprint-2.so.2` — symlink to `libfprint-2.so.2.0.0`
- `/usr/lib64/libfpcbep.so` — proprietary FPC matcher (original → `.bak`)
- `/usr/lib64/libgusb010-compat.so` — compatibility shim
- `/etc/udev/rules.d/60-libfprint-2-device-fpc.rules` (original → `.bak`)
- `/etc/systemd/system/fprintd.service.d/zz-fpc-compat.conf` — `LD_PRELOAD` shim for fprintd
- `/etc/pam.d/plasmalogin` — `pam_fprintd` line (original → `.bak`)
- `dnf versionlock libfprint`
- Log: `/var/log/fpcmon.log`

Every replaced file is first copied to a `.bak` (unless one already
exists). `uninstall` restores from `.bak`; if there is no `.bak`, libfprint
is reinstalled from the RPM. It also removes the shim, drop-in, udev rule,
and versionlock.

## Testing

After installing, as a regular user:

```bash
fpcmon enroll     # 3 presses per finger
fpcmon verify     # test the enrolled finger
```

Login tests:

- Log out, then log in on the Plasma Login screen.
- If there is no fingerprint prompt, press Enter/click Login then touch the
  sensor; `pam_fprintd` waits up to 10 seconds before asking for a password.
- Try the lock screen and unlock with your finger.
- Try `sudo -k && sudo true`.

If login does not use fingerprint: make sure the `pam_fprintd` line is in
the PAM file of the active login service (`loginctl` shows `Service=`), not
just `system-auth`. Re-run `sudo fpcmon install --yes` so
`/etc/pam.d/plasmalogin` is regenerated from the package. Note the
installer restarts fprintd and asks for confirmation; save your work first.

## Troubleshooting

**`No devices available` after install**
1. `fpcmon doctor` — check that libfprint has `fpcmoh` and the symlink
   points at `.so.2.0.0`.
2. `sudo fpcmon fix-symlink` — fix the symlink, restart fprintd.
3. `sudo fpcmon install --yes` — reinstall with the engine that fixes the
   symlink.
4. `journalctl -u fprintd -n 100 --no-pager` and
   `dmesg | grep -iE 'fpc|fingerprint|10a5'`.
5. Make sure the sensor is visible: `lsusb | grep 10a5:9800`.

**Enroll fails**
- `fprintd-list "$USER"` must show a device, not `No devices available`.
- Try another finger; make sure the finger and sensor are clean and dry.
- Check the install log and `journalctl -u fprintd`.
- Do not flash the sensor firmware casually (current FW on the test
  machine: `27.26.23.18`). Use Lenovo's official installer only if truly
  needed.

**Login does not use fingerprint**
- Check the active session's PAM service (`loginctl`) and
  `/etc/pam.d/<service>`.
- Re-run the installer; it regenerates `/etc/pam.d/plasmalogin`.
- Some Plasma Login versions show no fingerprint indicator; press
  Enter/click Login, then swipe.
- For sudo/lock, make sure `/etc/pam.d/system-auth` contains `pam_fprintd`
  and, where relevant, `authselect current` shows `with-fingerprint`.
  This installer focuses on plasmalogin; do not edit other PAM files
  without a backup.

**A distro update broke fingerprint again**
Updates can overwrite libfprint or PAM. Fix it in one shot:
```bash
sudo fpcmon repair            # reinstall files + fix symlink + verify
fpcmon doctor                 # confirm everything is OK
```
If the Lenovo download fails, add `--zip /path/to/r1slm02w.zip`. `repair`
uses the same idempotent install path and does not touch fingerprint data
in `/var/lib/fprint`.

**dnf overwrote libfprint**
- Check `dnf versionlock list`; make sure `libfprint` is pinned.
- To upgrade libfprint from Fedora anyway:
  `sudo dnf versionlock delete libfprint`, reinstall the distro libfprint,
  and re-evaluate the shim/PAM.

**Uninstall/rollback**
```bash
sudo fpcmon uninstall     # driver/PAM/udev/shim/versionlock
./uninstall.sh            # also removes the CLI/support from /usr/local
```
If the install failed badly and there is no `.bak`, `uninstall` reinstalls
libfprint from the RPM. Fingerprint data lives in `/var/lib/fprint`;
uninstalling the driver does not necessarily delete it, but old prints are
not usable without a libfprint that supports the sensor.

## Safety and licensing

- This project replaces a system library and modifies PAM. Use it on
  machines you can reset/reinstall. No official endorsement by
  Lenovo/Fedora.
- The official Lenovo archive `r1slm02w.zip` and `libfpcbep.so` are
  proprietary and are **not** included in this repository. The installer
  downloads them from Lenovo's official URL or uses `--zip`. Use it only
  if you have the right to use that archive.
- The `libgusb010-compat.so` shim and the CLI/engine code are MIT-licensed;
  see `LICENSE`. The shim is not a fingerprint driver.
- Never commit credentials, keys, or proprietary archives to a public
  repo. `.gitignore` excludes `*.zip`, `*.bak`, and `*.log`.

## Development / tests

```bash
python3 tests/test_cli.py
python3 tests/test_install_harness.py   # Fedora + unshare -Ur; sandbox, does not touch the system
```

`tests/test_install_harness.py` builds a fake root, a synthetic driver
package, and stubs for `dnf/systemctl/runuser/fprintd-list`, then tests
install/uninstall: the libfprint symlink, backups, PAM, the drop-in, the
shim, and restoration. CI runs syntax checks, the CLI test, and the harness
(skipped on non-Fedora).

## License

CLI/engine/shim code: MIT (`LICENSE`). Proprietary Lenovo binaries/archives
are not included; see the notes in `LICENSE` and `driver/README.md`.