"""Pure analysis for bounded native pages. Coordinates in world millimetres."""

import math
import re
from itertools import pairwise

EPS = 1e-6


def sub(a, b):
    return [x - y for x, y in zip(a, b, strict=True)]


def dot(a, b):
    return sum(x * y for x, y in zip(a, b, strict=True))


def cross(a, b):
    return [a[i - 2] * b[i - 1] - a[i - 1] * b[i - 2] for i in range(3)]


def unit(v):
    n = math.hypot(*v)
    if n < EPS:
        raise ValueError("degenerate")
    return [x / n for x in v]


def tilt(n):
    return math.degrees(math.acos(min(1, abs(n[2]))))


def measure(axes, dimensions):
    try:
        u, v, w = map(unit, axes)
        handed = dot(cross(u, v), w)
        if max(abs(dot(a, b)) for a, b in ((u, v), (u, w), (v, w))) > 1e-6:
            raise ValueError("skew")
        i = min(range(3), key=dimensions.__getitem__)
        normal = unit(cross(axes[i - 2], axes[i - 1]))
        return {
            "basis": [u, v, w],
            "mirrored": handed < 0,
            "definition_mm": dimensions,
            "placed_mm": [
                x * math.hypot(*a) for x, a in zip(dimensions, axes, strict=True)
            ],
            "thin_axis_tilt_deg": tilt(normal),
            "geometry_confidence": "orthogonal bounds only",
        }
    except ValueError:
        return {
            "geometry_confidence": "skew or degenerate",
            "placed_mm": None,
            "thin_axis_tilt_deg": None,
        }


LABELS = {
    "reference": r"sun[ -]?path|天空|sky dome|skydome|sun study|sky geometry",
    "meter": r"\b(?:meter|metre|kwh meter|metering|wattmeter)\b",
    "inverter": r"inverter|microinverter",
    "pull_box": r"pull[ -]?box",
    "junction_box": r"junction[ -]?box|\bj[ -]?box",
    "disconnect": r"disconnect|isolator",
    "breaker": r"breaker|\bmccb\b",
    "tray": r"cable[ -]?tray",
    "conduit": r"conduit",
    "clamp": r"clamp",
    "rail": r"\brail",
    "rack": r"\brack|racking|mounting structure",
    "panelboard": r"panel[ -]?board|distribution panel|electrical panel",
    "module": r"\b(?:pv|solar)\s*(?:panel|module)|photovoltaic|\bsolar cell\b|\bmodule\b",
    "access": r"walkway|access path|access route",
    "obstruction": r"obstruction|chimney|vent stack|skylight",
    "roof": r"roof|deck",
}


def classify(label, spans):
    name = label.casefold().replace("_", " ")
    kind = next((k for k, pat in LABELS.items() if re.search(pat, name)), "unknown")
    flat = False
    if spans:
        t, a, b = sorted(spans)
        flat = 200 <= a <= 2500 and 300 <= b <= 4000 and 0 < t < a * 0.18 and b / a <= 4
    if kind == "unknown" and (flat or "panel" in name):
        kind = "ambiguous_panel"
    clue = (
        "label and thin placed spans"
        if flat and kind == "module"
        else "label only"
        if kind not in ("unknown", "ambiguous_panel")
        else "ambiguous label or thin geometry"
        if kind == "ambiguous_panel"
        else "insufficient evidence"
    )
    result = {
        "candidate": kind,
        "reason": clue,
        "confidence": "medium" if flat and kind == "module" else "low",
    }
    if kind == "meter":
        bidirectional = bool(
            re.search("bi[ -]?directional|import.*export|export.*import", name)
        )
        generation = bool(re.search(r"generation|\brec\b|production meter", name))
        result["meter_role"] = (
            "ambiguous"
            if bidirectional and generation
            else "import_export"
            if bidirectional
            else "generation"
            if generation
            else "energy_unspecified"
            if "kwh" in name
            else "ambiguous"
        )
        result["unknowns"] = ["connectivity", "approval", "actual exports", "savings"]
    return result


def enrich(row):
    if row.get("kind") != "instance":
        return
    local = row["local"]
    if not local["empty"]:
        row.update(measure(row["axes"], sub(local["max"], local["min"])))
    row.update(classify(row["name"] + " " + row["definition"], row.get("placed_mm")))


def edges(r):
    return pairwise([*r, r[0]])


def plane(rings):
    o = rings[0][0]
    vectors = [cross(sub(a, o), sub(b, o)) for a, b in edges(rings[0])]
    n = unit([sum(axis) for axis in zip(*vectors, strict=True)])
    if any(abs(dot(n, sub(p, o))) > 1e-4 for r in rings for p in r):
        raise ValueError("nonplanar")
    return o, n


def side(x, y):
    return x[0] * y[1] - x[1] * y[0]


def inside(rings, p):
    """Return 0 outside, 1 inside, 2 on a loop. Native loops have valid topology."""
    for i, r in enumerate(rings):
        odd = False
        for a, b in edges(r):
            v = sub(b, a)
            if (
                abs(side(sub(p, a), v)) <= EPS * max(1, math.hypot(*v))
                and dot(sub(p, a), sub(p, b)) <= EPS
            ):
                return 2
            if (a[1] > p[1]) != (b[1] > p[1]) and p[0] < a[0] + v[0] * (
                p[1] - a[1]
            ) / v[1]:
                odd = not odd
        if odd != (i == 0):
            return 0
    return 1


