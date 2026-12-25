"""Private, isolated Windows setup fixtures. Never install into a real profile."""

import io
import json
import os
import sys
import zipfile
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).parents[2] / "scripts"))
import build_rbz as rbz
import extension_files as files
import install_extension as setup
import register_codex as config


@pytest.fixture
def lab(tmp_path, monkeypatch):
    root = tmp_path / "Tést 样品"
    root.mkdir()
    plugins = root / "Plugins"
    plugins.mkdir()
    (plugins / "neighbor.rb").write_bytes(b"untouched")
    backups = root / "backups"
    prior = {k: v for k, v in rbz.contents().items() if "/ui/" not in k}
    prior["tielsketch.rb"] = b"fixture loader"
    monkeypatch.setattr(files, "PRIOR", files.digest(prior))
    yield plugins, backups, prior
    assert (plugins / "neighbor.rb").read_bytes() == b"untouched"


def test_upgrade_and_restore(lab):
    plugins, backups, prior = lab
    files.write_tree(plugins / "staged", prior)
    for n in files.OWNED:
        (plugins / "staged" / n).rename(plugins / n)
    current = rbz.contents()
    files.deploy(current, plugins, backups)
    (stamp,) = [p.name for p in backups.iterdir()]
    assert files.read_owned(plugins) == current
    assert files.backup_files(backups, stamp) == prior
    files.deploy(current, plugins, backups)
    assert len(list(backups.iterdir())) == 1
    files.deploy(prior, plugins, backups, restore=stamp)
    assert files.read_owned(plugins) == prior
    files.deploy({}, plugins, backups)
    assert not files.read_owned(plugins)
    files.deploy({}, plugins, backups)


@pytest.mark.parametrize("cut", [1, 2, 3, 4])
@pytest.mark.parametrize("failure", [PermissionError, KeyboardInterrupt])
def test_interrupted_swap(lab, monkeypatch, cut, failure):
    plugins, backups, prior = lab
    files.write_tree(plugins / "staged", prior)
    for n in files.OWNED:
        (plugins / "staged" / n).rename(plugins / n)
    rename = Path.rename
    count = 0

    def interrupt(src, dest):
        nonlocal count
        if src.parent == plugins or dest.parent == plugins:
            count += 1
            if count == cut:
                raise failure()
        return rename(src, dest)

    monkeypatch.setattr(Path, "rename", interrupt)
    with pytest.raises(failure):
        files.deploy(rbz.contents(), plugins, backups)
    if failure is KeyboardInterrupt:
        with pytest.raises(RuntimeError, match="Interrupted"):
            files.deploy({}, plugins, backups)
        files.recover(plugins, backups)
    assert files.read_owned(plugins) == prior
    assert not (plugins.parent / files.PENDING).exists()


@pytest.mark.parametrize(
    "name", ["tielsketch.rb", "tielsketch/panel.rb", "tielsketch/unrelated.txt"]
)
def test_unrecognized_files_preserved(lab, name):
    plugins, backups, _ = lab
    files.deploy(rbz.contents(), plugins, backups)
    (plugins / name).write_bytes(b"manual")
    for action in [{}, rbz.contents()]:
        with pytest.raises(ValueError):
            files.deploy(action, plugins, backups)
        assert (plugins / name).read_bytes() == b"manual"


def test_link_and_backup_boundary(lab):
    plugins, backups, _ = lab
    os.link(plugins / "neighbor.rb", plugins / "tielsketch.rb")
    with pytest.raises(ValueError):
        files.deploy({}, plugins, backups)
    with pytest.raises(ValueError):
        files.backup_files(backups, "../Plugins")


@pytest.mark.parametrize(
    "name",
    [
        "../outside",
        "tielsketch/../../escape",
        "/absolute",
        "C:/outside",
        "tielsketch.rb",
        "TIELSKETCH.RB",
        "tielsketch/a:stream",
        "tielsketch\\alias.rb",
    ],
)
def test_untrusted_archive(tmp_path, name):
    archive = tmp_path / "bad.rbz"
    raw = io.BytesIO()
    with zipfile.ZipFile(raw, "w") as z:
        z.writestr(name, b"unexpected")
    archive.write_bytes(raw.getvalue())
    with pytest.raises(ValueError):
        rbz.verify(archive)
    assert len(list(tmp_path.iterdir())) == 1


def test_trailing_data_and_tampering(tmp_path):
    archive = tmp_path / "extension.rbz"
    rbz.build(archive)
    raw = archive.read_bytes()
    for changed in [
        b"",
        raw + b"extra",
        raw[:-1],
        raw.replace(b"status.js", b"status.jx"),
    ]:
        archive.write_bytes(changed)
        with pytest.raises(ValueError):
            rbz.verify(archive)


