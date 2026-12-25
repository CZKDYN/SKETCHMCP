import hashlib
import io

import pytest
from PIL import Image

from tielsketch_mcp.errors import Fault
from tielsketch_mcp.images import keep, spool, validate


def raster(fmt="PNG"):
    b = io.BytesIO()
    Image.new("RGB", (640, 360), "white").save(b, format=fmt)
    return b.getvalue()


@pytest.mark.parametrize("fmt", ["PNG", "JPEG"])
def test_decode(fmt):
    raw = raster(fmt)
    assert validate(raw, fmt, (640, 360))["suspect_blank"]
    assert not validate(raw, fmt, (640, 360), True)["suspect_blank"]
    for data, size in ((raw[:55], (640, 360)), (raw, (640, 400)), (b"", (640, 360))):
        with pytest.raises(Fault, match="BAD_IMAGE"):
            validate(data, fmt, size)


def test_private_round_trip(isolated):
    key = "a" * 32
    raw = raster()
    p = isolated.root / f"view-{key}.png"
    p.write_bytes(raw)
    result = {"capture_id": key, "bytes": len(raw), "sha256": "bad"}
    spec = {"capture_id": key, "width": 640, "height": 360, "format": "PNG"}
    with pytest.raises(Fault, match="BAD_IMAGE"):
        spool(isolated.root, spec, result)
    assert p.exists()
    result["sha256"] = hashlib.sha256(raw).hexdigest()
    assert spool(isolated.root, spec, result) == raw and not p.exists()
    keep(isolated.root, "sample", key, "PNG", raw, "reports")
    for label in ["sample", "../bad", r"C:\folder", "file.png"]:
        with pytest.raises(Fault):
            keep(isolated.root, label, key, "PNG", raw, "reports")


def test_sdk_image_and_strict_inputs():
    import base64

    from pydantic import ValidationError

    from tielsketch_mcp.delivery import block
    from tielsketch_mcp.server import response
    from tielsketch_mcp.tools.visual import Inspection, Viewport

    data = raster()
    doc = response({"bytes": len(data)}, images=[block(data, "PNG")]).model_dump(
        by_alias=True
    )
    assert doc["content"][1]["mimeType"] == "image/png"
    assert base64.b64decode(doc["content"][1]["data"]) == data
    assert "iVBOR" not in doc["content"][0]["text"]
    args = {
        "instance_id": "a" * 32,
        "session_id": "b" * 32,
        "model_id": "c" * 32,
        "revision": 1,
    }
    assert Viewport(**args).resolution == "fast"
    for invalid in (
        {"width": 200},
        {"filename": "../bad"},
        {"target": "entity"},
        {"target": "region", "region_mm": [[1, 2, 3], [0, 0, 0]]},
        {"format": "JPEG", "transparent": True},
        {"views": ["front"] * 3},
        {"preset": "full", "resolution": "presentation"},
    ):
        with pytest.raises(ValidationError):
            Inspection(**args, **invalid)


@pytest.mark.parametrize("n", [2, 3, 4, 6])
def test_sheet_layout(n):
    from tielsketch_mcp.delivery import contact

    raw = contact([(str(i), raster()) for i in range(n)], "a" * 32)
    with Image.open(io.BytesIO(raw)) as im:
        assert im.size == ((1048 if n in (2, 4) else 1560), 438 if n < 4 else 784)


def test_native_loader_matches_integration_host():
    import re
    from pathlib import Path

    root = Path(__file__).parents[2]

    def order(name):
        return (
            re.search(
                r"%w\[(settings [^\]]+)\]", (root / name).read_text(encoding="utf8")
            )
            .group(1)
            .split()
        )

    actual = order("sketchup_extension/tielsketch/main.rb")
    assert actual == order("tests/fixtures/host.rb")
    assert actual.index("verification") < actual.index("visual")
