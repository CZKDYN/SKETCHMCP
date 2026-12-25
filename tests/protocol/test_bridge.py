import asyncio
import os
import uuid

import pytest

from tielsketch_mcp import PROTOCOL
from tielsketch_mcp.connection import Connection, discover
from tielsketch_mcp.errors import Fault
from tielsketch_mcp.protocol import Channel


def test_ruby_pair(isolated, host):
    async def exercise():
        bridge = Connection(isolated)
        first = await bridge.call("get_active_model", {})
        assert first["title"] == "Fixture Ω"
        for _ in range(100):
            ping = await bridge.call("ping", {})
            assert first["session_id"] == ping["session_id"]
        for _ in range(12):
            row = await bridge.call("get_model_info", {})
            assert row["root"]["total"] == 0
            assert row["bounds"]["width"] == 25.4
        bridge.close()

    asyncio.run(exercise())


def test_stale_and_recovery(isolated, host):
    async def exercise():
        bridge = Connection(isolated)
        first = await bridge.call("get_active_model", {})
        host("replace")
        with pytest.raises(Fault, match="STALE_MODEL"):
            await bridge.call("get_model_bounds", {"model_id": first["model_id"]})
        second = await bridge.call("get_active_model", {})
        assert second["session_id"] != first["session_id"]
        assert second["model_id"] != first["model_id"]
        host("bump")
        with pytest.raises(Fault, match="STALE_REVISION"):
            await bridge.call("get_model_bounds", {"revision": 0})
        assert (await bridge.call("get_active_model", {}))["revision"] == 1
        bridge.close()

    asyncio.run(exercise())


def test_wrong_secret_busy_duplicates_and_denials(isolated, host):
    async def exercise():
        epoch, port = next(iter(discover(isolated.root).items()))
        bad = Channel(
            *await asyncio.open_connection("127.0.0.1", port), epoch, os.urandom(32)
        )
        with pytest.raises(Fault, match="AUTH_FAILED"):
            await bad.authenticate()
        bad.writer.close()
        bridge = Connection(isolated)
        info = await bridge.call("ping", {})
        with pytest.raises(Fault, match="BUSY"):
            await Connection(isolated).call("ping", {})
        ch = bridge.channel
        req = {
            "v": PROTOCOL,
            "id": str(uuid.uuid4()),
            "instance": epoch,
            "session": info["session_id"],
            "command": "ping",
            "params": {},
            "budget_ms": 500,
        }
        await ch.send(req)
        assert (await ch.receive())["ok"]
        await ch.send(req)
        assert (await ch.receive())["error"] == "DUPLICATE"
        for name, params, code in [
            ("eval_ruby", {}, "UNSUPPORTED"),
            ("ping", {"extra": 1}, "INVALID_ARGUMENT"),
        ]:
            await ch.send(dict(req, id=str(uuid.uuid4()), command=name, params=params))
            assert (await ch.receive())["error"] == code
        await ch.send(dict(req, session="0" * 32))
        with pytest.raises((asyncio.IncompleteReadError, ConnectionError)):
            await ch.receive()
        assert (await bridge.call("ping", {}))["session_id"] != info["session_id"]
        bridge.close()

    asyncio.run(exercise())


def test_paging_and_read_only_scope(isolated, host):
    async def exercise():
        bridge = Connection(isolated)
        first = await bridge.call("get_tags", {"offset": 0, "limit": 2})
        assert first["next_offset"] == 2
        second = await bridge.call(
            "get_tags",
            {
                "offset": 2,
                "limit": 3,
                "model_id": first["model_id"],
                "revision": first["revision"],
            },
        )
        assert second["next_offset"] is None
        assert [i["name"] for i in first["items"] + second["items"]] == [
            f"item-{j}" for j in range(5)
        ]
        for forbidden in (
            "delete_component",
            "set_material",
            "save",
            "eval",
            "set_camera",
            "move",
            "set_units",
        ):
            with pytest.raises(Fault, match="UNSUPPORTED"):
                await bridge.call(forbidden, {})
        bridge.close()

    asyncio.run(exercise())
