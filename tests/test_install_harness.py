#!/usr/bin/env python3
"""Test the install/uninstall engine in a sandbox (user-namespace root + fake paths).

Does not touch the real system. Run: python3 tests/test_install_harness.py
"""

from __future__ import annotations

import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
ENGINE = ROOT / "scripts" / "fpc-engine.sh"
SHIM = ROOT / "driver" / "libgusb010-compat.so"

STOCK_LIB = b"dummy stock libfprint fpcmoh"
NEW_LIB = b"new libfprint with the fpcmoh driver"
NEW_BEP = b"new libfpcbep"
OLD_BEP = b"old libfpcbep"
NEW_UDEV = b'ACTION=="add", SUBSYSTEM=="usb", SYMLINK+="fpc0"\n'
OLD_UDEV = b"# original udev rule\n"
OLD_PAM_DST = b"auth include password-auth\nauth required pam_unix.so\n"
NEW_PAM_MARKER = b"pam_fprintd.so timeout=10 max-tries=2"


def run(cmd: list[str], env: dict[str, str] | None = None, cwd: pathlib.Path | None = None):
    return subprocess.run(cmd, text=True, capture_output=True, env=env, cwd=cwd)


def make_stubs(bin_dir: pathlib.Path) -> None:
    bin_dir.mkdir(parents=True, exist_ok=True)
    scripts = {
        "dnf": """#!/usr/bin/env bash
case "$*" in
  "versionlock list") echo "libfprint-1.94.4-1.fc45"; exit 0 ;;
  "versionlock add libfprint"|"versionlock delete libfprint") exit 0 ;;
  "install -y fprintd fprintd-pam unzip curl"|"install -y python3-dnf-plugin-versionlock") exit 0 ;;
  "reinstall -y libfprint") exit 0 ;;
esac
exit 0
""",
        "systemctl": "#!/usr/bin/env bash\nexit 0\n",
        "udevadm": "#!/usr/bin/env bash\nexit 0\n",
        "ldconfig": "#!/usr/bin/env bash\nexit 0\n",
        "restorecon": "#!/usr/bin/env bash\nexit 0\n",
        "runuser": """#!/usr/bin/env bash
while [[ $# -gt 0 ]]; do
  case "$1" in
    -u) shift 2 ;;
    --) shift; break ;;
    *) break ;;
  esac
done
exec "$@"
""",
        "fprintd-list": """#!/usr/bin/env bash
echo "found 1 devices"
echo "Device at /net/reactivated/Fprint/Device/0"
echo "Using device /net/reactivated/Fprint/Device/0"
echo "Listing enrolled fingers:"
echo " - #0: right-index-finger"
exit 0
""",
        "lsusb": """#!/usr/bin/env bash
echo "Bus 003 Device 003: ID 10a5:9800 FPC FPC Sensor Controller L:0002 FW:27.26.23.18"
exit 0
""",
    }
    for name, content in scripts.items():
        p = bin_dir / name
        p.write_text(content)
        p.chmod(0o755)


def make_fake(root: pathlib.Path) -> None:
    for d in (
        "usr/lib64/security",
        "usr/lib/pam.d",
        "etc/pam.d",
        "etc/systemd/system/fprintd.service.d",
        "etc/udev/rules.d",
        "var/log",
        "driver",
        "scripts",
    ):
        (root / d).mkdir(parents=True, exist_ok=True)

    # All original files (before the installer).
    (root / "usr/lib64/libfprint-2.so.2.0.0").write_bytes(STOCK_LIB)
    (root / "usr/lib64/libfprint-2.so.2.0.0.bak").write_bytes(STOCK_LIB)
    os.symlink("libfprint-2.so.2.0.0.bak", root / "usr/lib64/libfprint-2.so.2")
    (root / "usr/lib64/security/pam_fprintd.so").write_bytes(b"dummy pam module")
    (root / "usr/lib64/libfpcbep.so").write_bytes(OLD_BEP)
    (root / "usr/lib/pam.d/plasmalogin").write_bytes(OLD_PAM_DST)
    (root / "etc/pam.d/plasmalogin").write_bytes(OLD_PAM_DST)
    (root / "etc/udev/rules.d/60-libfprint-2-device-fpc.rules").write_bytes(OLD_UDEV)

    # Synthetic package with the internal paths the engine looks for.
    with zipfile.ZipFile(root / "driver/r1slm02w.zip", "w") as z:
        z.writestr("install_libfprint/1.94.4/x86_64/libfprint-2.so.2.0.0", NEW_LIB)
        z.writestr("install_fpc/libfpcbep.so", NEW_BEP)
        z.writestr("lib/udev/rules.d/60-libfprint-2-device-fpc.rules", NEW_UDEV)

    shutil.copy2(SHIM, root / "driver/libgusb010-compat.so")

    # Engine inside the fake root, absolute paths rewritten to the fake root.
    src = ENGINE.read_text()
    for old, new in (
        ("/usr/lib64", str(root / "usr/lib64")),
        ("/usr/lib/pam.d", str(root / "usr/lib/pam.d")),
        ("/etc/pam.d", str(root / "etc/pam.d")),
        ("/etc/systemd/system", str(root / "etc/systemd/system")),
        ("/etc/udev/rules.d", str(root / "etc/udev/rules.d")),
        ("/var/log", str(root / "var/log")),
    ):
        src = src.replace(old, new)
    engine = root / "scripts/fpc-engine.sh"
    engine.write_text(src)
    engine.chmod(0o755)


def env_with_stubs(root: pathlib.Path) -> dict[str, str]:
    env = os.environ.copy()
    env["PATH"] = f"{root}/stubs:{env['PATH']}"
    env["HOME"] = str(root)
    return env