def lerp(a, b, t):
    return [x + (y - x) * t for x, y in zip(a, b, strict=True)]


def project(rings, drop=2):
    return [[[x for i, x in enumerate(p) if i != drop] for p in r] for r in rings]


def cut(a, b, c, d):
    v, w = sub(b, a), sub(d, c)
    den = side(v, w)
    if abs(den) < 1e-10:
        return None
    t = side(sub(c, a), w) / den
    s = side(sub(c, a), v) / den
    return (
        min(1, max(0, t))
        if -1e-10 <= t <= 1 + 1e-10 and -1e-10 <= s <= 1 + 1e-10
        else None
    )


def intersects(o, n, rings, other_o, other_n):
    """All boundary hits on the shared line of two nonparallel planes."""
    values = []
    for r in rings:
        for a, b in edges(r):
            da, db = (dot(sub(p, other_o), other_n) for p in (a, b))
            if abs(da) < EPS:
                values.append(a)
            if da * db < 0:
                values.append(lerp(a, b, da / (da - db)))
    return values


def contact(params):
    host = params["host"]
    tol = params["tolerance_mm"]
    result = {
        "host": host["path"],
        "role": params["role"],
        "tolerance_mm": tol,
        "status": "UNRESOLVED_HOST",
        "method": "bounded face plane intersection and edge clipping v1",
        "fit": "UNKNOWN",
        "solid_interference": "UNVERIFIED",
        "faces": [],
    }
    try:
        h = host["rings_mm"]
        o, n = plane(h)
        if abs(n[2]) < EPS:
            raise ValueError("vertical host")
        if n[2] < 0:
            n = [-x for x in n]
        xy = project(h)
        result.update(
            host_tilt_deg=tilt(n),
            host_normal=n,
            holes=len(h) - 1,
            area_m2=sum(
                (1 if i == 0 else -1) * abs(sum(side(a, b) for a, b in edges(r)))
                for i, r in enumerate(xy)
            )
            / (2 * n[2] * 1e6),
        )
        for f in params["body"]:
            rings = f["rings_mm"]
            base, v = plane(rings)
            drop = max(range(3), key=lambda j: abs(v[j]))
            projected = project(rings, drop)
            points = []
            for ring in rings:
                for a, b in edges(ring):
                    if inside(xy, a[:2]):
                        points.append(a)
                    for outline in xy:
                        for c, d in edges(outline):
                            t = cut(a[:2], b[:2], c, d)
                            if t is not None:
                                points.append(lerp(a, b, t))
            if abs(v[2]) > EPS:
                foot = project(rings)
                for outline in xy:
                    for x, y in outline:
                        if inside(foot, [x, y]):
                            points.append(
                                [
                                    x,
                                    y,
                                    base[2] - dot(v[:2], sub([x, y], base[:2])) / v[2],
                                ]
                            )
            axis = cross(n, v)
            parallel = math.hypot(*axis) < 1e-9
            crossing = False
            if not parallel:
                line = intersects(o, n, h, base, v) + intersects(base, v, rings, o, n)
                # A point or shared edge can touch without an interior crossing.
                for hit in line:
                    if inside(xy, hit[:2]) and inside(
                        projected, [x for i, x in enumerate(hit) if i != drop]
                    ):
                        points.append(hit)
                line.sort(key=lambda p: dot(axis, p))
                for a, b in pairwise(line):
                    if math.dist(a, b) < EPS:
                        continue
                    p = lerp(a, b, 0.5)
                    if (
                        inside(xy, p[:2])
                        == inside(projected, [x for i, x in enumerate(p) if i != drop])
                        == 1
                    ):
                        crossing = True
                        points.append(p)
                        break

            def distance(p, origin=o, normal=n):
                return dot(sub(p, origin), normal)

            item = {
                "path": f["path"],
                "tilt_deg": tilt(v),
                "parallel": parallel,
                "crossing": crossing,
                "overlap": bool(points),
            }
            if points:
                lo, hi, near = (
                    min(points, key=distance),
                    max(points, key=distance),
                    min(points, key=lambda p: abs(distance(p))),
                )
                item.update(
                    min_vertical_mm=distance(lo) / n[2],
                    max_vertical_mm=distance(hi) / n[2],
                    nearest_mm=abs(distance(near) / n[2]),
                    coplanar=parallel and abs(distance(near)) <= EPS,
                    grazing=not (parallel or crossing) and abs(distance(near)) <= EPS,
                    samples=[
                        {
                            "xyz_mm": p,
                            "vertical_mm": distance(p) / n[2],
                            "normal_mm": distance(p),
                        }
                        for p in (lo, hi, near)
                    ],
                )
            result["faces"].append(item)
    except ValueError:
        result["warning"] = "Unreliable plane, verify world rings and host role"
        return result
    faces = [f for f in result["faces"] if f["overlap"]]
    if faces and params["confirmed_host"]:
        near = min(f["nearest_mm"] for f in faces)
        if any(f["crossing"] for f in faces):
            result["status"] = "CROSSING"
        elif near <= EPS and params["intended"]:
            result["status"] = "INTENDED_CONTACT"
        elif near <= tol:
            result["status"] = "NEAR_CONTACT"
        else:
            result["status"] = "NO_CROSSING_FOUND"
    return result
