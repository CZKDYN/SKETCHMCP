"""Build or verify a private, unsigned release from a trusted Windows checkout."""

import argparse
import json
import re
import subprocess
from hashlib import sha256
from io import BytesIO
from pathlib import Path
from zipfile import ZipFile

from build_rbz import FILES, ROOT, VERSION, contents, serialize
from extension_files import checked
from release_dependencies import inventory, table

BASE = f"TielSketch-MCP-v{VERSION}"
MANIFEST = BASE + "-SHA256.txt"
SOURCE = BASE + "-source.zip"
NATIVE = BASE + ".rbz"
INFO = BASE + "-release.json"
NOTICES = BASE + "-notices.md"
ALLOWLIST = "docs/RELEASE_FILES.txt"
NOTICE_PATH = "docs/THIRD_PARTY_NOTICES.md"
BLOCKED = re.compile(
    rb"(?i)(?:[a-z]:[\\/]+users[\\/]+(?!public[\\/])|-----BEGIN (?:[A-Z]+ )*PRIVATE KEY-----"
    rb"|(?:ghp_|sk-proj-|xoxb-)[a-z0-9_-]{16,}|docs\.google\.com/document/)"
)


def digest(data: bytes) -> str:
    return sha256(data).hexdigest()


def names(lines: list[str]) -> list[str]:
    if lines != sorted(set(lines)) or len({s.casefold() for s in lines}) != len(lines):
        raise ValueError("Unsorted or duplicate release paths")
    for name in lines:
        if not re.fullmatch(r"[\w./-]+", name, re.ASCII) or any(
            not part
            or part.endswith(".")
            or part.lower().split(".")[0]
            in {
                "con",
                "prn",
                "aux",
                "nul",
                *(f"com{i}" for i in range(1, 10)),
                *(f"lpt{i}" for i in range(1, 10)),
            }
            for part in name.split("/")
        ):
            raise ValueError("Nonportable release path")
        if (
            (
                Path(name).suffix not in {".md", ".py", ".rb", ".json", ".js", ".html"}
                and Path(name).name != ".gitkeep"
                and name
                not in {
                    ".gitattributes",
                    ".gitignore",
                    "pyproject.toml",
                    "requirements-dev.txt",
                    "uv.lock",
                    ALLOWLIST,
                }
            )
            or name.lower().startswith("continue_")
            or "_brief." in name.lower()
        ):
            raise ValueError("Unapproved release file type")
    return lines


def source_files(root: Path) -> dict[str, bytes]:
    listing = checked(root / ALLOWLIST).read_text(encoding="ascii").splitlines()
    files = {}
    for name in names(listing):
        path = checked(root / name)
        if path.stat().st_size > 4_000_000:
            raise ValueError("Unexpected file size")
        data = path.read_bytes().replace(b"\r\n", b"\n")
        data.decode("utf8")
        if b"\0" in data or BLOCKED.search(data):
            raise ValueError(f"Review private or binary content in {name}")
        files[name] = data
    if ALLOWLIST not in files:
        raise ValueError("Missing release inventory")
    return files


def committed(files: dict[str, bytes]) -> str:
    def git(*args):
        return subprocess.check_output(["git", *args], cwd=ROOT)

    if git("status", "--porcelain", "--untracked-files=all"):
        raise ValueError("Commit and review the checkout first")
    commit = git("rev-parse", "HEAD").decode("ascii").strip()
    entries = git("ls-tree", "-rz", commit).rstrip(b"\0").split(b"\0")
    blobs = {}
    for entry in entries:
        meta, path = entry.split(b"\t", 1)
        mode, kind, oid = meta.split()
        if mode not in (b"100644", b"100755") or kind != b"blob":
            raise ValueError("Non-regular tracked file")
        blobs[path.decode("ascii")] = oid
    if blobs.keys() != files.keys():
        raise ValueError("Review the committed release inventory")
    # A clean status can still hide ignored local changes to a tracked file.
    batch = subprocess.run(
        ["git", "cat-file", "--batch"],
        cwd=ROOT,
        check=True,
        input=b"".join(oid + b"\n" for oid in blobs.values()),
        stdout=subprocess.PIPE,
    )
    stream = BytesIO(batch.stdout)
    for name, oid in blobs.items():
        data = files[name]
        if (
            stream.readline().split() != [oid, b"blob", str(len(data)).encode()]
            or stream.read(len(data) + 1) != data + b"\n"
        ):
            raise ValueError(f"Working copy differs from committed blob in {name}")
    return commit


