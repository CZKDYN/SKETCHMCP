"""Scope CLI registration changes to one verified, backed-up Codex entry."""

import argparse
import os
import shutil
import subprocess
import sys
import tomllib
from datetime import datetime
from pathlib import Path

from extension_files import checked

EXPECTED = Path(__file__).resolve().parents[1] / ".venv/Scripts/python.exe"
ARGS = ["-I", "-m", "tielsketch_mcp"]


def location():
    home = Path(os.environ.get("CODEX_HOME", Path.home() / ".codex"))
    config = checked(home / "config.toml")
    if config.exists() and (not config.is_file() or config.stat().st_nlink != 1):
        raise RuntimeError("Refusing linked or invalid configuration")
    return config


def state(data):
    servers = data.get("mcp_servers", {})
    if not isinstance(servers, dict):
        return "conflict"
    entry = servers.get("tielsketch")
    if entry is None:
        return "absent"
    if (
        isinstance(entry, dict)
        and isinstance(entry.get("command"), str)
        and Path(entry["command"]) == EXPECTED
        and entry.get("args") == ARGS
        and entry.get("enabled", True) is True
        and EXPECTED.is_file()
        and not ({"url", "env", "env_vars", "cwd"} & entry.keys())
    ):
        return "matching"
    return "conflict"


def registration_status():
    path = location()
    return (
        state(tomllib.loads(path.read_text(encoding="utf-8-sig")))
        if path.exists()
        else "absent"
    )


def register(remove=False):
    config = location()
    if not EXPECTED.samefile(sys.executable):
        raise RuntimeError("Use the checkout interpreter")
    original = config.read_bytes() if config.exists() else None
    before = tomllib.loads((original or b"").decode("utf-8-sig"))
    status = state(before)
    if status == "conflict":
        raise RuntimeError(
            "Conflicting registration. Review it before making any changes."
        )
    if remove and status == "absent":
        print("Already absent")
        return
    cli = shutil.which("codex")
    if not cli:
        raise RuntimeError("Codex CLI not found")

    def invoke(*args):
        subprocess.run([cli, "mcp", *args], capture_output=True, check=True, timeout=30)

    if remove or status == "absent":
        if not config.parent.is_dir():
            raise RuntimeError("Initialize the Codex profile first")
        if original is not None:
            backup = config.with_name(
                "config.toml.tielsketch-"
                + datetime.now().strftime("%Y%m%d-%H%M%S-%f")
                + ".bak"
            )
            with backup.open("xb") as stream:
                stream.write(original)
            if backup.read_bytes() != original or config.read_bytes() != original:
                raise RuntimeError(
                    "Configuration changed or backup verification failed"
                )
            print("Verified backup", backup.name)
        elif config.exists():
            raise RuntimeError("Configuration changed")
        if remove:
            invoke("remove", "tielsketch")
        else:
            invoke("add", "tielsketch", "--", str(EXPECTED), *ARGS)
    after = (
        tomllib.loads(config.read_text(encoding="utf-8-sig")) if config.exists() else {}
    )

    def unrelated(doc):
        doc.get("mcp_servers", {}).pop("tielsketch", None)
        if doc.get("mcp_servers") == {}:
            del doc["mcp_servers"]
        return doc

    if state(after) != ("absent" if remove else "matching") or unrelated(
        before
    ) != unrelated(after):
        raise RuntimeError(
            "Unexpected configuration change. Review the verified backup before proceeding."
        )
    if not remove:
        invoke("get", "tielsketch")
    print(
        "Verified registration removal" if remove else "Verified registration",
        "and unchanged other settings",
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--remove", action="store_true")
    args = parser.parse_args()
    register(args.remove)
