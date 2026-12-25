import asyncio
import hmac
import json
import os
import struct
from pathlib import Path

import pytest

from tielsketch_mcp.config import Settings
from tielsketch_mcp.connection import Connection, discover
from tielsketch_mcp.errors import Fault
from tielsketch_mcp.protocol import REQUEST, Channel, header


def test_unresponsive_and_cancel(isolated):
    async def exercise():
        sockets = []
        connected = asyncio.Event()

        async def stall(reader, writer):
            sockets.append(writer)
            connected.set()
            await reader.read()
            writer.close()

        listener = await asyncio.start_server(stall, "127.0.0.1", 0)
        async with listener:
            epoch = "b" * 32
            (isolated.root / (epoch + ".key")).write_bytes(os.urandom(32))
            port = listener.sockets[0].getsockname()[1]
            (isolated.root / (epoch + ".json")).write_text(
                json.dumps({"port": port, "instance": epoch, "v": "1.0"})
            )
            bridge = Connection(Settings(isolated.root, 0.4))
            with pytest.raises(Fault, match="TIMEOUT"):
                await bridge.call("ping", {})
            assert bridge.channel is None
            connected.clear()
            pending = asyncio.create_task(bridge.call("ping", {}))
            await asyncio.wait_for(connected.wait(), 2)
            pending.cancel()
            with pytest.raises(asyncio.CancelledError):
                await pending
            assert (
                bridge.channel is None
                and not bridge.lock.locked()
                and not bridge.pending
            )
            await asyncio.sleep(0.05)
            assert all(w.is_closing() for w in sockets)

    asyncio.run(exercise())


def test_signed_replay_and_bad_tag():
    async def exercise():
        reader = asyncio.StreamReader()
        ch = Channel(reader, None, "unused", os.urandom(32))
        ch.transcript = os.urandom(48)
        seq = (1).to_bytes(8, "big")
        raw = b'{"answer":42}'
        prefix = header(len(raw) + 40, REQUEST)
        tag = hmac.digest(
            ch.key, b"frame" + ch.transcript + b"\x01" + prefix + seq + raw, "sha256"
        )
        good = prefix + seq + tag + raw
        reader.feed_data(good + good + good.replace(b"42", b"43"))
        assert (await ch.receive())["answer"] == 42
        with pytest.raises(Fault, match="PROTOCOL_ERROR"):
            await ch.receive()
        with pytest.raises(Fault, match="AUTH_FAILED"):
            await ch.receive()

    asyncio.run(exercise())


def test_partial_and_invalid_handshakes_leave_host_responsive(isolated, host):
    async def exercise():
        port = next(iter(discover(isolated.root).values()))
        _, writer = await asyncio.open_connection("127.0.0.1", port)
        writer.write(b"\x00\x00\x01")
        await writer.drain()
        bridge = Connection(isolated)
        assert (await bridge.call("ping", {}))["extension_version"] == "0.9.0rc1"
        writer.close()
        for raw in (
            struct.pack(">I", 99999),
            b"\x00\x00\x00\x03[1]",
            b"\x00\x00\x00\x02{}",
        ):
            r, w = await asyncio.open_connection("127.0.0.1", port)
            w.write(raw)
            await w.drain()
            assert await asyncio.wait_for(r.read(1), 2) == b""
            w.close()
        assert (await bridge.call("ping", {}))["extension_version"] == "0.9.0rc1"
        bridge.close()

    asyncio.run(exercise())


def test_host_expires_session(ruby, isolated):
    import subprocess

    # Advance a stub monotonic clock around a real Ruby Session without sleeping five minutes.
    rb = r"""
    require 'tielsketch/settings'
    require 'tielsketch/protocol'
    require 'tielsketch/session'
    def TielSketch.now = 0.0
    session = TielSketch::Session.new(nil, 'a' * 32, 'k' * 32, nil, nil)
    session.instance_variable_set(:@phase, :active)
    def TielSketch.now = 301.0
    begin
      session.tick(false)
      abort 'Expected expiry'
    rescue TielSketch::Fault => e
      raise unless e.message == 'STALE_SESSION'
    end
    """
    subprocess.run(
        [ruby, "-I", str(Path(__file__).parents[2] / "sketchup_extension"), "-e", rb],
        check=True,
        timeout=10,
    )


def test_queue_bound(isolated):
    async def exercise():
        bridge = Connection(isolated)
        await bridge.lock.acquire()
        pending = [asyncio.create_task(bridge.call("ping", {})) for _ in range(8)]
        await asyncio.sleep(0)
        with pytest.raises(Fault, match="BUSY"):
            await bridge.call("ping", {})
        for task in pending:
            task.cancel()
        await asyncio.gather(*pending, return_exceptions=True)
        bridge.lock.release()
        assert bridge.pending == 0

    asyncio.run(exercise())
