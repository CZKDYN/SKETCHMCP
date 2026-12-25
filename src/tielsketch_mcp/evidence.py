"""Versioned, unit-aware evidence records and portable spreadsheet-safe exports."""

import csv
import hashlib
import json
import math
from pathlib import Path

UNITS = {
    "m": ("mm", 1000),
    "cm": ("mm", 10),
    "in": ("mm", 25.4),
    "ft": ("mm", 304.8),
    "W": ("kW", 0.001),
    "Wp": ("kWp", 0.001),
    "Wac": ("kWac", 0.001),
    "Wh": ("kWh", 0.001),
    "rad": ("deg", 180 / math.pi),
}


def digest(obj):
    return hashlib.sha256(
        json.dumps(obj, sort_keys=True, allow_nan=False).encode()
    ).hexdigest()


def normalized(record):
    raw = record["value"]
    unit, scale = UNITS.get(record["unit"], (record["unit"], 1))
    if isinstance(raw, str):
        unit = record["unit"]
    return dict(
        record,
        normalized=raw if isinstance(raw, str) else raw * scale,
        normalized_unit=unit,
    )


def compare(profile):
    results = []
    for c in profile["claims"]:
        left, right = ([normalized(v) for v in c[k]] for k in ("intended", "observed"))

        def match(a, b, tol=c["tolerance"]):
            x, y = a["normalized"], b["normalized"]
            if a["normalized_unit"] != b["normalized_unit"] or isinstance(
                x, str
            ) != isinstance(y, str):
                return None
            return (
                x == y
                if isinstance(x, str)
                else math.isclose(x, y, rel_tol=0, abs_tol=tol)
            )

        delta = None
        if any(
            match(x, y) is False
            for group in (left, right)
            for x in group
            for y in group
        ):
            status = "SOURCE CONFLICT"
        elif c["scope"] != "compare":
            status = c["scope"].replace("_", " ").upper()
        elif (
            not left
            or not right
            or any(match(a, b) is None for a in left for b in right)
        ):
            status = "UNKNOWN"
        else:
            status = (
                "MATCH"
                if all(match(a, b) for a in left for b in right)
                else "DIFFERENCE"
            )
            if not isinstance(left[0]["normalized"], str):
                delta = right[0]["normalized"] - left[0]["normalized"]
        results.append(
            dict(
                c,
                project=profile["project"],
                intended=left,
                observed=right,
                status=status,
                delta=delta,
                unit=(left or right or [{}])[0].get("normalized_unit"),
                geometry_confidence=[
                    r["confidence"] for r in right if r["kind"] == "native"
                ],
                design_confidence=[r["confidence"] for r in left],
                fingerprint=digest(c),
            )
        )
    return {
        "version": profile["version"],
        "project": profile["project"],
        "revision": profile["revision"],
        "results": results,
    }


def cell(value):
    # JSON literals make the original type and literal quoting reversible.
    encoded = json.dumps(
        value, ensure_ascii=False, separators=(",", ":"), allow_nan=False
    )
    return "'" + encoded if encoded.startswith(("=", "+", "-", "@")) else encoded


def export_rows(folder: Path, name: str, rows: list[dict]):
    if not rows:
        raise ValueError("No evidence")
    fields = sorted(set().union(*(r.keys() for r in rows)))
    json_path = folder / (name + ".json")
    with json_path.open("x", encoding="utf8") as f:
        json.dump(rows, f, ensure_ascii=False, allow_nan=False, indent=1)
    with (folder / (name + ".csv")).open("x", encoding="utf-8-sig", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(fields)
        writer.writerows([cell(r[k]) if k in r else "" for k in fields] for r in rows)
    with (folder / (name + ".csv")).open(encoding="utf-8-sig", newline="") as f:
        decoded = [
            {k: json.loads(v.removeprefix("'")) for k, v in row.items() if v}
            for row in csv.DictReader(f)
        ]
    if decoded != rows or json.loads(json_path.read_bytes()) != rows:
        raise ValueError("Round trip failed")
