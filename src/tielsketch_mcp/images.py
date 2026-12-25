"""Private native image spool and raster validation. No arbitrary path inputs."""

import hashlib
import io
import re
from pathlib import Path

from PIL import Image, ImageStat

from .config import private
from .errors import Fault

LIMIT = 16 * 1024 * 1024
EXT = {"PNG": "png", "JPEG": "jpg"}


def validate(raw: bytes, fmt: str, size: tuple[int, int], empty=False):
    if not 0 < len(raw) <= LIMIT or max(size) > 4096 or size[0] * size[1] > 8_847_360:
        raise Fault("BAD_IMAGE")
    try:
        with Image.open(io.BytesIO(raw), formats=[fmt]) as im:
            if im.format != fmt or im.size != size or getattr(im, "n_frames", 1) != 1:
                raise Fault("BAD_IMAGE")
            im.verify()
        with Image.open(io.BytesIO(raw), formats=[fmt]) as im:
            im.load()
            alpha = "A" in im.getbands()
            im.thumbnail((192, 192))
            transparent = alpha and im.getchannel("A").getextrema()[0] < 255
            blank = max(ImageStat.Stat(im.convert("RGB")).stddev) < 0.7 or (
                alpha and im.getchannel("A").getextrema()[1] == 0
            )
            return {
                "width": size[0],
                "height": size[1],
                "format": fmt,
                "has_alpha": alpha,
                "transparent_pixels": transparent,
                "suspect_blank": bool(blank and not empty),
                "empty_model": empty,
            }
    except (OSError, SyntaxError, ValueError, Image.DecompressionBombError) as exc:
        raise Fault("BAD_IMAGE") from exc


def spool(root: Path, spec: dict, result: dict):
    key = spec["capture_id"]
    if key != result["capture_id"] or not re.fullmatch("[0-9a-f]{32}", key):
        raise Fault("BAD_IMAGE")
    file = root / f"view-{key}.{EXT[spec['format']]}"
    try:
        private(root.parent)
        private(root)
        private(file)
        initial = file.stat()
        if not 0 < initial.st_size == result["bytes"] <= LIMIT or initial.st_nlink != 1:
            raise Fault("BAD_IMAGE")
        with file.open("rb") as stream:
            raw = stream.read(LIMIT + 1)
        if hashlib.sha256(raw).hexdigest() != result["sha256"]:
            raise Fault("BAD_IMAGE")
        try:
            report = validate(
                raw,
                spec["format"],
                (spec["width"], spec["height"]),
                result.get("empty_model", False),
            )
            result.update(report)
            return raw
        finally:
            # Only the acknowledged, exclusive host-created spool object can be reclaimed.
            current = file.stat()
            if (initial.st_ino, initial.st_mtime_ns) == (
                current.st_ino,
                current.st_mtime_ns,
            ) and not file.is_symlink():
                file.unlink()
    except FileNotFoundError as exc:
        raise Fault("BAD_IMAGE") from exc
    except OSError as exc:
        raise Fault("IMAGE_IO") from exc


def keep(root: Path, label: str, key: str, fmt: str, raw: bytes, album: str):
    private(root)
    if (
        not re.fullmatch("[A-Za-z][A-Za-z0-9_-]{0,47}", label)
        or not re.fullmatch("[a-f0-9]{32}", key)
        or album not in {"captures", "reports"}
    ):
        raise Fault("INVALID_ARGUMENT")
    dest = root / album
    try:
        dest.mkdir(exist_ok=True)
        private(dest)
        file = dest / f"{label}-{key}.{EXT[fmt]}"
        with file.open("xb") as stream:
            stream.write(raw)
        private(file)
        return str(file)
    except OSError as exc:
        raise Fault("IMAGE_IO") from exc
