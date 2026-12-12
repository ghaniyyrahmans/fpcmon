#!/usr/bin/env python3
"""fpcmon — CLI perbaikan fingerprint FPC 10a5:9800 di Fedora."""

from __future__ import annotations

import argparse
import getpass
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

VERSION = "1.0.0"
PROGRAM = "fpcmon"
SENSOR_ID = "10a5:9800"

LIBFPRINT = Path("/usr/lib64/libfprint-2.so.2.0.0")
LIBFPRINT_SYMLINK = Path("/usr/lib64/libfprint-2.so.2")
LIBFPCBEP = Path("/usr/lib64/libfpcbep.so")
SHIM = Path("/usr/lib64/libgusb010-compat.so")
DROPIN = Path("/etc/systemd/system/fprintd.service.d/zz-fpc-compat.conf")
PAM_LOGIN = Path("/etc/pam.d/plasmalogin")
PAM_SYSTEM_AUTH = Path("/etc/pam.d/system-auth")
PAM_FPRINTD_SO = Path("/usr/lib64/security/pam_fprintd.so")
LOG = Path("/var/log/fpcmon.log")


def support_dir() -> Path:
    """Direktori proyek/support yang berisi fpcmon dan driver/."""
    return Path(__file__).resolve().parent.parent


def engine_path() -> Path:
    return support_dir() / "scripts" / "fpc-engine.sh"


