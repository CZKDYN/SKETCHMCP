"""Offline synthetic or private plan report. Never connects to SketchUp."""

import argparse
import json
from pathlib import Path
from xml.etree import ElementTree as ET

from tielsketch_mcp.electrical import build
from tielsketch_mcp.evidence import export_rows
from tielsketch_mcp.tools.electrical import Layout

INK = "#16314a"
COLORS = {"module": "#245ca1", "light": "#ffce52", "equipment": "#108475"}


def diagram(d: dict) -> ET.ElementTree:
    svg = ET.Element(
        "svg",
        xmlns="http://www.w3.org/2000/svg",
        viewBox="0 0 1200 900",
        width="1200",
        height="900",
    )
    ET.SubElement(
        svg, "title"
    ).text = "Plane-relative conceptual layout. Professional review required."

    def box(x, y, w, h, color):
        ET.SubElement(
            svg, "rect", x=str(x), y=str(y), width=str(w), height=str(h), fill=color
        )

    def label(x, y, value, size=17, color=INK, weight="normal", anchor="start"):
        ET.SubElement(
            svg,
            "text",
            x=str(x),
            y=str(y),
            fill=color,
            style=f"font:{weight} {size}px Arial,sans-serif;text-anchor:{anchor}",
        ).text = value

    box(0, 0, 1200, 900, "#ffffff")
    box(0, 0, 1200, 100, INK)
    label(48, 40, "TIELSKETCH    /    ELECTRICAL + PV", 16, "#9deadd", "bold")
    label(48, 78, "Concept layout", 32, "white", "bold")
    label(
        1152,
        43,
        d["status"],
        24,
        "#ffc58f" if d["issues"] else "#9deadd",
        "bold",
        "end",
    )
    label(1152, 75, "Professional review required", 18, "white", "normal", "end")
    counts = d["takeoff"]["proposed"]
    stats = [
        ("HOST", f"{d['host_area_m2']:,.2f} m²"),
        ("MITRED GUIDE", f"{d['usable_guide_m2']:,.2f} m²"),
        ("TILT", f"{d['frame']['tilt_deg']:.2f}°"),
        ("RUN LENGTH", f"{d['takeoff']['centerline_mm'] / 1000:,.3f} m"),
    ]
    for i, (name, value) in enumerate(stats):
        label(48 + i * 280, 136, name, 14, "#45627a", "bold")
        label(48 + i * 280, 166, value, 24, INK, "bold")
    host = d["host_rings_mm"]
    outlines = [x["outline_mm"] for x in d["exclusions"]]
    bodies = [x["footprint_mm"] for x in d["items"]]
    runs = [x["plane_points_mm"] for x in d["routes"]]
    xx, yy = zip(
        *(p for ring in host + outlines + bodies + runs for p in ring), strict=True
    )
    scale = min(1090 / (max(xx) - min(xx)), 560 / (max(yy) - min(yy)))

    def point(p):
        return 600 + scale * (p[0] - (max_x + min_x) / 2), 473 - scale * (
            p[1] - (max_y + min_y) / 2
        )

    min_x, max_x, min_y, max_y = min(xx), max(xx), min(yy), max(yy)

    def draw(rings, fill, stroke, width=1, closed=True):
        paths = [
            "M"
            + " L".join("{:.3f} {:.3f}".format(*point(p)) for p in r)
            + (" Z" if closed else "")
            for r in rings
        ]
        ET.SubElement(
            svg,
            "path",
            d=" ".join(paths),
            fill=fill,
            stroke=stroke,
            style=f"fill-rule:evenodd;stroke-width:{width};stroke-linejoin:round",
        )

    draw(host, "#e2e8ef", INK, 2)
    for rings in d["usable_rings_mm"]:
        draw(rings, "#effaf4", "#64a28c")
    for outline in outlines:
        draw([outline], "#f7b3a6", "#ab4535")
    for i, item in enumerate(d["items"], 1):
        r = item["footprint_mm"]
        draw([r], COLORS[item["kind"]], INK)
        if min(item["dimensions_mm"][:2]) * scale > 30:
            x, y = point([(a + b) / 2 for a, b in zip(r[0], r[2], strict=True)])
            label(
                x,
                y + 5,
                str(i),
                14,
                INK if item["kind"] == "light" else "white",
                "bold",
                "middle",
            )
    for curve in runs:
        draw([curve], "none", "#c75a00", 4, False)
        for p in (curve[0], curve[-1]):
            x, y = point(p)
            ET.SubElement(
                svg, "circle", cx=str(x), cy=str(y), r="5", fill="white", stroke=INK
            )
    for i, (title, color) in enumerate(
        [
            *((f"{k.title()} × {counts.get(k, 0)}", v) for k, v in COLORS.items()),
            ("Exclusion", "#f7b3a6"),
            ("Centerline", "#c75a00"),
        ]
    ):
        box(48 + 225 * i, 792, 16, 16, color)
        label(74 + 225 * i, 806, title)
    box(0, 835, 1200, 65, "#edf2f7")
    label(
        48,
        874,
        "Host plane   /   +X right, +Y up   /   Numbers refer to items.csv   /   See review.json for constraints and warnings.",
        17,
    )
    return ET.ElementTree(svg)


def write_report(source: Path, folder: Path) -> None:
    with source.open("rb") as f:
        raw = f.read(160001)
    if len(raw) > 160000:
        raise ValueError("Layout exceeds size limit")
    layout = Layout.model_validate_json(raw)
    result, _ = build(layout)
    result["input"] = layout.model_dump(exclude_none=True)
    payload = json.dumps(result, indent=2, allow_nan=False)
    data = json.loads(payload)
    folder.mkdir(parents=True)
    (folder / "review.json").write_text(payload, encoding="utf8")
    for name in ("items", "routes"):
        if data[name]:
            export_rows(
                folder,
                name,
                [
                    {"number": i, "status": data["status"], **row}
                    for i, row in enumerate(data[name], 1)
                ],
            )
    diagram(data).write(folder / "layout.svg", encoding="utf-8", xml_declaration=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("new_folder", type=Path)
    args = parser.parse_args()
    write_report(args.source, args.new_folder)
