"""Offline release gates, with untrusted inputs confined to temp directories."""

import sys
from pathlib import Path
from zipfile import ZipFile

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import release
import release_dependencies as deps


@pytest.mark.parametrize(
    "paths",
    [
        ["../notes.md"],
        ["CON.py"],
        ["folder//item.py"],
        ["C:/item.md"],
        ["folder/./x.md"],
        ["a.rb", "a.rb"],
        ["A.py", "a.py"],
        ["test.skp"],
        ["profile.key"],
        ["CONTINUE_PHASE_8.md"],
        ["docs/P9_BRIEF.md"],
    ],
)
def test_nonportable_private_or_ambiguous(paths):
    with pytest.raises(ValueError):
        release.names(paths)


@pytest.mark.parametrize(
    "content",
    [
        b"C:" + b"/Users/example/private",
        b"ghp" + b"_" + b"a" * 20,
        b"binary\0",
        b"-----BEGIN " + b"PRIVATE KEY-----",
    ],
)
def test_content_scan(tmp_path, content):
    (tmp_path / "docs").mkdir()
    (tmp_path / release.ALLOWLIST).write_text("README.md\n" + release.ALLOWLIST + "\n")
    (tmp_path / "README.md").write_bytes(content)
    with pytest.raises(ValueError, match="private or binary"):
        release.source_files(tmp_path)


def test_dependency_coverage():
    rows = deps.inventory()
    items = {row["name"]: row for row in rows}
    assert len(items) == 38
    assert all(
        items[n]["scope"] == "runtime"
        for n in ("mcp", "pyjwt", "cryptography", "cffi", "pycparser")
    )
    assert items["pytest"]["scope"] == "test"
    assert all(r["notices"] for r in rows)
    assert deps.table(rows) in (release.ROOT / release.NOTICE_PATH).read_text(
        encoding="utf8"
    )


def test_missing_notice(monkeypatch):
    class Dist:
        version = "1"

        def __init__(self):
            self.metadata = {"License-Expression": "MIT"}
            self.files = ()

    monkeypatch.setattr(deps.metadata, "distribution", lambda name: Dist())
    with pytest.raises(ValueError, match="license metadata"):
        deps.describe("example", "1", True)


def test_stale_lock_pins(tmp_path):
    for n in ("uv.lock", "pyproject.toml"):
        (tmp_path / n).write_bytes((release.ROOT / n).read_bytes())
    (tmp_path / "requirements-dev.txt").write_text("mcp==0\n")
    with pytest.raises(ValueError, match="pin snapshot"):
        deps.inventory(tmp_path)


def test_signature_required(tmp_path, monkeypatch):
    out = tmp_path / "blocked"
    monkeypatch.setattr(sys, "argv", ["release", "build", str(out), "--require-signed"])
    with pytest.raises(SystemExit) as exc:
        release.main()
    assert exc.value.code != 0 and not out.exists()


def test_roundtrip(tmp_path):
    files = release.source_files(release.ROOT)
    parts = release.payload(files, "1" * 40)
    assert parts == release.payload(files, "1" * 40)
    for name, data in parts.items():
        (tmp_path / name).write_bytes(data)
    checksum = release.manifest(parts)
    (tmp_path / release.MANIFEST).write_bytes(checksum)
    trusted = release.digest(checksum)
    release.verify(tmp_path, trusted)
    with ZipFile(tmp_path / release.SOURCE) as z:
        assert z.testzip() is None and z.comment == b"1" * 40
        assert {n.split("/", 1)[1]: z.read(n) for n in z.namelist()} == files
    with pytest.raises(ValueError, match="trusted digest"):
        release.verify(tmp_path, "0" * 64)
    (tmp_path / release.NATIVE).write_bytes(b"changed")
    with pytest.raises(ValueError, match="checksum"):
        release.verify(tmp_path, trusted)
    parts[release.NATIVE] = b"changed"
    altered = release.manifest(parts)
    (tmp_path / release.MANIFEST).write_bytes(altered)
    with pytest.raises(ValueError, match="trusted sources"):
        release.verify(tmp_path, release.digest(altered))
    (tmp_path / "stray.txt").touch()
    with pytest.raises(ValueError, match="directory contents"):
        release.verify(tmp_path, trusted)


def test_no_imagemath_usage_in_candidate():
    """Revisit with the Pillow upgrade for GHSA-rr9w-vmjp-9cg9."""
    for directory in ("src", "scripts"):
        for path in (release.ROOT / directory).rglob("*.py"):
            assert "ImageMath" not in path.read_text(encoding="utf8"), path.name
