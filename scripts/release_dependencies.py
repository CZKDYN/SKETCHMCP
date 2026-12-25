"""Record locked Windows dependencies and their installed notice files offline."""

import tomllib
from hashlib import sha256
from importlib import metadata
from pathlib import Path

from build_rbz import ROOT, VERSION

PROJECT = "tielsketch-mcp"


def inventory(root: Path = ROOT) -> list[dict]:
    lock = tomllib.loads((root / "uv.lock").read_text(encoding="utf8"))
    packages = {p["name"]: p for p in lock["package"]}
    if len(packages) != len(lock["package"]):
        raise ValueError("Review multiple resolutions for a package")
    project = tomllib.loads((root / "pyproject.toml").read_text(encoding="utf8"))
    if not (
        VERSION
        == project["project"]["version"]
        == packages[PROJECT]["version"]
        == metadata.version(PROJECT)
    ):
        raise ValueError("Version mismatch")
    pins = (root / "requirements-dev.txt").read_text(encoding="utf8").splitlines()
    expected = [
        f"{name}=={p['version']}" for name, p in packages.items() if name != PROJECT
    ]
    if sorted(pins) != sorted(expected):
        raise ValueError("Windows pin snapshot differs from lock")
    # The Windows lock contains one resolution. Include requested extras even
    # when another path has already visited the base package.
    runtime = set()
    visited = set()
    pending = [(PROJECT, None)]
    while pending:
        key, extra = pending.pop()
        if (key, extra) in visited:
            continue
        visited.add((key, extra))
        runtime.add(key)
        node = packages[key]
        edges = (
            node.get("dependencies", [])
            if extra is None
            else node["optional-dependencies"][extra]
        )
        for edge in edges:
            pending.append((edge["name"], None))
            pending.extend((edge["name"], flag) for flag in edge.get("extra", []))
    return [
        describe(name, packages[name]["version"], name in runtime)
        for name in sorted(packages)
        if name != PROJECT
    ]


def describe(name: str, version: str, runtime: bool) -> dict:
    dist = metadata.distribution(name)
    if dist.version != version:
        raise ValueError(f"Installed version differs for {name}")
    meta = dist.metadata
    license_name = meta.get("License-Expression") or meta.get("License")
    if not license_name:
        license_name = " / ".join(
            x.split("::")[-1].strip()
            for x in meta.get_all("Classifier", [])
            if x.startswith("License ::")
        )
    files = {}
    for file in dist.files or ():
        folder, sep, rel = str(file).partition(".dist-info/")
        if sep and (
            rel.startswith("licenses/")
            or rel.lower().startswith(("license", "notice", "copying"))
        ):
            if "/" in folder or ".." in rel.split("/") or rel in files:
                raise ValueError("Ambiguous notice file")
            files[rel] = sha256(file.read_binary()).hexdigest()
    if not files or not license_name or len(license_name) > 180 or "\n" in license_name:
        raise ValueError(f"Review license metadata for {name}")
    for declared in meta.get_all("License-File", []):
        if declared not in files and "licenses/" + declared not in files:
            raise ValueError(f"Missing notice for {name}")
    return {
        "name": name,
        "version": version,
        "scope": "runtime" if runtime else "test",
        "license": license_name,
        "notices": files,
    }


def table(rows: list[dict]) -> str:
    lines = [
        "| Dependency | Version | Use | License metadata | Notice files |",
        "|---|---|---|---|---:|",
    ]
    for row in rows:
        name, version = row["name"], row["version"]
        lines.append(
            f"| [{name}](https://pypi.org/project/{name}/{version}/) | {version} | {row['scope']} | {row['license']} | {len(row['notices'])} |"
        )
    return "\n".join(lines)


if __name__ == "__main__":
    print(table(inventory()))
