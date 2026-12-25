"""Client-side reporting only. No server tool accepts a local reference path."""

import math
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont, ImageOps


def scaled_length(
    span_px: float, known_px: float, known_mm: float, *, rectified: bool
) -> float:
    """Estimate a length on the same plane as a known rectified dimension."""
    if not rectified or not all(
        math.isfinite(x) and x > 0 for x in (span_px, known_px, known_mm)
    ):
        raise ValueError("Require a rectified plane and positive known spans")
    return span_px * known_mm / known_px


def font(size, bold=False):
    try:
        return ImageFont.truetype("segoeuib.ttf" if bold else "segoeui.ttf", size)
    except OSError:
        return ImageFont.load_default(size)


def panel(
    destination: Path,
    title: str,
    items: list[tuple[str, Path, str]],
    footer: str,
    *,
    portrait=False,
):
    """Compose labeled, proportional previews. Inputs and full size originals stay intact."""
    if not 1 <= len(items) <= 3:
        raise ValueError("Choose one to three views")
    w, h = (470, 705) if portrait else (684, 430)
    gap = 22
    width = (w + gap) * len(items) + gap
    with Image.new("RGB", (width, h + 238), "#102333") as board:
        draw = ImageDraw.Draw(board)

        def put(x, y, text, size, bold=False, ink="#F2F6FA", limit=None):
            face = font(size, bold)
            while (
                draw.textlength(text, font=face) > (limit or width - 2 * gap)
                and size > 12
            ):
                size -= 1
                face = font(size, bold)
            if draw.textlength(text, font=face) > (limit or width - 2 * gap):
                raise ValueError("Shorten label")
            draw.text((x, y), text, font=face, fill=ink)

        put(
            gap,
            13,
            "TIELSKETCH    /    VISUAL REVIEW                                     03",
            16,
            True,
            "#57DBC9",
        )
        put(gap, 37, title, 31, True)
        for i, (label, path, caption) in enumerate(items):
            x = gap + i * (w + gap)
            draw.rectangle((x, 93, x + w - 1, h + 174), fill="#1C3749")
            with Image.open(path) as im:
                if im.width * im.height > 24_000_000:
                    raise ValueError("Use a bounded preview")
                with ImageOps.contain(im, (w, h), Image.Resampling.LANCZOS) as tile:
                    board.paste(
                        tile, (x + (w - tile.width) // 2, 93 + (h - tile.height) // 2)
                    )
            put(x + 15, h + 102, label, 22, True, limit=w - 30)
            put(x + 15, h + 137, caption, 18, ink="#C5D8E5", limit=w - 30)
        put(gap, h + 189, footer, 18, ink="#86E3D5")
        with destination.open("xb") as out:
            board.save(out, format="PNG")
