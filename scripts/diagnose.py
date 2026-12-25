"""SDK stdio diagnostics. Keep model names, paths and payloads out of the report."""

import argparse
import asyncio
import json
import statistics
import sys
import time

from mcp import Client, StdioServerParameters

from tielsketch_mcp.tools import LEGACY, TOOLS


async def run(live=False, count=1, instance=None):
    start = time.perf_counter()
    spec = StdioServerParameters(
        command=sys.executable, args=["-I", "-m", "tielsketch_mcp"]
    )
    async with Client(spec, read_timeout_seconds=35) as client:
        names = {t.name for t in (await client.list_tools()).tools}
        if names != set(TOOLS):
            raise RuntimeError("Tool inventory mismatch")
        print(
            "MCP",
            client.protocol_version,
            "tools",
            len(names),
            "start through discovery ms",
            round(1000 * (time.perf_counter() - start), 2),
        )
        args = {"instance_id": instance} if instance else {}

        async def call(name, **extra):
            result = await client.call_tool(name, {**args, **extra})
            payload = result.structured_content
            if result.is_error or not payload["success"]:
                print(name, "ERROR", payload["error"]["code"])
                return None
            return payload["data"]

        status = await call("get_connection_status")
        print(
            "Authenticated", status["authenticated"], "last error", status["last_error"]
        )
        if not live:
            return True
        if not status["authenticated"]:
            return False
        first = await call("get_active_model")
        if first is None:
            return False
        if first["saved"] or first["modified"]:
            print("Live sweep requires a new, unmodified, disposable model.")
            return False
        model, session = first["model_id"], first["session_id"]
        times = []
        for _ in range(count):
            ping = await call("ping")
            if not ping or ping["session_id"] != session or ping["model_id"] != model:
                return False
            times.append(ping["round_trip_ms"])
        print(
            "Pings",
            len(times),
            "mean ms",
            round(statistics.mean(times), 3),
            "max ms",
            max(times),
            "one session",
        )
        ok = True
        entity = None
        for name in LEGACY:
            if name in (
                "get_server_info",
                "ping",
                "get_connection_status",
                "get_entity_info",
            ):
                continue
            t = time.perf_counter()
            data = await call(name)
            if not data:
                ok = False
                continue
            if data.get("model_id") != model:
                raise RuntimeError("Active model changed")
            public = {
                k: data[k]
                for k in (
                    "sketchup_version",
                    "ruby_version",
                    "ruby_patchlevel",
                    "display_unit",
                    "root",
                    "expanded",
                    "saved",
                    "modified",
                    "projection",
                    "empty",
                )
                if k in data
            }
            if "items" in data:
                public["returned"] = len(data["items"])
                if name in (
                    "get_groups",
                    "get_components",
                    "get_selected_entities",
                    "get_model_hierarchy",
                ):
                    entity = entity or next(
                        (e for e in data["items"] if e["instance_path"]), None
                    )
            print(
                name,
                round(1000 * (time.perf_counter() - t), 2),
                "ms",
                json.dumps(public),
            )
        if entity:
            row = await call(
                "get_entity_info",
                model_id=model,
                persistent_id=entity["persistent_id"],
                instance_path=entity["instance_path"],
            )
            match = row is not None and row["persistent_id"] == entity["persistent_id"]
            print("get_entity_info matches", match)
            ok &= match
        else:
            print("No occurrence for entity lookup")
        last = await call("get_active_model")
        same = first == last
        print("Same model, session, revision and modified flag:", same)
        return ok and same


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--live", action="store_true")
    parser.add_argument("--pings", type=int, default=1)
    parser.add_argument("--instance")
    args = parser.parse_args()
    if not 1 <= args.pings <= 1000:
        parser.error("Use 1 to 1000 pings")
    sys.exit(0 if asyncio.run(run(args.live, args.pings, args.instance)) else 1)
