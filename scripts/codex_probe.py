"""Probe the registered tools through a local ephemeral Codex app-server thread.

No inference turn, prompt, geometry edit or raw model log. Only use --live on
a disposable model. Requires a Codex build supporting mcpServer/tool/call.
"""

import argparse
import json
import queue
import shutil
import subprocess
import threading
import time
from pathlib import Path

from tielsketch_mcp.tools import LEGACY, TOOLS


class Codex:
    def __init__(self):
        self.seq = 0
        self.responses = queue.Queue()
        self.proc = subprocess.Popen(
            [shutil.which("codex"), "app-server"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )
        threading.Thread(target=self.pump, daemon=True).start()

    def pump(self):
        for line in self.proc.stdout:
            msg = json.loads(line)
            if "id" in msg:
                self.responses.put(msg)
        self.responses.put(None)

    def send(self, msg):
        self.proc.stdin.write((json.dumps(msg) + "\n").encode())
        self.proc.stdin.flush()

    def rpc(self, method, params):
        self.seq += 1
        self.send(
            {"jsonrpc": "2.0", "id": self.seq, "method": method, "params": params}
        )
        while True:
            reply = self.responses.get(timeout=45)
            if not reply:
                raise RuntimeError("Codex exited")
            if "method" in reply:
                self.send(
                    {
                        "jsonrpc": "2.0",
                        "id": reply["id"],
                        "error": {"code": -32601, "message": "Unsupported"},
                    }
                )
                continue
            if reply["id"] == self.seq:
                if "error" in reply:
                    raise RuntimeError(f"{method}: {reply['error']['code']}")
                return reply["result"]

    def start(self):
        self.rpc(
            "initialize",
            {
                "clientInfo": {"name": "tielsketch_check", "version": "0.9.0rc1"},
                "capabilities": {"experimentalApi": True},
            },
        )
        self.send({"method": "initialized", "jsonrpc": "2.0"})
        thread = self.rpc(
            "thread/start",
            {
                "cwd": str(Path(__file__).resolve().parents[1]),
                "ephemeral": True,
                "approvalPolicy": "never",
                "sandbox": "read-only",
            },
        )
        self.thread = thread["thread"]["id"]
        for _ in range(12):
            status = self.rpc(
                "mcpServerStatus/list", {"threadId": self.thread, "limit": 100}
            )
            inventory = {s["name"]: s["tools"] for s in status["data"]}
            if set(inventory.get("tielsketch", {})) == set(TOOLS):
                print("Codex discovered", len(TOOLS), "TielSketch tools.", flush=True)
                for name in ("blender", "autocad"):
                    print(name, "tool count", len(inventory.get(name, {})))
                return
            time.sleep(1)
        raise RuntimeError(
            "Incomplete inventory: " + str(len(inventory.get("tielsketch", {})))
        )

    def call(self, tool, arguments=None):
        result = self.rpc(
            "mcpServer/tool/call",
            {
                "threadId": self.thread,
                "server": "tielsketch",
                "tool": tool,
                "arguments": arguments or {},
            },
        )
        return result.get("structuredContent") or json.loads(
            result["content"][0]["text"]
        )

    def close(self):
        self.proc.stdin.close()
        try:
            self.proc.wait(timeout=8)
        except subprocess.TimeoutExpired:
            self.proc.terminate()
            self.proc.wait(timeout=5)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--live", action="store_true", help="Inspect the open disposable model"
    )
    args = parser.parse_args()
    client = Codex()
    try:
        client.start()

        def read(name, **params):
            result = client.call(name, params)
            if not result["success"]:
                raise RuntimeError(name + " " + result["error"]["code"])
            data = result["data"]
            safe = {
                k: data[k]
                for k in (
                    "server_version",
                    "tool_count",
                    "round_trip_ms",
                    "sketchup_version",
                    "ruby_version",
                    "display_unit",
                    "root",
                    "modified",
                    "authenticated",
                )
                if k in data
            }
            if "items" in data:
                safe["rows"] = len(data["items"])
            print(name, "OK", safe, flush=True)
            return data

        read("get_server_info")
        if not args.live:
            return
        first = read("get_active_model")
        if first["saved"] or first["modified"]:
            raise RuntimeError("Use an unmodified disposable model")
        model = first["model_id"]
        occurrence = None
        for name in LEGACY:
            schema = TOOLS[name][0]
            if name in {"get_server_info", "get_active_model", "get_entity_info"}:
                continue
            args_for_tool = {}
            if "model_id" in schema.model_fields:
                args_for_tool.update(model_id=model, revision=first["revision"])
            data = read(name, **args_for_tool)
            if (
                data.get("model_id") != model
                or data.get("session_id") != first["session_id"]
            ):
                raise RuntimeError("Unexpected session change")
            if name in (
                "get_components",
                "get_groups",
                "get_selected_entities",
                "get_model_hierarchy",
            ):
                occurrence = occurrence or next(
                    (e for e in data["items"] if e["instance_path"]), None
                )
        if occurrence:
            row = read(
                "get_entity_info",
                model_id=model,
                persistent_id=occurrence["persistent_id"],
                instance_path=occurrence["instance_path"],
            )
            if row["instance_path"] != occurrence["instance_path"]:
                raise RuntimeError("Entity mismatch")
        else:
            print("Entity lookup skipped, no addressable occurrence")
        if first != read("get_active_model"):
            raise RuntimeError("Model identity, revision or modification state changed")
        print("Unchanged disposable model verified")
    finally:
        client.close()


if __name__ == "__main__":
    main()
