import asyncio
import json
import os
import sys
from pathlib import Path

import pytest

from tielsketch_mcp.config import Settings
from tielsketch_mcp.connection import Connection
from tielsketch_mcp.errors import Fault
from tielsketch_mcp.protocol import (
    REQUEST,
    decode,
    encode,
    header,
    read_frame,
    validate_reply,
)
from tielsketch_mcp.server import TielSketchServer


@pytest.mark.parametrize("timeout", ["nan", "inf", "-1", "31", "0", "text"])
def test_config(timeout, monkeypatch):
    monkeypatch.setenv("TIELSKETCH_TIMEOUT", timeout)
    with pytest.raises(ValueError):
        Settings.load()


def test_valid_config(monkeypatch):
    monkeypatch.setenv("TIELSKETCH_TIMEOUT", "3")
    assert Settings.load().timeout == 3


@pytest.mark.parametrize(
    "bad",
    [
        b"[]",
        b"\xff",
        b'{"a":1,"a":2}',
        b'{"a":NaN}',
        b'{"a":1e999}',
        b'{"x":"' + b"a" * 16385 + b'"}',
    ],
)
def test_invalid_json(bad):
    with pytest.raises(Fault):
        decode(bad)


def test_splits_and_truncation():
    async def run():
        obj = {"label": "é漢字", "examples": [1.5, None]}
        raw = encode(obj)
        wire = header(len(raw), REQUEST) + raw
        for i in range(len(wire)):
            reader = asyncio.StreamReader()
            reader.feed_data(wire[:i])
            asyncio.get_running_loop().call_soon(reader.feed_data, wire[i:])
            assert decode(await read_frame(reader, REQUEST)) == obj
        reader = asyncio.StreamReader()
        reader.feed_data(wire[:-1])
        reader.feed_eof()
        with pytest.raises(asyncio.IncompleteReadError):
            await read_frame(reader, REQUEST)

    asyncio.run(run())


@pytest.mark.parametrize("size", [0, REQUEST + 1])
def test_size(size):
    with pytest.raises(Fault, match="TOO_LARGE"):
        header(size, REQUEST)


@pytest.mark.parametrize("field", ["v", "session", "id", "instance", "model"])
def test_response_mismatch(field):
    req = {"v": "1.0", "session": "a", "id": "b", "instance": "c", "model": "d"}
    reply = dict(req, ok=True, result={})
    assert validate_reply(req, reply) == {}
    reply[field] = "bad"
    with pytest.raises(Fault):
        validate_reply(req, reply)


@pytest.mark.parametrize(
    ("name", "params"),
    [
        ("get_components", {"offset": 1}),
        ("get_groups", {"limit": True}),
        ("get_groups", {"limit": 101}),
        ("get_model_hierarchy", {"depth": 9}),
        (
            "get_entity_info",
            {"model_id": "a" * 32, "persistent_id": "1", "instance_path": "2"},
        ),
        ("get_active_model", {"instance_id": "wrong"}),
        ("ping", {"code": "secret-sample"}),
        ("get_model_info", {"revision": -1}),
        ("get_scenes", {"offset": -1}),
        ("get_materials", {"limit": "1"}),
        ("get_entity_info", {"persistent_id": "1"}),
    ],
)
def test_strict_arguments(name, params, isolated):
    reply = asyncio.run(TielSketchServer(isolated).call_tool(name, params))
    assert (
        reply.is_error
        and reply.structured_content["error"]["code"] == "INVALID_ARGUMENT"
    )
    assert "secret-sample" not in reply.content[0].text


def test_ambiguous_and_expired_discovery(isolated):
    for char in ("a", "b"):
        item = isolated.root / (char * 32 + ".json")
        item.write_text(json.dumps({"instance": char * 32, "port": 30000, "v": "1.0"}))
    bridge = Connection(isolated)
    with pytest.raises(Fault, match="AMBIGUOUS"):
        bridge.select(None)
    assert bridge.select("b" * 32)[0] == "b" * 32
    os.utime(item, (0, 0))
    assert bridge.select(None)[0] == "a" * 32
    with pytest.raises(Fault, match="INSTANCE_CHANGED"):
        bridge.select("b" * 32)


def test_rbz_and_preservation(tmp_path):
    sys.path.insert(0, str(Path(__file__).parents[2] / "scripts"))
    from build_rbz import build, verify
    from install_extension import deploy

    package = tmp_path / "check.rbz"
    assert build(package) == build(package)
    files = verify(package)
    assert {
        "tielsketch.rb",
        *(
            f"tielsketch/{n}.rb"
            for n in [
                "main",
                "settings",
                "protocol",
                "session",
                "dispatcher",
                "bridge",
                "model_inspector",
                "diagnostics",
                "projects",
                "architecture",
                "architectural_geometry",
                "architectural_rules",
                "plan",
                "revisions",
                "workspace",
                "project_files",
                "occurrences",
            ]
        ),
    } <= files.keys()
    assert len(files) == 36 and [n for n in files if "/" not in n] == ["tielsketch.rb"]
    plugins = tmp_path / "Plugins"
    plugins.mkdir()
    (plugins / "other.rb").write_bytes(b"untouched")
    deploy(files, plugins, tmp_path / "bak")
    assert (plugins / "tielsketch.rb").read_bytes() == files["tielsketch.rb"]
    assert (plugins / "tielsketch/ui/status.html").is_file()
    assert (plugins / "other.rb").read_bytes() == b"untouched"


@pytest.mark.parametrize(
    "action",
    ["open_revision", "open_backup", "open_working", "restore", "sync_working"],
)
def test_project_reply_binding(action):
    req = {
        "v": "1.0",
        "instance": "a",
        "session": "b",
        "model": "old",
        "command": "manage_project",
        "params": {"action": action},
        "id": "c",
    }
    reply = dict(req, model="new", ok=True, result={})
    if action.startswith("open_"):
        assert validate_reply(req, reply) == {}
    else:
        with pytest.raises(Fault, match="STALE_MODEL"):
            validate_reply(req, reply)
