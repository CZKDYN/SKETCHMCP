"""Select a local project root outside MCP. Changing roots does not move projects."""

import argparse
import os
from pathlib import Path
from uuid import uuid4

import win32file
from win32com.shell import shell, shellcon

from tielsketch_mcp.config import Settings, private, reject_link


def choose(path: Path):
    if not path.is_absolute() or path.drive.startswith("\\") or ".." in path.parts:
        raise ValueError("Choose an absolute local path")
    for p in reversed([path, *path.parents]):
        if p.exists():
            reject_link(p)
        if (p / ".git").exists():
            raise ValueError("Keep models outside repositories")
    if win32file.GetDriveType(path.anchor) != 3 or any(
        s in str(path).casefold()
        for s in ("onedrive", "dropbox", "google drive", "iclouddrive")
    ):
        raise ValueError("Remote or synced path. Choose a private local folder.")
    path.mkdir(parents=True, exist_ok=True)
    return path.resolve(strict=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path)
    args = parser.parse_args()
    cfg = Settings.load().root
    private(cfg)
    file = cfg / "workspace-root.txt"
    if args.root:
        path = choose(args.root)
        temp = cfg / (uuid4().hex + ".tmp")
        with temp.open("x", encoding="utf8") as f:
            f.write(str(path))
            f.flush()
            os.fsync(f.fileno())
        os.replace(temp, file)
    default = (
        Path(shell.SHGetFolderPath(0, shellcon.CSIDL_PERSONAL, None, 0))
        / "TielSketch_Projects"
    )
    print(file.read_text(encoding="utf8") if file.exists() else default)


if __name__ == "__main__":
    main()
