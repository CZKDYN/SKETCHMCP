"""Framed, authenticated UTF-8 transport. No SketchUp or MCP dependencies."""

import hmac
import json
import re
import secrets
import struct

from . import PROTOCOL
from .errors import Fault

HELLO = 4096
REQUEST = 256 * 1024
RESPONSE = 1024 * 1024


def encode(obj: dict) -> bytes:
    return json.dumps(
        obj, ensure_ascii=False, allow_nan=False, separators=(",", ":")
    ).encode("utf-8")


def unique(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise Fault("PROTOCOL_ERROR")
    return result


def check(value, depth=0):
    if depth > 16 or isinstance(value, (list, dict)) and len(value) > 1000:
        raise Fault("TOO_LARGE")
    if isinstance(value, str) and len(value.encode()) > 16384:
        raise Fault("TOO_LARGE")
    if isinstance(value, dict):
        for k, v in value.items():
            check(k, depth + 1)
            check(v, depth + 1)
    elif isinstance(value, list):
        for item in value:
            check(item, depth + 1)


def decode(raw: bytes) -> dict:
    try:
        obj = json.loads(raw.decode("utf-8"), object_pairs_hook=unique)
        if not isinstance(obj, dict):
            raise Fault("PROTOCOL_ERROR")
        check(obj)
        encode(obj)  # reject non-finite numbers and lone surrogates
        return obj
    except (ValueError, RecursionError, UnicodeError) as exc:
        raise Fault("PROTOCOL_ERROR") from exc


def header(length, cap):
    if not 0 < length <= cap:
        raise Fault("TOO_LARGE")
    return struct.pack(">I", length)


async def read_frame(reader, cap):
    size = int.from_bytes(await reader.readexactly(4), "big")
    header(size, cap)
    return await reader.readexactly(size)


def binary(value, size=16):
    if not isinstance(value, str) or not re.fullmatch(f"[0-9a-f]{{{2 * size}}}", value):
        raise Fault("PROTOCOL_ERROR")
    return bytes.fromhex(value)


class Channel:
    def __init__(self, reader, writer, epoch, key):
        self.reader, self.writer = reader, writer
        self.epoch, self.key = epoch, key
        self.sent = self.received = 0

    def mac(self, payload):
        return hmac.digest(self.key, payload, "sha256")

    async def hello(self, obj):
        raw = encode(obj)
        self.writer.write(header(len(raw), HELLO) + raw)
        await self.writer.drain()

    async def authenticate(self):
        client, nonce = secrets.token_bytes(16), secrets.token_bytes(32)
        await self.hello(
            {
                "v": PROTOCOL,
                "instance": self.epoch,
                "client": client.hex(),
                "nonce": nonce.hex(),
            }
        )
        msg = decode(await read_frame(self.reader, HELLO))
        if msg.get("v") != PROTOCOL:
            raise Fault("VERSION_MISMATCH")
        self.session = msg.get("session")
        self.transcript = (
            b"TielSketch/1"
            + binary(self.epoch)
            + client
            + nonce
            + binary(msg.get("nonce"), 32)
            + binary(self.session)
        )
        if not hmac.compare_digest(
            binary(msg.get("proof"), 32), self.mac(b"server" + self.transcript)
        ):
            raise Fault("AUTH_FAILED")
        await self.hello({"proof": self.mac(b"client" + self.transcript).hex()})
        info = await self.receive()
        if info.get("session") != self.session or info.get("instance") != self.epoch:
            raise Fault("STALE_SESSION")
        if info.get("error") == "BUSY":
            raise Fault("BUSY")
        if info.get("mode") != "read_only" or info.get("v") != PROTOCOL:
            raise Fault("VERSION_MISMATCH")
        return info

    def tag(self, direction, prefix, seq, raw):
        return self.mac(b"frame" + self.transcript + direction + prefix + seq + raw)

    async def send(self, obj):
        raw = encode(obj)
        prefix = header(40 + len(raw), REQUEST)
        self.sent += 1
        seq = self.sent.to_bytes(8, "big")
        self.writer.write(prefix + seq + self.tag(b"\x00", prefix, seq, raw) + raw)
        await self.writer.drain()

    async def receive(self):
        body = await read_frame(self.reader, RESPONSE)
        seq, tag, raw = body[:8], body[8:40], body[40:]
        expected = self.tag(b"\x01", header(len(body), RESPONSE), seq, raw)
        if not hmac.compare_digest(expected, tag):
            raise Fault("AUTH_FAILED")
        self.received += 1
        if int.from_bytes(seq, "big") != self.received:
            raise Fault("PROTOCOL_ERROR")
        return decode(raw)


def validate_reply(req, reply):
    if any(reply.get(k) != req[k] for k in ("v", "id", "instance", "session")):
        raise Fault("PROTOCOL_ERROR")
    if (
        reply.get("ok") is False
        and isinstance(reply.get("error"), str)
        and "result" not in reply
    ):
        code, sep, element = reply["error"].partition("|")
        if (
            sep
            and code.startswith("ARCH_")
            and re.fullmatch(r"[A-Za-z][A-Za-z0-9_-]{0,31}", element)
        ):
            fault = Fault(code)
            if fault.code == code:
                fault.details["element_id"] = element
                raise fault
        raise Fault(reply["error"])
    if (
        reply.get("ok") is not True
        or "error" in reply
        or not isinstance(reply.get("result"), dict)
    ):
        raise Fault("PROTOCOL_ERROR")
    opening = req.get("command") == "manage_project" and req["params"].get(
        "action"
    ) in {"open_working", "open_revision", "open_backup"}
    if req.get("model") and req["model"] != reply.get("model") and not opening:
        raise Fault("STALE_MODEL")
    return reply["result"]
