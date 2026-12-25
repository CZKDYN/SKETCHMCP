"""Windows job process cap for this ephemeral Python worker only."""

import asyncio
import sys
import uuid
from pathlib import Path

import win32api
import win32job
import win32process

from tielsketch_mcp.config import Settings
from tielsketch_mcp.connection import Connection
from tielsketch_mcp.errors import Fault


async def main():
    if len(sys.argv) != 2 or sys.argv[1] != "--isolated-test" or not __debug__:
        raise RuntimeError("Requires standalone test worker")
    bridge = Connection(Settings(Path.cwd()))
    job = win32job.CreateJobObject(None, uuid.uuid4().hex)
    process = win32api.GetCurrentProcess()
    usage = win32process.GetProcessMemoryInfo(process)["PagefileUsage"]
    info = win32job.QueryInformationJobObject(
        job, win32job.JobObjectExtendedLimitInformation
    )
    info["BasicLimitInformation"]["LimitFlags"] = (
        win32job.JOB_OBJECT_LIMIT_PROCESS_MEMORY
    )
    info["ProcessMemoryLimit"] = usage + 16 * 1024**2
    win32job.SetInformationJobObject(
        job, win32job.JobObjectExtendedLimitInformation, info
    )
    win32job.AssignProcessToJobObject(job, process)
    bridge.select = lambda _: ("a" * 32, 1234)
    calls = []

    async def constrained(name, *_):
        calls.append(name)
        if name == "execute_modeling_batch":
            bytearray(64 * 1024**2)
            raise AssertionError("Allocation did not hit worker cap")
        bridge.channel = type("Stub", (), {"session": "b" * 32})()
        return {}

    bridge.exchange = constrained
    try:
        await bridge.call("execute_modeling_batch", {})
    except Fault as exc:
        assert exc.code == "UNKNOWN_OUTCOME"
        assert not bridge.pending and not bridge.channel and not bridge.lock.locked()
    else:
        raise AssertionError("Expected memory failure")
    assert (await bridge.call("ping", {}))["instance_id"] == "a" * 32
    assert calls == ["execute_modeling_batch", "ping"]
    print("PASS isolated pressure, no replay, queue restored")


if __name__ == "__main__":
    asyncio.run(main())
