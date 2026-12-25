"""Inspect or manage the current user's native 2026 extension only."""

import argparse
import json
import os
import subprocess
import sys
from pathlib import Path

import win32api
import win32event
import winerror
from build_rbz import PACKAGE, verify
from extension_files import (
    PENDING,
    backup_files,
    checked,
    deploy,
    read_owned,
    recover,
    version,
)
from register_codex import registration_status

from tielsketch_mcp import VERSION
from tielsketch_mcp.config import Settings, private, provision
from tielsketch_mcp.errors import Fault


def destination():
    exe = checked(
        Path(os.environ["ProgramFiles"])
        / "SketchUp/SketchUp 2026/SketchUp/SketchUp.exe"
    )
    if win32api.GetFileVersionInfo(str(exe), "\\")["FileVersionMS"] >> 16 != 26:
        raise RuntimeError("SketchUp 2026 not verified")
    profile = checked(Path(os.environ["APPDATA"]) / "SketchUp/SketchUp 2026/SketchUp")
    if not checked(profile / "SharedPreferences.json").is_file():
        raise RuntimeError("Initialize the SketchUp 2026 user profile first")
    return checked(profile / "Plugins")


def running():
    tool = Path(win32api.GetSystemDirectory()) / "tasklist.exe"
    return (
        b"sketchup.exe"
        in subprocess.check_output(
            [str(tool), "/FI", "IMAGENAME eq SketchUp.exe", "/NH"], timeout=15
        ).lower()
    )


def inspect(plugins, runtime, policy):
    report = {
        "version": VERSION,
        "sketchup": 2026,
        "running": running(),
        "policy": policy,
        "signature": "unsigned",
        "scope": "current user",
    }

    def probe(key, fn):
        try:
            report[key] = fn()
        except (
            OSError,
            Fault,
            ValueError,
            RuntimeError,
            TypeError,
            AttributeError,
            win32api.error,
        ):
            report[key] = "check failed"

    def storage():
        if not os.path.lexists(runtime.parent):
            return "not provisioned"
        for path in (runtime.parent, runtime, runtime.parent / "logs"):
            private(path)
        return "private"

    probe("storage", storage)
    probe("registration", registration_status)
    probe("package_files", lambda: len(verify(PACKAGE)))
    probe("installed", lambda: version(read_owned(plugins)))
    report["interrupted"] = os.path.lexists(plugins.parent / PENDING)
    print(json.dumps(report, indent=2))
    return report


def run(action, policy="unknown", backup=None):
    plugins = destination()
    runtime = Settings.load().root
    backups = runtime.parent / "backups"
    if action == "status":
        d = inspect(plugins, runtime, policy)
        return int(
            "check failed" in d.values()
            or d["interrupted"]
            or d["registration"] == "conflict"
            or policy == "signed-only"
        )
    if running():
        raise RuntimeError("Close SketchUp before changing native files")
    if action in ("install", "rollback", "recover") and policy == "signed-only":
        raise RuntimeError("Unsigned development build. Signed package required.")
    if action == "recover":
        private(runtime.parent)
        recover(plugins, backups)
        return 0
    if action == "install":
        files = verify(PACKAGE)
    elif action == "rollback" and backup:
        files = backup_files(backups, backup)
    elif action == "uninstall":
        files = {}
    else:
        raise ValueError("Unsupported action or missing backup ID")
    provision(runtime)
    deploy(files, plugins, backups, restore=backup)
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "action",
        nargs="?",
        default="status",
        choices=["status", "install", "rollback", "uninstall", "recover"],
    )
    parser.add_argument("--backup", help="Timestamp ID for rollback")
    parser.add_argument(
        "--policy",
        default="unknown",
        choices=["unknown", "signed-only", "development"],
        help="Operator-reported loading policy. No preference is changed.",
    )
    args = parser.parse_args()
    if (args.action == "rollback") != bool(args.backup):
        parser.error("Use --backup only with rollback")
    try:
        mutex = win32event.CreateMutex(None, False, r"Local\TielSketch.Setup.2026")
        try:
            if win32api.GetLastError() == winerror.ERROR_ALREADY_EXISTS:
                raise RuntimeError("Setup already running")
            return run(args.action, args.policy, args.backup)
        finally:
            mutex.Close()
    except (ValueError, RuntimeError) as exc:
        print(
            str(exc)
            if type(exc) in (ValueError, RuntimeError)
            else "Verification failed",
            file=sys.stderr,
        )
    except (
        OSError,
        Fault,
        subprocess.SubprocessError,
        win32api.error,
        KeyError,
        TypeError,
    ) as exc:
        print(
            "Setup failed",
            type(exc).__name__,
            "Check profile, package, access and pending recovery.",
            file=sys.stderr,
        )
    return 1


if __name__ == "__main__":
    sys.exit(main())
