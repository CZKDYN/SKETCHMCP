"""Deterministic development RBZ. No globs or shell packaging tools."""

from hashlib import sha256
from io import BytesIO
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

from tielsketch_mcp import VERSION

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "sketchup_extension"
PACKAGE = ROOT / "releases" / f"TielSketch-MCP-v{VERSION}.rbz"
FILES = (
    ("tielsketch.rb",)
    + tuple(
        f"tielsketch/{name}.rb"
        for name in (
            "main",
            "settings",
            "protocol",
            "session",
            "audit",
            "dispatcher",
            "bridge",
            "model_inspector",
            "operations",
            "geometry",
            "contract",
            "primitives",
            "engine",
            "transforms",
            "resources",
            "measurements",
            "capture",
            "camera",
            "visual",
            "verification",
            "project_files",
            "workspace",
            "occurrences",
            "plan",
            "revisions",
            "projects",
            "architecture",
            "assembly",
            "architectural_geometry",
            "architectural_rules",
            "diagnostics",
            "panel",
        )
    )
    + (
        "tielsketch/contract.json",
        "tielsketch/ui/status.html",
        "tielsketch/ui/status.js",
    )
)


def contents():
    result = {}
    for name in FILES:
        path = SOURCE / name
        if not path.resolve().is_relative_to(SOURCE.resolve()) or path.is_symlink():
            raise ValueError("Unsafe source path")
        result[name] = path.read_bytes().replace(b"\r\n", b"\n")
    for name in ("tielsketch.rb", "tielsketch/settings.rb"):
        if f"'{VERSION}'".encode() not in result[name]:
            raise ValueError("Version mismatch")
    return result


def verify(package):
    expected = contents()
    # Compare the bounded byte stream first. No extraction or decompression
    # of supplied entries, including unexpected links, aliases and duplicates.
    canonical = serialize(expected)
    with package.open("rb") as src:
        if src.read(len(canonical) + 1) != canonical:
            raise ValueError("RBZ differs from deterministic local build")
    with ZipFile(BytesIO(canonical)) as rbz:
        if rbz.namelist() != list(FILES) or rbz.testzip() is not None:
            raise ValueError("Unexpected RBZ structure")
        if any(rbz.read(name) != data for name, data in expected.items()):
            raise ValueError("Archive differs from source")
    return expected


def serialize(files):
    out = BytesIO()
    with ZipFile(out, "w") as rbz:
        for name, data in files.items():
            entry = ZipInfo(name, (2026, 1, 1, 0, 0, 0))
            entry.create_system = 3
            entry.external_attr = 0o100644 << 16
            rbz.writestr(entry, data, compress_type=ZIP_DEFLATED, compresslevel=9)
    return out.getvalue()


def build(package=PACKAGE):
    data = serialize(contents())
    if package.is_symlink() or package.exists() and package.stat().st_nlink != 1:
        raise ValueError("Refusing linked output")
    package.write_bytes(data)
    verify(package)
    return sha256(data).hexdigest()


if __name__ == "__main__":
    print(PACKAGE.name, build())
