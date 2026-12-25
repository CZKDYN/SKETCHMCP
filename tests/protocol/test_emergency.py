"""Exercise the real loopback server with a disposable Ruby host."""

import asyncio
import subprocess
from pathlib import Path

from tielsketch_mcp.connection import Connection, discover


def test_epoch_restart(host, isolated):
    async def run():
        client = Connection(isolated)
        before = await client.call("ping", {})
        assert before["permission"] == "READ_ONLY"
        host("emergency")
        assert not discover(isolated.root)
        assert not list(isolated.root.glob("*.key"))
        client.close()
        host("restart")
        fresh = Connection(isolated)
        after = await fresh.call("ping", {})
        assert after["session_id"] != before["session_id"]
        assert after["instance_id"] != before["instance_id"]
        assert after["permission"] == "READ_ONLY" and not after["viewport_enabled"]
        fresh.close()

    asyncio.run(run())


def test_panel_snapshot_and_lifecycle(ruby, isolated):
    subprocess.run(
        [ruby, str(Path(__file__).parents[1] / "fixtures/panel.rb")],
        check=True,
        timeout=20,
    )
    assert not list(isolated.root.iterdir())