def payload(files: dict[str, bytes], commit: str) -> dict[str, bytes]:
    if not re.fullmatch("[0-9a-f]{40}", commit):
        raise ValueError("Expected full source commit")
    native = contents()
    if {
        p.removeprefix("sketchup_extension/"): b
        for p, b in files.items()
        if p.startswith("sketchup_extension/") and not p.endswith("/.gitkeep")
    } != native:
        raise ValueError("Native inventory mismatch")
    deps = inventory()
    if table(deps) not in files[NOTICE_PATH].decode("utf8"):
        raise ValueError("Update third-party notices")
    archive = BytesIO(serialize({f"{BASE}/{n}": b for n, b in files.items()}))
    with ZipFile(archive, "a") as z:
        z.comment = commit.encode("ascii")
    info = {
        "format": 1,
        "version": VERSION,
        "commit": commit,
        "scope": "private candidate",
        "signature": "unsigned",
        "publication_approved": False,
        "project_license": "pending",
        "native_files": list(FILES),
        "dependencies": deps,
        "source_files": {name: digest(b) for name, b in files.items()},
    }
    return {
        SOURCE: archive.getvalue(),
        NATIVE: serialize(native),
        NOTICES: files[NOTICE_PATH],
        INFO: (json.dumps(info, sort_keys=True, indent=2) + "\n").encode("ascii"),
    }


def manifest(parts: dict[str, bytes]) -> bytes:
    return "".join(f"{digest(parts[k])}  {k}\n" for k in sorted(parts)).encode("ascii")


def verify(folder: Path, trusted: str) -> None:
    expected = {SOURCE, NATIVE, NOTICES, INFO, MANIFEST}
    checked(folder)
    if {p.name for p in folder.iterdir()} != expected:
        raise ValueError("Unexpected package directory contents")
    for name in expected:
        p = checked(folder / name)
        if not p.is_file() or p.stat().st_nlink != 1 or p.stat().st_size > 16_000_000:
            raise ValueError("Invalid package file")
    checksum = (folder / MANIFEST).read_bytes()
    if digest(checksum) != trusted:
        raise ValueError("Manifest does not match trusted digest")
    parts = {name: (folder / name).read_bytes() for name in expected - {MANIFEST}}
    if manifest(parts) != checksum:
        raise ValueError("Payload checksum mismatch")
    info = json.loads(parts[INFO])
    if payload(source_files(ROOT), info["commit"]) != parts:
        raise ValueError(
            "Package differs from trusted sources or local dependency metadata"
        )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["build", "verify"])
    parser.add_argument("folder", type=Path)
    parser.add_argument("--manifest-sha256")
    parser.add_argument("--require-signed", action="store_true")
    args = parser.parse_args()
    if args.require_signed:
        parser.error(
            "Unsigned candidate. A separately approved signed build is required."
        )
    folder = checked(args.folder.absolute())
    trusted = args.manifest_sha256
    if args.action == "build":
        if trusted is not None:
            parser.error("A manifest digest is for verification only")
        files = source_files(ROOT)
        parts = payload(files, committed(files))
        checksum = manifest(parts)
        trusted = digest(checksum)
        folder.mkdir(exist_ok=False)
        for name, data in {**parts, MANIFEST: checksum}.items():
            with (folder / name).open("xb") as stream:
                stream.write(data)
    elif not trusted:
        parser.error("Supply --manifest-sha256 from an independent trusted record")
    verify(folder, trusted.lower())
    print("Verified private unsigned candidate", VERSION, "manifest SHA-256", trusted)


if __name__ == "__main__":
    main()