def run_in_root(root: pathlib.Path, args: list[str]) -> subprocess.CompletedProcess[str]:
    return run(["unshare", "-Ur", "bash", str(root / "scripts/fpc-engine.sh"), *args], env=env_with_stubs(root), cwd=root)


def check_install(root: pathlib.Path) -> list[str]:
    errors: list[str] = []
    link = root / "usr/lib64/libfprint-2.so.2"
    if not link.is_symlink() or os.readlink(link) != "libfprint-2.so.2.0.0":
        errors.append(f"wrong libfprint symlink: {os.readlink(link) if link.is_symlink() else link!r}")
    if (root / "usr/lib64/libfprint-2.so.2.0.0").read_bytes() != NEW_LIB:
        errors.append("new libfprint not installed")
    if (root / "usr/lib64/libfprint-2.so.2.0.0.bak").read_bytes() != STOCK_LIB:
        errors.append("old libfprint backup incorrect")
    if (root / "usr/lib64/libfpcbep.so").read_bytes() != NEW_BEP:
        errors.append("new libfpcbep not installed")
    if (root / "usr/lib64/libfpcbep.so.bak").read_bytes() != OLD_BEP:
        errors.append("old libfpcbep backup incorrect")
    if (root / "etc/udev/rules.d/60-libfprint-2-device-fpc.rules").read_bytes() != NEW_UDEV:
        errors.append("new udev rule not installed")
    if (root / "etc/udev/rules.d/60-libfprint-2-device-fpc.rules.bak").read_bytes() != OLD_UDEV:
        errors.append("old udev backup incorrect")
    pam = (root / "etc/pam.d/plasmalogin").read_bytes()
    if NEW_PAM_MARKER not in pam:
        errors.append("PAM missing pam_fprintd")
    for original_line in (b"auth include password-auth", b"auth required pam_unix.so"):
        if original_line not in pam:
            errors.append(f"PAM missing original line: {original_line!r}")
    if (root / "etc/pam.d/plasmalogin.bak").read_bytes() != OLD_PAM_DST:
        errors.append("old PAM backup incorrect")
    dropin = root / "etc/systemd/system/fprintd.service.d/zz-fpc-compat.conf"
    fake_shim = root / "usr/lib64/libgusb010-compat.so"
    if f"LD_PRELOAD={fake_shim}" not in dropin.read_text():
        errors.append("systemd drop-in incorrect")
    if not (root / "usr/lib64/libgusb010-compat.so").exists():
        errors.append("shim not installed")
    if not (root / "var/log/fpcmon.log").exists():
        errors.append("install log not created")
    return errors


def check_uninstall(root: pathlib.Path) -> list[str]:
    errors: list[str] = []
    if (root / "usr/lib64/libfprint-2.so.2.0.0").read_bytes() != STOCK_LIB:
        errors.append("libfprint not restored from backup")
    link = root / "usr/lib64/libfprint-2.so.2"
    if not link.is_symlink() or os.readlink(link) != "libfprint-2.so.2.0.0":
        errors.append("libfprint symlink not restored")
    if (root / "usr/lib64/libfpcbep.so").read_bytes() != OLD_BEP:
        errors.append("libfpcbep not restored")
    if (root / "etc/udev/rules.d/60-libfprint-2-device-fpc.rules").read_bytes() != OLD_UDEV:
        errors.append("udev rule not restored")
    if (root / "etc/pam.d/plasmalogin").read_bytes() != OLD_PAM_DST:
        errors.append("PAM not restored")
    if (root / "usr/lib64/libgusb010-compat.so").exists():
        errors.append("shim not removed")
    if (root / "etc/systemd/system/fprintd.service.d/zz-fpc-compat.conf").exists():
        errors.append("systemd drop-in not removed")
    return errors


def main() -> int:
    if not ENGINE.is_file() or not SHIM.is_file():
        print("FAIL: engine/shim not found", file=sys.stderr)
        return 1
    if not any(
        line.startswith("ID=fedora")
        for line in pathlib.Path("/etc/os-release").read_text().splitlines()
    ):
        print("SKIP: this test only runs on Fedora")
        return 0
    if run(["unshare", "-Ur", "true"]).returncode != 0:
        print("SKIP: unshare -Ur not available")
        return 0

    with tempfile.TemporaryDirectory(prefix="fpc-harness-") as tmp:
        root = pathlib.Path(tmp) / "fake"
        make_fake(root)
        make_stubs(root / "stubs")

        p = run_in_root(root, ["install", "--yes", "--zip", str(root / "driver/r1slm02w.zip")])
        print("--- install (stdout) ---")
        print(p.stdout)
        if p.returncode != 0:
            print("--- install (stderr) ---")
            print(p.stderr)
            print("FAIL: install failed")
            return 1
        errors = check_install(root)
        if errors:
            print("FAIL: install")
            for e in errors:
                print(" -", e)
            return 1
        print("OK: install + symlink + PAM + drop-in + backups")

        p = run_in_root(root, ["uninstall"])
        print("--- uninstall (stdout) ---")
        print(p.stdout)
        if p.returncode != 0:
            print("--- uninstall (stderr) ---")
            print(p.stderr)
            print("FAIL: uninstall failed")
            return 1
        errors = check_uninstall(root)
        if errors:
            print("FAIL: uninstall")
            for e in errors:
                print(" -", e)
            return 1
        print("OK: uninstall restored the original state")
        print("ALL PASSED")
        return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:  # noqa: BLE001
        print(f"FAIL: exception: {exc}", file=sys.stderr)
        raise SystemExit(1)