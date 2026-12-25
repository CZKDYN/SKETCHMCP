import pytest
from PIL import Image

from tielsketch_mcp.comparison import panel, scaled_length


def test_known_scale():
    assert scaled_length(403.2, 907.2, 1800, rectified=True) == pytest.approx(800)
    for calibration, flat in [(0, True), (1, False), (float("inf"), True)]:
        with pytest.raises(ValueError):
            scaled_length(1, calibration, 100, rectified=flat)


def test_report_preserves_original(tmp_path):
    p = tmp_path / "sample.png"
    Image.new("RGB", (40, 90), "red").save(p)
    original = p.read_bytes()
    dst = tmp_path / "out.png"
    panel(dst, "Review", [("Test", p, "Input")], "native", portrait=True)
    with Image.open(dst) as im:
        assert im.getpixel((250, 240)) == (255, 0, 0)
    with pytest.raises(FileExistsError):
        panel(p, "Review", [("Test", p, "Input")], "native")
    assert original == p.read_bytes()
