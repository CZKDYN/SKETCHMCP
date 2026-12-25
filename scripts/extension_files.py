"""Bounded file sets and reversible, loader-last changes on one volume."""

import hashlib
import json
import os
import re
import tempfile
import uuid
from datetime import datetime
from pathlib import Path

from build_rbz import FILES, contents

from tielsketch_mcp.config import reject_link

OWNED = ("tielsketch", "tielsketch.rb")
PRIOR = "5fc83152626ddad95f1985e7bf8b0437c6497cfca8b63ee4225c559a02ee3d32"
PENDING = ".tielsketch-pending"
STAMP = r"[0-9]{8}-[0-9]{6}-[0-9]{6}"


def checked(path: Path):
    if not path.is_absolute() or path.drive.startswith("\\\\") or ".." in path.parts:
        raise ValueError("Local absolute paths required")
    for parent in (*reversed(path.parents), path):
        if os.path.lexists(parent):
            reject_link(parent)
    return path


def digest(files):
    hashes = {k: hashlib.sha256(v).hexdigest() for k, v in files.items()}
    return hashlib.sha256(json.dumps(hashes, sort_keys=True).encode()).hexdigest()


def version(files):
    if not files:
        return "absent"
    if files == contents():
        return "current"
    if (
        digest(files)
        == "f80bd4d91de5a728f9673ce45fcb06ae2594dbc63606b0c3b61bcb427140d1c3"
    ):
        return "0.8.0"
    if (
        digest(files)
        == "0082b3ee56ff7d5afe27f43707a3de13eaf78de9647828c1f63f081a5eceb47e"
    ):
        return "0.7.0"
    if digest(files) == PRIOR:
        return "0.6.0"
    raise ValueError(
        "Unrecognized or modified extension. Preserve it for manual review."
    )


def read_owned(root):
    checked(root)
    files = {}

    def visit(p):
        reject_link(p)
        name = p.relative_to(root).as_posix()
        if p.is_dir():
            if name not in ("tielsketch", "tielsketch/ui"):
                raise ValueError("Unexpected directory")
            children = list(p.iterdir())
            if not children:
                raise ValueError("Empty support directory")
            for child in children:
                visit(child)
        else:
            if (
                name not in FILES
                or not p.is_file()
                or p.stat().st_nlink != 1
                or p.stat().st_size > 2_000_000
            ):
                raise ValueError("Unexpected extension file")
            files[name] = p.read_bytes()

    for name in OWNED:
        if os.path.lexists(root / name):
            visit(root / name)
    return files


def write_tree(folder, files):
    folder.mkdir()
    for key, data in files.items():
        target = folder / key
        target.parent.mkdir(parents=True, exist_ok=True)
        with target.open("xb") as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
    if read_owned(folder) != files:
        raise RuntimeError("Copy failed verification")


def backup_files(root, stamp):
    if not re.fullmatch(STAMP, stamp):
        raise ValueError("Use a backup ID from this installation")
    files = read_owned(root / stamp)
    if version(files) == "absent":
        raise ValueError("Missing backup")
    return files


def part(files, name):
    return {k: v for k, v in files.items() if k.split("/")[0] == name}


def recover(plugins, backups):
    """Recover an interrupted rename sequence. Never trust paths from disk."""
    pending = checked(plugins.parent / PENDING)
    if not pending.is_dir() or {p.name for p in pending.iterdir()} != {
        "state.json",
        "next",
        "previous",
    }:
        raise ValueError("Missing or unexpected installation journal")
    for sub in ("next", "previous"):
        directory = checked(pending / sub)
        if not directory.is_dir() or any(
            p.name not in OWNED for p in directory.iterdir()
        ):
            raise ValueError("Unknown staged content")
    journal = checked(pending / "state.json")
    if not journal.is_file() or journal.stat().st_size > 512:
        raise ValueError("No valid installation journal")
    state = json.loads(journal.read_bytes())

    def expected(key):
        value = state[key]
        if value == "absent":
            return {}
        if value == "current":
            return contents()
        return backup_files(backups, value)

    before, after = expected("before"), expected("after")
    if before == after:
        raise ValueError("Invalid transition")
    original = read_owned(pending / "previous")
    live = read_owned(plugins)
    new = read_owned(pending / "next")
    for name in OWNED:
        a, b = part(before, name), part(after, name)
        x, y, z = part(original, name), part(live, name), part(new, name)
        if (x, y, z) not in [({}, a, b), (a, {}, b), (a, b, {})]:
            raise ValueError("Unexpected files. Keep journal and backups for review.")
    for name in reversed(OWNED):
        if part(live, name) and not part(new, name) and part(after, name):
            (plugins / name).rename(pending / "next" / name)
    for name in OWNED:
        if part(original, name):
            (pending / "previous" / name).rename(plugins / name)
    if read_owned(plugins) != before:
        raise RuntimeError("Recovery verification failed")
    retire(pending)
    print("Previous installation restored")


def retire(pending):
    # Clear the pending marker atomically. Keep unexpected files outside Plugins.
    retired = pending.with_name(".tielsketch-done-" + uuid.uuid4().hex)
    pending.rename(retired)
    for sub in ("next", "previous"):
        folder = retired / sub
        files = read_owned(folder)
        version(files)
        for key in files:
            (folder / key).unlink()
        for key in ("tielsketch/ui", "tielsketch"):
            if (folder / key).exists():
                (folder / key).rmdir()
        folder.rmdir()
    (retired / "state.json").unlink()
    retired.rmdir()


def deploy(files, plugins, backup_root, *, restore=None):
    """Install current files, restore a known backup or remove only a known tree."""
    pending = checked(plugins.parent / PENDING)
    if pending.exists():
        raise RuntimeError(
            "Interrupted installation. Run recover before making changes."
        )
    before = read_owned(plugins)
    previous = version(before)
    target = version(files)
    if restore:
        if backup_files(backup_root, restore) != files:
            raise ValueError("Backup mismatch")
    elif target not in {"current", "absent"}:
        raise ValueError("Use explicit rollback")
    if files == before:
        print("No changes required")
        return
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S-%f")
    if before:
        checked(backup_root).mkdir(exist_ok=True)
        write_tree(backup_root / stamp, before)
        print("Verified backup", stamp)
    plugins.mkdir(exist_ok=True)
    state = {"before": stamp if before else previous, "after": restore or target}
    with tempfile.TemporaryDirectory(
        dir=plugins.parent, prefix=".tielsketch-stage-"
    ) as tmp:
        stage = Path(tmp) / "transaction"
        stage.mkdir()
        write_tree(stage / "next", files)
        (stage / "previous").mkdir()
        with (stage / "state.json").open("x", encoding="ascii") as stream:
            json.dump(state, stream)
            stream.flush()
            os.fsync(stream.fileno())
        if read_owned(plugins) != before:
            raise RuntimeError("Installation changed during preparation")
        stage.rename(pending)
    try:
        if before:
            for name in reversed(OWNED):
                (plugins / name).rename(pending / "previous" / name)
        if files:
            for name in OWNED:
                (pending / "next" / name).rename(plugins / name)
        if read_owned(plugins) != files:
            raise RuntimeError("Post-install verification failed")
    except Exception:
        recover(plugins, backup_root)
        raise
    retire(pending)
    print("Verified", len(files), "installed files")
