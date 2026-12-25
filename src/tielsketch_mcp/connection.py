"""Lazy, single-flight client. Cancellation discards the stream, including late replies."""

import asyncio
import re
import time
import uuid
from collections import deque
from datetime import UTC, datetime

import pywintypes

from . import PROTOCOL
from .config import Settings, private
from .errors import Fault
from .protocol import Channel, decode, validate_reply
from .tools.actions import WRITES

UNCERTAIN_ON_FAILURE = WRITES | {
    "control_camera",
    "capture_viewport",
    "manage_project",
    "apply_edit",
    "plan_edit",
}


def discover(root):
    if not root.exists():
        return {}
    try:
        private(root.parent)
        private(root)
        found = {}
        for file in root.glob("*.json"):
            if not re.fullmatch("[0-9a-f]{32}", file.stem):
                continue
            try:
                private(file)
                st = file.stat()
                if st.st_size > 4096 or abs(time.time() - st.st_mtime) > 30:
                    continue
                doc = decode(file.read_bytes())
                port = doc.get("port")
                if (
                    doc.get("instance") != file.stem
                    or type(port) is not int
                    or not 1024 <= port <= 65535
                ):
                    raise Fault("PROTOCOL_ERROR")
                if doc.get("v") != PROTOCOL:
                    raise Fault("VERSION_MISMATCH")
                found[file.stem] = port
            except FileNotFoundError:
                continue
        return found
    except (OSError, pywintypes.error) as exc:
        raise Fault("INSECURE_STORAGE") from exc


class Connection:
    def __init__(self, settings: Settings):
        self.cfg = settings
        self.lock = asyncio.Lock()
        self.pending = 0
        self.channel = None
        self.target = self.model = self.revision = None
        self.info = {}
        self.last_ok = self.last_error = None
        self.performance = deque(maxlen=12)

    def close(self):
        if self.channel:
            self.channel.writer.close()
        self.channel = None
        self.info = {}
        self.model = self.revision = None

    def select(self, requested):
        found = discover(self.cfg.root)
        epoch = requested or self.target
        if not found:
            raise Fault("UNAVAILABLE")
        if epoch and epoch not in found:
            raise Fault("INSTANCE_CHANGED", instances=sorted(found))
        if not epoch and len(found) != 1:
            raise Fault("AMBIGUOUS", instances=sorted(found))
        epoch = epoch or next(iter(found))
        return epoch, found[epoch]

    async def connect(self, epoch, port):
        key_file = self.cfg.root / (epoch + ".key")
        try:
            private(key_file)
            if key_file.stat().st_size != 32:
                raise Fault("AUTH_FAILED")
            key = key_file.read_bytes()
        except (OSError, pywintypes.error) as exc:
            raise Fault("INSECURE_STORAGE") from exc
        reader, writer = await asyncio.open_connection("127.0.0.1", port)
        self.channel = Channel(reader, writer, epoch, key)
        self.info = await self.channel.authenticate()
        self.target = epoch
        self.model, self.revision = self.info.get("model"), self.info.get("revision")

    async def exchange(self, name, params, epoch, port, start):
        if self.channel and (epoch != self.target or self.channel.reader.at_eof()):
            self.close()
        if not self.channel:
            await self.connect(epoch, port)
        ch = self.channel
        assert ch
        req = {
            "v": PROTOCOL,
            "id": str(uuid.uuid4()),
            "instance": epoch,
            "session": ch.session,
            "command": name,
            "params": params,
            "budget_ms": max(
                1, int((self.timeout(name) - (time.perf_counter() - start)) * 1000)
            ),
        }
        if name not in {
            "ping",
            "get_sketchup_version",
            "get_active_model",
            "get_diagnostics",
        }:
            req.update(
                model=params.get("model_id") or self.model,
                revision=params.get("revision", self.revision),
            )
        await ch.send(req)
        reply = await ch.receive()
        result = validate_reply(req, reply)
        self.model, self.revision = reply.get("model"), reply.get("revision")
        return result

    def timeout(self, name):
        if name in WRITES | {
            "manage_project",
            "apply_edit",
            "plan_edit",
            "find_occurrences",
            "plan_architecture",
            "inspect_architecture",
        }:
            return 30.0
        return (
            max(self.cfg.timeout, 15.0)
            if name == "capture_viewport"
            else self.cfg.timeout
        )

    async def call(self, name, params):
        if self.pending >= 8:
            raise Fault("BUSY")
        self.pending += 1
        start = time.perf_counter()
        try:
            async with asyncio.timeout(self.timeout(name)):
                async with self.lock:
                    try:
                        return await self._run(name, params, start)
                    except Fault as exc:
                        if exc.code in {
                            "PROTOCOL_ERROR",
                            "AUTH_FAILED",
                            "CONNECTION_LOST",
                            "VERSION_MISMATCH",
                            "BUSY",
                            "UNKNOWN_OUTCOME",
                            "STALE_MODEL",
                        }:
                            self.close()
                        raise
                    except BaseException:
                        self.close()
                        raise
        except (TimeoutError, MemoryError) as exc:
            self.last_error = "LIMIT" if isinstance(exc, MemoryError) else "TIMEOUT"
            if name in UNCERTAIN_ON_FAILURE:
                self.last_error = "UNKNOWN_OUTCOME"
            raise Fault(self.last_error) from exc
        except Fault as exc:
            self.last_error = exc.code
            raise
        finally:
            self.pending -= 1

    async def _run(self, name, params, start):
        params = params.copy()
        requested = params.pop("instance_id", None)
        epoch, port = self.select(requested)
        for attempt in range(2):
            try:
                result = await self.exchange(name, params, epoch, port, start)
                break
            except (OSError, asyncio.IncompleteReadError) as exc:
                self.close()
                if name == "audit_model":
                    raise Fault("CONNECTION_LOST") from exc
                if name in UNCERTAIN_ON_FAILURE:
                    raise Fault("UNKNOWN_OUTCOME") from exc
                if attempt:
                    raise Fault("CONNECTION_LOST") from exc
                await asyncio.sleep(0.15)
                epoch, port = self.select(epoch)
        elapsed = round((time.perf_counter() - start) * 1000, 3)
        self.last_ok = datetime.now(UTC).isoformat()
        self.performance.append({"command": name, "elapsed_ms": elapsed})
        if name == "ping":
            result["round_trip_ms"] = elapsed
        return dict(
            **result,
            session_id=self.channel.session,
            instance_id=epoch,
            model_id=self.model,
            revision=self.revision,
        )
