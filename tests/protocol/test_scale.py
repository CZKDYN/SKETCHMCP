"""Saturation, cancellation, resource pressure and reference traversal tests."""

import asyncio
import subprocess
import sys
from pathlib import Path

import pytest

from tielsketch_mcp.connection import Connection
from tielsketch_mcp.errors import Fault
from tielsketch_mcp.server import TielSketchServer

FIX = Path(__file__).parents[1] / "fixtures"


@pytest.mark.parametrize("fixture", ["scale.rb", "phase8_faults.rb"])
def test_reference_walk_and_journal(fixture, ruby, isolated):
    subprocess.run([ruby, str(FIX / fixture)], check=True, timeout=30)


def test_allocation_failure_in_capped_worker(tmp_path, isolated):
    subprocess.run(
        [sys.executable, "-I", str(FIX / "pressure.py"), "--isolated-test"],
        cwd=tmp_path,
        check=True,
        timeout=40,
    )


def test_no_queue_growth_under_burst(isolated, monkeypatch):
    async def run():
        conn = Connection(isolated)
        entered = asyncio.Event()

        async def blocked(*args):
            entered.set()
            await asyncio.Event().wait()

        monkeypatch.setattr(conn, "_run", blocked)
        for _ in range(30):
            entered.clear()
            tasks = [asyncio.create_task(conn.call("ping", {})) for _ in range(64)]
            await entered.wait()
            await asyncio.sleep(0)
            assert conn.pending == 8
            for task in tasks[:8]:
                task.cancel()
            results = await asyncio.gather(*tasks, return_exceptions=True)
            assert all(isinstance(t, asyncio.CancelledError) for t in results[:8])
            assert all(isinstance(t, Fault) and t.code == "BUSY" for t in results[8:])
            assert conn.pending == 0 and not conn.lock.locked() and conn.channel is None

    asyncio.run(run())


def test_repeated_transport_cancellation(isolated, monkeypatch):
    async def run():
        conn = Connection(isolated)
        entered = asyncio.Event()
        writers = []

        class Writer:
            closed = False

            def close(self):
                self.closed = True

        async def block(*args):
            conn.channel = type("Channel", (), {"writer": Writer()})()
            writers.append(conn.channel.writer)
            entered.set()
            await asyncio.Event().wait()

        monkeypatch.setattr(conn, "_run", block)
        for _ in range(100):
            entered.clear()
            task = asyncio.create_task(conn.call("get_model_statistics", {}))
            await entered.wait()
            task.cancel()
            with pytest.raises(asyncio.CancelledError):
                await task
            assert writers[-1].closed and not conn.channel and not conn.pending
        assert len(writers) == 100 and not conn.lock.locked()

    asyncio.run(run())


@pytest.mark.parametrize(
    "name,code",
    [
        ("ping", "LIMIT"),
        ("execute_modeling_batch", "UNKNOWN_OUTCOME"),
        ("apply_edit", "UNKNOWN_OUTCOME"),
        ("manage_project", "UNKNOWN_OUTCOME"),
        ("control_camera", "UNKNOWN_OUTCOME"),
    ],
)
def test_low_memory_replies(isolated, monkeypatch, name, code):
    async def run():
        conn = Connection(isolated)
        requests = []

        async def fault(*args):
            requests.append(name)
            raise MemoryError()

        monkeypatch.setattr(conn, "_run", fault)
        with pytest.raises(Fault, match=code):
            await conn.call(name, {})
        assert requests == [name] and not conn.pending and not conn.channel
        assert conn.last_error == code

    asyncio.run(run())


def test_memory_failure_after_dispatch(monkeypatch, isolated):
    import tielsketch_mcp.server as module

    def memory(*args, **kwargs):
        raise MemoryError

    client = TielSketchServer()
    original = module.response

    def fail_success(data=None, error=None, **kwargs):
        if not error:
            memory()
        return original(error=error)

    monkeypatch.setattr(module, "response", fail_success)

    async def completed(*_):
        return {"success": True}

    monkeypatch.setattr(client, "inspect", completed)
    reply = asyncio.run(
        client.call_tool(
            "save_test_model",
            {
                "instance_id": "1" * 32,
                "model_id": "2" * 32,
                "revision": 4,
                "session_id": "3" * 32,
                "operation_id": "4" * 32,
            },
        )
    )
    assert reply.structured_content["error"]["code"] == "UNKNOWN_OUTCOME"
