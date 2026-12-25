import asyncio

import pytest

from tielsketch_mcp.connection import Connection
from tielsketch_mcp.errors import Fault


def test_write_is_never_replayed(isolated, monkeypatch):
    bridge = Connection(isolated)
    attempts = []

    async def interrupted(*args):
        attempts.append(1)
        raise ConnectionResetError

    monkeypatch.setattr(bridge, "select", lambda requested: ("a" * 32, 1111))
    monkeypatch.setattr(bridge, "exchange", interrupted)
    with pytest.raises(Fault, match="UNKNOWN_OUTCOME"):
        asyncio.run(bridge.call("execute_modeling_batch", {}))
    assert attempts == [1]


def test_bound_writes_fail_closed(isolated, host):
    async def run():
        bridge = Connection(isolated)
        info = await bridge.call("ping", {})
        assert info["permission"] == "READ_ONLY"
        args = {
            "action": "create_box",
            "width": 20,
            "height": 20,
            "depth": 20,
            "operation_id": "1" * 32,
            "model_id": info["model_id"],
            "session_id": info["session_id"],
            "revision": info["revision"],
        }
        for patch, error in (
            ({}, "READ_ONLY"),
            ({"session_id": "0" * 32}, "STALE_SESSION"),
            ({"revision": 42}, "STALE_REVISION"),
        ):
            with pytest.raises(Fault, match=error):
                await bridge.call("create_geometry", dict(args, **patch))
        host("replace")
        with pytest.raises(Fault, match="STALE_MODEL"):
            await bridge.call("create_geometry", args)
        fresh = await bridge.call("ping", {})
        assert (
            fresh["session_id"] != info["session_id"]
            and fresh["permission"] == "READ_ONLY"
        )
        bridge.close()

    asyncio.run(run())


def test_queued_write_rechecks_document_after_switch(isolated, host):
    """A stale job waiting behind another call must fail before write dispatch."""

    async def run():
        bridge = Connection(isolated)
        prior = await bridge.call("get_active_model", {})
        params = {
            **{
                key: prior[key]
                for key in ("instance_id", "session_id", "model_id", "revision")
            },
            "operation_id": "7" * 32,
            "action": "create_box",
            "width": 10,
            "height": 10,
            "depth": 10,
        }
        try:
            async with bridge.lock:
                task = asyncio.create_task(bridge.call("create_geometry", params))
                await asyncio.sleep(0)
                assert bridge.pending == 1 and not task.done()
                host("replace")
            with pytest.raises(Fault, match="STALE_MODEL"):
                await task
            after = await bridge.call("get_active_model", {})
            assert after["model_id"] != prior["model_id"]
            assert bridge.pending == 0
        finally:
            bridge.close()

    asyncio.run(run())
