#!/usr/bin/env python3
"""Uji ringan CLI: help/version/doctor. Tidak mengubah sistem."""

from __future__ import annotations

import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
FPC = ROOT / "fpcmon"


def run(*args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run([str(FPC), *args], text=True, capture_output=True)


def main() -> int:
    p = run("--help")
    assert p.returncode == 0, p.stderr
    for cmd in ("doctor", "install", "uninstall", "fix-symlink", "enroll", "verify", "repair"):
        assert cmd in p.stdout, f"subcommand tidak ada di help: {cmd}"

    p = run("--version")
    assert p.returncode == 0, p.stderr
    assert "1.0.0" in p.stdout

    # doctor boleh exit 0 (sehat) atau 1 (masalah), tapi harus menampilkan sensor.
    p = run("doctor")
    out = p.stdout + p.stderr
    assert "10a5:9800" in out, out
    assert p.returncode in (0, 1), (p.returncode, out)

    print("OK: CLI help/version/doctor")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except AssertionError as exc:
        print(f"FAIL: {exc}", file=sys.stderr)
        raise SystemExit(1)