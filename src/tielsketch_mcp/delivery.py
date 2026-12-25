"""MCP delivery uses opaque image blocks separate from JSON metadata."""

import base64
import io
import time
import uuid

from mcp import types
from PIL import Image, ImageDraw, ImageFont

from .errors import Fault
from .images import keep, spool
from .tools.visual import PRESETS, RESOLUTIONS


def contact(items, model):
    columns = 2 if len(items) in (2, 4) else 3
    rows = len(items) // columns
    board = Image.new("RGB", (columns * 512 + 24, rows * 346 + 92), "#101d2a")
    pen = ImageDraw.Draw(board)
    pen.text(
        (24, 16),
        "TIELSKETCH    /    VIEWPORT INSPECTION",
        fill="#ecf6fa",
        font=ImageFont.load_default(size=22),
    )
    pen.text(
        (26, 48),
        "MODEL   " + model[:12].upper() + "    /    NATIVE SKETCHUP VIEWS",
        fill="#67d5c0",
        font=ImageFont.load_default(size=14),
    )
    for index, (label, raw) in enumerate(items):
        x = 24 + (index % columns) * 512
        y = 80 + (index // columns) * 346
        pen.rectangle((x, y, x + 490, y + 321), fill="#203549")
        with Image.open(io.BytesIO(raw)) as im:
            im.thumbnail((490, 276), Image.Resampling.LANCZOS)
            board.paste(
                im,
                (x + (490 - im.width) // 2, y + (276 - im.height) // 2),
                im if im.mode == "RGBA" else None,
            )
        pen.text(
            (x + 14, y + 288),
            f"{index + 1:02d}    {label.replace('_', ' ').upper()}",
            fill="#ecf6fa",
            font=ImageFont.load_default(size=17),
        )
    buffer = io.BytesIO()
    board.save(buffer, format="PNG")
    board.close()
    return buffer.getvalue()


def block(raw, fmt):
    return types.ImageContent(
        data=base64.b64encode(raw).decode("ascii"), mime_type="image/" + fmt.lower()
    )


async def deliver(bridge, params):
    p = params.copy()
    views = p.pop("views", None) or PRESETS.get(
        p.get("preset"), [p.pop("view", "current")]
    )
    sheet = p.pop("contact_sheet", False)
    p.pop("preset", None)
    label = p.pop("filename")
    album = p.pop("album")
    mode = p.pop("delivery")
    limit = p.pop("max_image_bytes")
    profile = p.pop("profile")
    p.setdefault("antialias", profile != "draft")
    w, h = RESOLUTIONS[p.pop("resolution")]
    p.setdefault("width", w)
    p.setdefault("height", h)
    related = p.pop("operation_id", None)
    batch = uuid.uuid4().hex
    records, blocks, tiles = [], [], []
    total = 0
    started = time.perf_counter()
    root = bridge.cfg.root

    def publish(raw, fmt, title, key, metadata, send):
        nonlocal total
        if mode in ("FILE", "BOTH") or (sheet and not send):
            metadata["path"] = keep(root, title, key, fmt, raw, album)
        if send and mode in ("IMAGE", "BOTH"):
            total += len(raw)
            if total > limit:
                raise Fault("IMAGE_BUDGET")
            begin = time.perf_counter()
            blocks.append(block(raw, fmt))
            metadata["encode_ms"] = round((time.perf_counter() - begin) * 1000, 3)

    for view in views:
        request = dict(p, view=view, capture_id=uuid.uuid4().hex)
        response = await bridge.call("capture_viewport", request)
        check = time.perf_counter()
        raw = spool(root, request, response)
        response["decode_ms"] = round((time.perf_counter() - check) * 1000, 3)
        if response["suspect_blank"]:
            response["warnings"].append("SUSPICIOUSLY_UNIFORM")
        if p["transparent"] and not response["transparent_pixels"]:
            response["warnings"].append("NO_TRANSPARENT_PIXELS")
        publish(
            raw,
            p["format"],
            label + "-" + view,
            request["capture_id"],
            response,
            not sheet,
        )
        if sheet:
            tiles.append((view, raw))
        for k in ("model_id", "session_id", "instance_id", "revision"):
            if response.pop(k) != params[k]:
                raise Fault("STALE_SESSION")
        records.append(response)
    out = {k: params[k] for k in ("model_id", "revision", "instance_id", "session_id")}
    out.update(
        inspection_id=batch,
        operation_id=related,
        profile=profile,
        images=records,
        delivery=mode,
        camera_restored=all(r["restored"] for r in records),
    )
    if sheet:
        raw = contact(tiles, params["model_id"])
        meta = {"format": "PNG", "bytes": len(raw), "views": views}
        publish(raw, "PNG", label + "-sheet", batch, meta, True)
        out["sheet"] = meta
    out["total_ms"] = round((time.perf_counter() - started) * 1000, 3)
    return out, blocks