def run(cmd: list[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(cmd, text=True, capture_output=True)


def current_user() -> str:
    if os.geteuid() == 0:
        return os.environ.get("SUDO_USER") or os.environ.get("USER") or "root"
    return os.environ.get("USER") or getpass.getuser()


def require_root(action: str) -> None:
    if os.geteuid() != 0:
        print(
            f"[ERROR] {action} perlu root. Jalankan: sudo fpcmon {action}",
            file=sys.stderr,
        )
        raise SystemExit(2)


def os_pretty() -> str:
    try:
        for line in Path("/etc/os-release").read_text().splitlines():
            if line.startswith("PRETTY_NAME="):
                return line.split("=", 1)[1].strip().strip('"')
    except OSError:
        pass
    return "unknown"


def sensor_lines() -> list[str]:
    if not shutil.which("lsusb"):
        return []
    p = run(["lsusb"])
    return [line for line in p.stdout.splitlines() if SENSOR_ID in line]


def fprintd_list(user: str) -> str:
    if not shutil.which("fprintd-list"):
        return ""
    p = run(["fprintd-list", user])
    return (p.stdout + p.stderr).strip()


def check_os() -> dict[str, Any]:
    try:
        data = dict(
            line.split("=", 1)
            for line in Path("/etc/os-release").read_text().splitlines()
            if "=" in line
        )
    except OSError:
        data = {}
    ident = data.get("ID", "").strip('"')
    level = "ok" if ident == "fedora" else "warning"
    return {
        "name": "sistem",
        "level": level,
        "detail": os_pretty() + (f" (ID={ident})" if ident else ""),
    }


def check_sensor() -> dict[str, Any]:
    lines = sensor_lines()
    if lines:
        return {
            "name": "sensor",
            "level": "ok",
            "detail": "\n".join(lines),
        }
    return {
        "name": "sensor",
        "level": "error",
        "detail": f"sensor {SENSOR_ID} tidak terdeteksi (cek lsusb, BIOS/UEFI, koneksi USB)",
    }


def check_libfprint() -> dict[str, Any]:
    exists = LIBFPRINT.is_file()
    size = LIBFPRINT.stat().st_size if exists else 0
    fpcmoh = 0
    if exists:
        try:
            fpcmoh = LIBFPRINT.read_bytes().count(b"fpcmoh")
        except OSError:
            pass

    symlink_ok = False
    symlink_target: str | None = None
    symlink_resolved: str | None = None
    if LIBFPRINT_SYMLINK.is_symlink():
        symlink_target = os.readlink(LIBFPRINT_SYMLINK)
        try:
            symlink_resolved = str(Path(LIBFPRINT_SYMLINK).resolve())
            symlink_ok = symlink_resolved == str(LIBFPRINT.resolve())
        except OSError:
            symlink_ok = False
    elif LIBFPRINT_SYMLINK.exists():
        symlink_target = "<bukan symlink>"

    if not exists:
        level, detail = "error", f"{LIBFPRINT} tidak ada; jalankan: sudo fpcmon install --yes"
    elif not symlink_ok:
        level = "error"
        detail = (
            f"symlink {LIBFPRINT_SYMLINK} menunjuk ke {symlink_target!r} "
            f"(resolved: {symlink_resolved or '?'}), bukan {LIBFPRINT}. "
            "Jalankan: fpcmon fix-symlink"
        )
    elif fpcmoh == 0:
        level = "error"
        detail = f"{LIBFPRINT} tidak memuat driver fpcmoh (libfprint resmi/upstream); jalankan install"
    else:
        level = "ok"
        detail = (
            f"{LIBFPRINT} ({size} bytes, fpcmoh={fpcmoh}); "
            f"symlink -> {symlink_target} -> {symlink_resolved}"
        )

    return {"name": "libfprint", "level": level, "detail": detail}


def check_dependencies() -> dict[str, Any]:
    paths = [LIBFPCBEP, SHIM, DROPIN, PAM_FPRINTD_SO]
    missing = [str(path) for path in paths if not path.exists()]
    if missing:
        return {
            "name": "dependensi",
            "level": "warning",
            "detail": "belum terpasang: " + ", ".join(missing),
        }
    return {
        "name": "dependensi",
        "level": "ok",
        "detail": f"{LIBFPCBEP.name}, {SHIM.name}, {DROPIN}, {PAM_FPRINTD_SO.name} terpasang",
    }


def pam_has(path: Path) -> bool:
    try:
        return "pam_fprintd" in path.read_text(errors="replace")
    except OSError:
        return False


def active_login_service(user: str) -> str | None:
    if not shutil.which("loginctl"):
        return None
    p = run(["loginctl", "list-sessions", "--no-legend"])
    for line in p.stdout.splitlines():
        parts = line.split()
        if not parts:
            continue
        sid = parts[0]
        u = run(["loginctl", "show-session", sid, "-p", "User", "--value"]).stdout.strip()
        if u != user:
            continue
        service = run(["loginctl", "show-session", sid, "-p", "Service", "--value"]).stdout.strip()
        if service:
            return service
    return None


def check_pam(user: str) -> dict[str, Any]:
    service = active_login_service(user)
    candidates: list[str] = []
    if service:
        candidates.append(service)
    for name in ("plasmalogin", "gdm-password", "login"):
        if name not in candidates:
            candidates.append(name)

    found: list[str] = []
    for name in candidates:
        for path in (Path(f"/etc/pam.d/{name}"), Path(f"/usr/lib/pam.d/{name}")):
            if path.exists() and pam_has(path):
                found.append(str(path))

    if found:
        return {
            "name": "PAM login",
            "level": "ok",
            "detail": "pam_fprintd ada di: " + ", ".join(found),
        }

    system_auth = PAM_SYSTEM_AUTH if pam_has(PAM_SYSTEM_AUTH) else None
    detail = "pam_fprintd tidak ditemukan di file PAM login"
    if system_auth:
        detail += f" (tetapi ada di {system_auth}; itu untuk sudo/lock, bukan login)"
    if service:
        detail += f"; sesi aktif memakai service '{service}'"
    return {
        "name": "PAM login",
        "level": "error",
        "detail": detail + ". Jalankan: sudo fpcmon install --yes",
    }


def check_fprintd(user: str) -> dict[str, Any]:
    active = run(["systemctl", "is-active", "fprintd"]).stdout.strip()
    enabled = run(["systemctl", "is-enabled", "fprintd"]).stdout.strip()
    out = fprintd_list(user)
    low = out.lower()
    devices_ok = "no devices available" not in low and ("found 1 devices" in low or "using device" in low)
    enrolled = ("listing enrolled fingers" in low or "fingerprints for user" in low) and "no fingers enrolled" not in low

    if devices_ok and enrolled:
        level, detail = "ok", f"fprintd {active or '?'}; device terdeteksi; finger sudah terdaftar"
    elif devices_ok:
        level, detail = "warning", f"fprintd {active or '?'}; device terdeteksi, tapi belum ada finger terdaftar. Jalankan: fpcmon enroll"
    else:
        level = "error"
        detail = f"fprintd {active or '?'} (enabled: {enabled or '?'}); {out or 'fprintd-list tidak merespons'}"

    return {"name": "fprintd", "level": level, "detail": detail}


def check_versionlock() -> dict[str, Any]:
    if not shutil.which("dnf"):
        return {"name": "versionlock", "level": "warning", "detail": "dnf tidak ditemukan; lewati"}
    p = run(["dnf", "versionlock", "list"])
    if p.returncode != 0:
        return {
            "name": "versionlock",
            "level": "warning",
            "detail": "versionlock tidak aktif/tidak ada plugin: " + (p.stderr.strip() or p.stdout.strip()),
        }
    locked = any(
        "package name: libfprint" in line.lower() or line.strip().startswith("libfprint")
        for line in p.stdout.splitlines()
    )
    return {
        "name": "versionlock",
        "level": "ok" if locked else "warning",
        "detail": "libfprint dikunci" if locked else "libfprint belum dikunci (dnf bisa menimpa biner ini)",
    }


def cmd_doctor(args: argparse.Namespace) -> int:
    user = current_user()
    checks = [
        check_os(),
        check_sensor(),
        check_libfprint(),
        check_dependencies(),
        check_pam(user),
        check_fprintd(user),
        check_versionlock(),
    ]

    if args.json:
        print(
            json.dumps(
                {
                    "ok": all(c["level"] != "error" for c in checks),
                    "checks": checks,
                },
                indent=2,
            )
        )
    else:
        print("=== fpcmon doctor ===")
        print(f"Sistem: {os_pretty()}")
        labels = {"ok": "[ OK ]", "warning": "[WARN]", "error": "[ERROR]"}
        for check in checks:
            print(f"{labels.get(check['level'], '[INFO]')} {check['name']}: {check['detail']}")
        errors = [c for c in checks if c["level"] == "error"]
        warnings = [c for c in checks if c["level"] == "warning"]
        if errors:
            print(f"\nHasil: MASIH MASAL — {len(errors)} masalah. Jalankan: fpcmon doctor --json untuk detail.")
        elif warnings:
            print(f"\nHasil: terdeteksi, dengan {len(warnings)} peringatan.")
        else:
            print(f"\nHasil: OK — sensor terdeteksi dan siap dipakai ({user}).")

    return 0 if not any(c["level"] == "error" for c in checks) else 1


def cmd_install(args: argparse.Namespace) -> int:
    require_root("install")
    engine = engine_path()
    if not engine.is_file():
        print(f"[ERROR] engine tidak ditemukan: {engine}", file=sys.stderr)
        return 1

    cmd = [str(engine), "install"]
    if args.yes:
        cmd.append("--yes")
    if args.zip:
        cmd += ["--zip", args.zip]
    if args.keep_workdir:
        cmd.append("--keep-workdir")

    print("[INFO] Menjalankan engine instalasi...")
    result = subprocess.run(cmd)
    if result.returncode != 0:
        print(f"[ERROR] Instalasi gagal (exit {result.returncode}). Log: {LOG}", file=sys.stderr)
    return result.returncode


def cmd_uninstall(args: argparse.Namespace) -> int:
    require_root("uninstall")
    engine = engine_path()
    if not engine.is_file():
        print(f"[ERROR] engine tidak ditemukan: {engine}", file=sys.stderr)
        return 1
    result = subprocess.run([str(engine), "uninstall"])
    if result.returncode != 0:
        print(f"[ERROR] Uninstall gagal (exit {result.returncode}). Log: {LOG}", file=sys.stderr)
    return result.returncode


def cmd_fix_symlink(args: argparse.Namespace) -> int:
    require_root("fix-symlink")
    if not LIBFPRINT.is_file():
        print(
            f"[ERROR] {LIBFPRINT} tidak ada. Jalankan: sudo fpcmon install --yes",
            file=sys.stderr,
        )
        return 1

    target = LIBFPRINT.name
    if LIBFPRINT_SYMLINK.is_symlink() and os.readlink(LIBFPRINT_SYMLINK) == target:
        print(f"[OK] symlink {LIBFPRINT_SYMLINK} sudah menunjuk ke {target}")
    else:
        current = os.readlink(LIBFPRINT_SYMLINK) if LIBFPRINT_SYMLINK.is_symlink() else "<bukan symlink>"
        print(f"[INFO] mengarahkan {LIBFPRINT_SYMLINK}: {current} -> {target}")
        subprocess.run(["ln", "-sfn", target, str(LIBFPRINT_SYMLINK)], check=True)

    subprocess.run(["systemctl", "restart", "fprintd"], check=False)
    time.sleep(2)

    user = os.environ.get("SUDO_USER") or os.environ.get("USER") or "root"
    p = run(["fprintd-list", user])
    out = (p.stdout + p.stderr).strip()
    print(out)
    if "No devices available" in out:
        print(
            "[WARN] sensor masih tidak terdeteksi. Cek: fpcmon doctor, "
            f"journalctl -u fprintd -n 100, log {LOG}",
            file=sys.stderr,
        )
        return 1
    print(f"[OK] sensor terdeteksi oleh libfprint ({user}).")
    return 0


def cmd_enroll(args: argparse.Namespace) -> int:
    if os.geteuid() == 0:
        print("[ERROR] jalankan enroll sebagai pengguna biasa, bukan sudo.", file=sys.stderr)
        return 2
    if not shutil.which("fprintd-enroll"):
        print("[ERROR] fprintd-enroll tidak ditemukan; pasang fprintd.", file=sys.stderr)
        return 1
    return subprocess.run(["fprintd-enroll", current_user()]).returncode


def cmd_verify(args: argparse.Namespace) -> int:
    if os.geteuid() == 0:
        print("[ERROR] jalankan verify sebagai pengguna biasa, bukan sudo.", file=sys.stderr)
        return 2
    if not shutil.which("fprintd-verify"):
        print("[ERROR] fprintd-verify tidak ditemukan; pasang fprintd.", file=sys.stderr)
        return 1
    return subprocess.run(["fprintd-verify", current_user()]).returncode


def cmd_version(args: argparse.Namespace) -> int:
    print(f"{PROGRAM} {VERSION}")
    print(f"sensor target: {SENSOR_ID}")
    print(f"libfprint: {LIBFPRINT}")
    return 0


def cmd_repair(args: argparse.Namespace) -> int:
    """Perbaiki instalasi setelah update distro merusaknya."""
    require_root("repair")

    engine = engine_path()
    if not engine.is_file():
        print(f"[ERROR] engine tidak ditemukan: {engine}", file=sys.stderr)
        return 1

    print("[INFO] Menjalankan repair: install ulang file + perbaiki symlink...")
    cmd = [str(engine), "install", "--yes"]
    if args.zip:
        cmd += ["--zip", args.zip]
    result = subprocess.run(cmd)

    if result.returncode != 0:
        print(f"[ERROR] repair gagal (exit {result.returncode}). Log: {LOG}", file=sys.stderr)
        return result.returncode

    # Pastikan symlink lagi (belt and suspenders; engine juga memperbaiki).
    target = LIBFPRINT.name
    if LIBFPRINT_SYMLINK.is_symlink() and os.readlink(LIBFPRINT_SYMLINK) == target:
        print(f"[OK] symlink {LIBFPRINT_SYMLINK} benar ({target})")
    else:
        print(f"[INFO] memperbaiki symlink {LIBFPRINT_SYMLINK} -> {target}")
        subprocess.run(["ln", "-sfn", target, str(LIBFPRINT_SYMLINK)], check=False)
        subprocess.run(["systemctl", "restart", "fprintd"], check=False)
        time.sleep(2)

    user = os.environ.get("SUDO_USER") or os.environ.get("USER") or "root"
    p = run(["fprintd-list", user])
    out = (p.stdout + p.stderr).strip()
    print(out)
    if "No devices available" in out:
        print(
            "[WARN] sensor masih tidak terdeteksi setelah repair. Cek: fpcmon doctor, "
            f"journalctl -u fprintd -n 100, log {LOG}",
            file=sys.stderr,
        )
        return 1
    print(f"[OK] repair selesai; sensor terdeteksi ({user}).")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog=PROGRAM,
        description=(
            "Perbaiki dan kelola fingerprint sensor FPC 10a5:9800 di Fedora "
            "(libfprint/fprintd)."
        ),
        epilog=(
            "contoh:\n"
            f"  {PROGRAM} doctor                cek status (read-only)\n"
            f"  sudo {PROGRAM} install --yes    pasang driver + shim + PAM\n"
            f"  {PROGRAM} enroll                daftarkan sidik jari\n"
            f"  sudo {PROGRAM} repair           perbaiki setelah update\n"
            "\n"
            f"jalankan '{PROGRAM} <command> --help' untuk opsi tiap perintah.\n"
        ),
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument(
        "-V",
        "--version",
        action="version",
        version=f"{PROGRAM} {VERSION}",
    )
    sub = parser.add_subparsers(dest="command", required=True, metavar="<command>")

    doctor = sub.add_parser("doctor", help="cek status tanpa mengubah sistem")
    doctor.add_argument("--json", action="store_true", help="keluarkan JSON untuk skrip")
    doctor.set_defaults(func=cmd_doctor)

    install = sub.add_parser("install", help="pasang driver/shim/PAM (perlu root)")
    install.add_argument("--yes", action="store_true", help="jangan tanya konfirmasi")
    install.add_argument("--zip", metavar="PATH", help="pakai r1slm02w.zip lokal (jika unduh gagal)")
    install.add_argument("--keep-workdir", action="store_true", help="simpan direktori kerja sementara")
    install.set_defaults(func=cmd_install)

    uninstall = sub.add_parser("uninstall", help="kembalikan konfigurasi semula (perlu root)")
    uninstall.set_defaults(func=cmd_uninstall)

    fix = sub.add_parser("fix-symlink", help="perbaiki symlink /usr/lib64/libfprint-2.so.2 (perlu root)")
    fix.set_defaults(func=cmd_fix_symlink)

    enroll = sub.add_parser("enroll", help="daftarkan sidik jari (jalankan sebagai user)")
    enroll.set_defaults(func=cmd_enroll)

    verify = sub.add_parser("verify", help="uji sidik jari terdaftar (jalankan sebagai user)")
    verify.set_defaults(func=cmd_verify)

    repair = sub.add_parser(
        "repair",
        help="perbaiki instalasi setelah update distro merusaknya (perlu root)",
    )
    repair.add_argument("--zip", metavar="PATH", help="pakai r1slm02w.zip lokal (jika unduh gagal)")
    repair.set_defaults(func=cmd_repair)

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return args.func(args)
    except KeyboardInterrupt:
        print("\nDibatalkan.", file=sys.stderr)
        return 130


if __name__ == "__main__":
    raise SystemExit(main())