def test_fresh_profile_year_and_restrictions(tmp_path, monkeypatch, isolated, capsys):
    current = tmp_path / "Ómega"
    monkeypatch.setenv("APPDATA", str(current))
    monkeypatch.setenv("CODEX_HOME", str(tmp_path / "client"))
    monkeypatch.setattr(setup, "running", lambda: False)
    monkeypatch.setattr(
        setup.win32api, "GetFileVersionInfo", lambda *_: {"FileVersionMS": 26 << 16}
    )
    roots = [current / f"SketchUp/SketchUp {year}/SketchUp" for year in [2027, 2026]]
    for p in roots:
        p.mkdir(parents=True)
    with pytest.raises(RuntimeError, match="Initialize"):
        setup.destination()
    for p in roots:
        (p / "SharedPreferences.json").write_bytes(b"{}")
    pkg = tmp_path / "fixture.rbz"
    rbz.build(pkg)
    monkeypatch.setattr(setup, "PACKAGE", pkg)
    assert setup.run("status") == 0
    output = capsys.readouterr().out
    assert (
        str(tmp_path) not in output and json.loads(output)["registration"] == "absent"
    )
    with pytest.raises(RuntimeError, match="Signed"):
        setup.run("install", "signed-only")
    assert not (roots[1] / "Plugins").exists()
    assert setup.run("install") == 0
    assert files.read_owned(roots[1] / "Plugins") == rbz.contents()
    assert not (roots[0] / "Plugins").exists()
    assert all((p / "SharedPreferences.json").read_bytes() == b"{}" for p in roots)
    monkeypatch.setattr(setup, "running", lambda: True)
    for name in ["install", "uninstall", "recover", "rollback"]:
        with pytest.raises(RuntimeError, match="Close SketchUp"):
            setup.run(name)
    monkeypatch.setattr(
        setup.win32api, "GetFileVersionInfo", lambda *_: {"FileVersionMS": 27 << 16}
    )
    with pytest.raises(RuntimeError, match="2026"):
        setup.destination()


def test_stale_registration(tmp_path, monkeypatch):
    monkeypatch.setenv("CODEX_HOME", str(tmp_path))
    monkeypatch.setattr(config, "EXPECTED", Path(sys.executable))
    path = tmp_path / "config.toml"
    raw = b'[mcp_servers.tielsketch]\ncommand="other"\nargs=[]\n'
    path.write_bytes(raw)
    assert config.registration_status() == "conflict"
    for remove in (True, False):
        with pytest.raises(RuntimeError, match="Conflicting"):
            config.register(remove)
        assert path.read_bytes() == raw
    assert not list(tmp_path.glob("*.bak"))


@pytest.mark.parametrize("action", ["install", "uninstall"])
@pytest.mark.parametrize("cut", [1, 2])
def test_recover_after_rename(lab, monkeypatch, action, cut):
    plugins, backups, _ = lab
    current = rbz.contents()
    if action == "uninstall":
        files.deploy(current, plugins, backups)
    before = files.read_owned(plugins)
    count = 0
    rename = Path.rename

    def interrupt(src, dest):
        nonlocal count
        result = rename(src, dest)
        if src.parent == plugins or dest.parent == plugins:
            count += 1
            if count == cut:
                raise KeyboardInterrupt()
        return result

    with monkeypatch.context() as patch:
        patch.setattr(Path, "rename", interrupt)
        with pytest.raises(KeyboardInterrupt):
            files.deploy({} if before else current, plugins, backups)
    files.recover(plugins, backups)
    assert files.read_owned(plugins) == before


def test_duplicate_and_link_metadata(tmp_path):
    path = tmp_path / "bad.rbz"
    with zipfile.ZipFile(path, "w") as z:
        z.writestr("tielsketch.rb", b"first")
        with pytest.warns(UserWarning, match="Duplicate"):
            z.writestr("tielsketch.rb", b"second")
    with pytest.raises(ValueError):
        rbz.verify(path)
    with zipfile.ZipFile(path, "w") as z:
        for name, body in rbz.contents().items():
            entry = zipfile.ZipInfo(name)
            entry.create_system = 3
            entry.external_attr = 0o120777 << 16
            z.writestr(entry, body)
    with pytest.raises(ValueError):
        rbz.verify(path)


def test_staged_unknown_is_preserved(lab):
    plugins, backups, _ = lab
    pending = plugins.parent / files.PENDING
    pending.mkdir()
    intruder = pending / "other.txt"
    intruder.write_bytes(b"keep")
    with pytest.raises(ValueError):
        files.recover(plugins, backups)
    assert intruder.read_bytes() == b"keep"


def test_panel_assets_are_local():
    bundle = rbz.contents()
    markup = bundle["tielsketch/ui/status.html"].decode()
    script = bundle["tielsketch/ui/status.js"].decode()
    assert "default-src 'none'" in markup and "script-src 'self'" in markup
    assert "innerHTML" not in script and "textContent" in script
    assert "http:" not in markup and "https:" not in markup
    assert {line.strip() for line in script.splitlines() if "sketchup." in line} == {
        "window.sketchup.refresh();",
        "window.sketchup.emergencyStop();",
    }
