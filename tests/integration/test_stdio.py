import asyncio
import json
import os
import subprocess
import sys

import pytest
from mcp import Client, StdioServerParameters

from tielsketch_mcp.tools import ARCHITECTURE, AUDIT, LEGACY, PROJECTS, TOOLS, VISUAL
from tielsketch_mcp.tools.actions import MODELING, WRITES

EXPECTED = {
    "ping",
    "get_connection_status",
    "get_sketchup_version",
    "get_server_info",
    "get_capabilities",
    "get_active_model",
    "get_model_info",
    "get_model_units",
    "get_model_statistics",
    "get_selected_entities",
    "get_entity_info",
    "get_groups",
    "get_components",
    "get_materials",
    "get_tags",
    "get_scenes",
    "get_camera_info",
    "get_model_bounds",
    "get_model_hierarchy",
    "get_diagnostics",
}


def spec():
    return StdioServerParameters(
        command=sys.executable,
        args=["-I", "-m", "tielsketch_mcp"],
        env={"LOCALAPPDATA": os.environ["LOCALAPPDATA"]},
    )


@pytest.mark.parametrize("mode", ["auto", "legacy"])
def test_offline_discovery(isolated, mode):
    async def exercise():
        async with Client(spec(), mode=mode) as client:
            tools = (await client.list_tools()).tools
            assert (
                {t.name for t in tools}
                == set(TOOLS)
                == EXPECTED
                | set(MODELING)
                | set(VISUAL)
                | set(PROJECTS)
                | set(ARCHITECTURE)
                | set(AUDIT)
                | {"plan_electrical_layout", "prepare_electrical_layout"}
            )
            assert set(LEGACY) == EXPECTED and len(LEGACY) == 20
            assert len(tools) == 47
            for t in tools:
                assert t.annotations.read_only_hint == (
                    t.name
                    not in WRITES
                    | {
                        "apply_edit",
                        "manage_project",
                        "capture_viewport",
                        "inspect_visual",
                        "control_camera",
                    }
                ) and t.annotations.destructive_hint == (
                    t.name in WRITES | {"manage_project", "apply_edit"}
                )
                assert t.description and t.input_schema["additionalProperties"] is False
            for name, args, code in [
                ("get_model_info", {}, "UNAVAILABLE"),
                ("get_groups", {"limit": 0}, "INVALID_ARGUMENT"),
                ("save_model", {}, "UNSUPPORTED"),
            ]:
                result = await client.call_tool(name, args)
                assert (
                    result.is_error
                    and result.structured_content["error"]["code"] == code
                )
            assert (await client.call_tool("get_server_info")).structured_content[
                "data"
            ]["tool_count"] == 47

    asyncio.run(exercise())


def test_stream_clean_and_process_exits(isolated):
    proc = subprocess.Popen(
        [sys.executable, "-I", "-m", "tielsketch_mcp"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    try:
        proc.stdin.write(
            json.dumps(
                {
                    "jsonrpc": "2.0",
                    "id": "stdio",
                    "method": "initialize",
                    "params": {
                        "protocolVersion": "2025-11-25",
                        "capabilities": {},
                        "clientInfo": {"name": "test", "version": "1"},
                    },
                }
            ).encode()
            + b"\n"
        )
        proc.stdin.flush()
        first = proc.stdout.readline()
        assert json.loads(first)["id"] == "stdio"
        stdout, stderr = proc.communicate(timeout=10)
        assert stdout == b"" and proc.returncode == 0
        assert b"Traceback" not in stderr
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()


def test_stdio_to_actual_ruby_transport(host):
    async def exercise():
        async with Client(spec()) as client:
            first = (await client.call_tool("ping")).structured_content["data"]
            assert first["connected"] and first["round_trip_ms"] > 0
            r = await client.call_tool("get_model_bounds")
            assert not r.is_error
            assert r.structured_content["data"]["width"] == 25.4
            assert json.loads(r.content[0].text) == r.structured_content

    asyncio.run(exercise())
