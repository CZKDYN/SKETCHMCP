"""Conceptual layout in the metric tangent frame of one planar host."""

import math
from collections import Counter
from itertools import pairwise

from shapely import LineString, Polygon, union_all
from shapely.errors import GEOSException

from .audit import cross, dot, plane, sub, tilt, unit
from .errors import Fault
from .evidence import digest
from .tools.actions import Step
from .tools.electrical import Layout

EPS = 1e-5
VERSION = "layout-v1"


def plus(a, b, t=1):
    return [x + t * y for x, y in zip(a, b, strict=True)]


def frame(layout):
    origin = layout.origin_mm
    first, n = plane(layout.host.rings_mm)
    if n[2] < 0:
        n = [-v for v in n]
    u = unit(layout.x_axis)
    if (
        n[2] < 0.5 - 1e-9
        or abs(dot(sub(origin, first), n)) > EPS
        or abs(dot(u, n)) > 1e-9
    ):
        raise ValueError("Unsupported plane or frame")
    v = unit(cross(n, u))
    u = unit(cross(v, n))

    def flatten(pt):
        d = sub(pt, origin)
        return [dot(d, u), dot(d, v)]

    def world(pt, z=0):
        return plus(plus(plus(origin, u, pt[0]), v, pt[1]), n, z)

    rings = [[flatten(pt) for pt in ring] for ring in layout.host.rings_mm]
    poly = Polygon(rings[0], rings[1:])
    if not poly.is_valid or poly.area < 1 or max(map(abs, poly.bounds)) > 1e6:
        raise ValueError("Invalid host")
    azimuth = None
    if layout.north_xy is not None:
        north = unit(layout.north_xy)
        if math.hypot(*n[:2]) > 1e-8:
            azimuth = (
                math.degrees(
                    math.atan2(dot(n[:2], [north[1], -north[0]]), dot(n[:2], north))
                )
                % 360
            )
    info = {
        "origin_mm": origin,
        "x_axis": u,
        "y_axis": v,
        "normal": n,
        "tilt_deg": tilt(n),
        "azimuth_deg": azimuth,
        "north_xy": layout.north_xy,
    }
    return info, poly, world


def footprints(patterns):
    for p in patterns:
        a = math.radians(p.rotation_deg)
        x = [math.cos(a), math.sin(a)]
        y = [-x[1], x[0]]
        for i in range(p.rows):
            for j in range(p.columns):
                base = plus(
                    plus(p.corner_mm, x, j * (p.width_mm + (p.column_gap_mm or 0))),
                    y,
                    i * (p.depth_mm + (p.row_gap_mm or 0)),
                )
                right = plus(base, x, p.width_mm)
                shape = Polygon(
                    [base, right, plus(right, y, p.depth_mm), plus(base, y, p.depth_mm)]
                )
                yield f"{p.id}.{i + 1}.{j + 1}", p, base, x, y, shape


def port_location(entry, port):
    p, base, x, y, _ = entry
    along_y = port.side in ("left", "right")
    extent = p.depth_mm if along_y else p.width_mm
    if port.offset_mm > extent:
        raise ValueError("Port lies beyond side")
    point = plus(base, y if along_y else x, port.offset_mm)
    if port.side == "right":
        point = plus(point, x, p.width_mm)
    if port.side == "top":
        point = plus(point, y, p.depth_mm)
    sign = 1 if port.side in ("right", "top") else -1
    return point, [sign * t for t in (x if along_y else y)]


def fillet(points, radius):
    """Orthogonal centerline. Return tangent arc samples and analytical length."""
    segments = [sub(b, a) for a, b in pairwise(points)]
    length = 0
    for i, s in enumerate(segments):
        size = math.hypot(*s)
        if size < 1 or size + EPS < radius * ((i > 0) + (i < len(segments) - 1)):
            raise ValueError("Insufficient tangent length")
        length += size
    path = [points[0]]

    def add(pt):
        if math.dist(path[-1], pt) > EPS:
            path.append(pt)

    for i, (left, right) in enumerate(pairwise(segments)):
        u, v = unit(left), unit(right)
        if abs(dot(u, v)) > 1e-8:
            raise ValueError("Expected right angle")
        corner = points[i + 1]
        tangent = plus(corner, u, -radius)
        add(tangent)
        center = plus(tangent, v, radius)
        for j in range(1, 9):
            a = j * math.pi / 16
            add(plus(plus(center, v, -radius * math.cos(a)), u, radius * math.sin(a)))
        length += radius * (math.pi / 2 - 2)
    add(points[-1])
    line = LineString(path)
    if not line.is_simple or any(math.dist(a, b) < 0.1 for a, b in pairwise(path)):
        raise ValueError("Degenerate or self crossing route")
    return line, length, radius * (1 - math.cos(math.pi / 32)) if len(points) > 2 else 0


def build(layout):
    info, roof, world = frame(layout)
    issues = []

    def flag(code, *ids):
        if len(issues) < 100:
            issues.append({"code": code, "targets": list(ids)})

    if not layout.host_confirmed:
        flag("HOST_UNCONFIRMED")
    if not layout.obstacles_reviewed:
        flag("OBSTACLES_UNREVIEWED")
    if layout.setback_mm is None:
        flag("MISSING_SETBACK")
    if layout.min_gap_mm is None:
        flag("MISSING_GAP")
    if (
        any(p.kind == "light" for p in layout.patterns)
        and layout.min_light_spacing_mm is None
    ):
        flag("MISSING_LIGHT_SPACING")
    warnings = []
    if layout.north_xy is None:
        warnings.append("UNKNOWN_NORTH")
    elif info["azimuth_deg"] is None:
        warnings.append("FLAT_HOST_NO_ASPECT")
    setback = layout.setback_mm or 0
    exclusions = []
    for e in layout.exclusions:
        poly = Polygon(e.outline_mm)
        if not poly.is_valid or poly.area < 1:
            raise ValueError("Invalid exclusion")
        if not poly.intersects(roof):
            flag("EXCLUSION_OFF_HOST", e.id)
        exclusions.append((e, poly))
    # Mitred guide for drafting. Eligibility uses actual distances to every boundary.
    usable = roof.buffer(-setback, join_style="mitre").difference(
        union_all(
            [
                shape.buffer(e.clearance_mm, join_style="mitre")
                for e, shape in exclusions
            ]
        )
    )
    parts = (
        []
        if usable.is_empty
        else ([usable] if usable.geom_type == "Polygon" else list(usable.geoms))
    )
    outlines = [
        [list(r.coords)[:-1] for r in [q.exterior, *q.interiors]] for q in parts
    ]
    if sum(len(r) for part in outlines for r in part) > 2048:
        raise Fault("LIMIT")

    def clearance(key, shape, pad=0):
        edge = roof.boundary.distance(shape) - pad
        if not roof.covers(shape):
            flag("OUTSIDE_HOST_OR_HOLE", key)
        elif edge + EPS < setback:
            flag("SETBACK", key)
        for e, obstacle in exclusions:
            if (
                shape.intersects(obstacle)
                or shape.distance(obstacle) + EPS < pad + e.clearance_mm
            ):
                flag("EXCLUSION", key, e.id)
        return edge

    items = {}
    records = []
    steps = []
    min_gap = None
    light_pitch = None
    for key, p, base, x, y, shape in footprints(layout.patterns):
        edge = clearance(key, shape)
        for other, (q, _, _, _, b) in items.items():
            d = shape.distance(b)
            min_gap = d if min_gap is None else min(d, min_gap)
            if shape.intersection(b).area > EPS:
                flag("OVERLAP", key, other)
            elif d + EPS < (layout.min_gap_mm or 0):
                flag("GAP", key, other)
            if p.kind == q.kind == "light":
                pitch = shape.centroid.distance(b.centroid)
                light_pitch = pitch if light_pitch is None else min(pitch, light_pitch)
                if pitch + EPS < (layout.min_light_spacing_mm or 0):
                    flag("LIGHT_SPACING", key, other)
        items[key] = (p, base, x, y, shape)
        start = world(base, p.lift_mm)
        axis = plus([v * x[0] for v in info["x_axis"]], info["y_axis"], x[1])
        dims = [p.width_mm, p.depth_mm, p.height_mm]
        records.append(
            {
                "id": key,
                "kind": p.kind,
                "origin_mm": start,
                "dimensions_mm": dims,
                "x_axis": axis,
                "edge_mm": edge,
                "footprint_mm": list(shape.exterior.coords)[:-1],
            }
        )
        steps.append(
            {
                "action": "create_box",
                "name": "Concept " + key,
                "origin": start,
                "x_axis": axis,
                "normal": info["normal"],
                "width": dims[0],
                "depth": dims[1],
                "height": dims[2],
                "expected_mm": dims,
                "attributes": {"layout_id": key, "layout_kind": p.kind},
            }
        )
    ports = {}
    for port in layout.ports:
        if port.item not in items:
            flag("UNKNOWN_ITEM", port.id)
            continue
        try:
            pt, out = port_location(items[port.item], port)
        except ValueError:
            flag("PORT_OUTSIDE_SIDE", port.id)
            continue
        ports[port.id] = (port.item, pt, out)
    runs = []
    routes = []
    used = set()
    for r in layout.routes:
        keys = [r.start_port, r.end_port]
        if any(k not in ports for k in keys):
            flag("UNKNOWN_PORT", r.id)
            continue
        (start, a, u), (end, b, v) = [ports[k] for k in keys]
        if start == end or used.intersection(keys):
            flag("PORT_CONFLICT", r.id)
            continue
        used.update(keys)
        radius = r.diameter_mm / 2
        if r.bend_radius_mm <= radius:
            flag("BEND_RADIUS", r.id)
            continue
        for key, port_id in zip((start, end), keys, strict=True):
            obj = items[key][0]
            port = next(p for p in layout.ports if p.id == port_id)
            span = obj.depth_mm if port.side in ("left", "right") else obj.width_mm
            if min(port.offset_mm, span - port.offset_mm) + EPS < radius:
                flag("PORT_WIDTH", r.id, port.id)
            if (
                not obj.lift_mm + radius
                <= r.elevation_mm
                <= obj.lift_mm + obj.height_mm - radius
            ):
                flag("PORT_ELEVATION", r.id, key)
        raw = [a, *r.via_mm, b]
        try:
            line, length, error = fillet(raw, r.bend_radius_mm)
            if (
                dot(unit(sub(raw[1], a)), u) < 1 - 1e-8
                or dot(unit(sub(raw[-2], b)), v) < 1 - 1e-8
            ):
                flag("PORT_DIRECTION", r.id)
        except ValueError:
            flag("INVALID_BEND_OR_PATH", r.id)
            continue
        pad = radius + error
        edge = clearance(r.id, line, pad + r.clearance_mm)
        for key, (_, _, _, _, objshape) in items.items():
            test = line
            if key in (start, end):
                # Permit the terminal approach only. Re-entry is still prohibited.
                coords = list(line.coords)
                test = (
                    LineString(coords[1:] if key == start else coords[:-1])
                    if len(coords) > 2
                    else None
                )
            if (
                test is not None
                and test.distance(objshape) + EPS < pad + r.clearance_mm
            ):
                flag("ROUTE_ITEM", r.id, key)
        for other, curve, margin in routes:
            if line.distance(curve) + EPS < margin + pad + max(
                r.clearance_mm, other.clearance_mm
            ):
                flag("ROUTE_CONFLICT", r.id, other.id)
        routes.append((r, line, pad))
        pts = [world(pt, r.elevation_mm) for pt in line.coords]
        runs.append(
            {
                "id": r.id,
                "ports": keys,
                "diameter_mm": r.diameter_mm,
                "bends": len(r.via_mm),
                "length_mm": length,
                "drawn_mm": line.length,
                "chord_error_mm": error,
                "points_mm": pts,
                "plane_points_mm": [list(a) for a in line.coords],
                "edge_mm": edge,
            }
        )
        steps.append(
            {
                "action": "create_polyline",
                "name": "Conduit " + r.id,
                "points": pts,
                "attributes": {
                    "layout_id": r.id,
                    "layout_kind": "centerline",
                    "diameter_mm": r.diameter_mm,
                },
            }
        )
    result = {
        "version": VERSION,
        "fingerprint": digest([VERSION, layout.model_dump(exclude_none=True)]),
        "status": "BLOCKED" if issues else "REVIEW",
        "conceptual": True,
        "professional_review_required": True,
        "host_path": layout.host.path,
        "host_rings_mm": [
            [list(a) for a in r.coords][:-1] for r in [roof.exterior, *roof.interiors]
        ],
        "exclusions": [e.model_dump() for e in layout.exclusions],
        "frame": info,
        "host_area_m2": roof.area / 1e6,
        "usable_guide_m2": usable.area / 1e6,
        "usable_rings_mm": outlines,
        "items": records,
        "ports_mm": {k: point for k, (_, point, _) in ports.items()},
        "routes": runs,
        "minimum_gap_mm": min_gap,
        "minimum_light_spacing_mm": light_pitch,
        "issues": issues,
        "issue_limit_reached": len(issues) == 100,
        "warnings": warnings,
        "takeoff": {
            "proposed": dict(Counter(item["kind"] for item in records)),
            "module_area_m2": sum(
                shape.area for p, _, _, _, shape in items.values() if p.kind == "module"
            )
            / 1e6,
            "requested_routes": len(layout.routes),
            "measured_routes": len(runs),
            "centerline_mm": sum(r["length_mm"] for r in runs),
            "bends": sum(r["bends"] for r in runs),
        },
        "assumptions": [
            "Host-relative footprints in mm. Supplied exclusions only.",
            "Flush modules. No global 3D interference, electrical, shading or code certification.",
            "Mitred usable guide. Direct distances govern checks.",
            "Takeoff covers requested bodies and measurable centerlines, without waste, fittings or conductor allowance.",
        ],
    }
    return result, steps


async def electrical(name, params, bridge):
    layout = Layout.model_validate(params.get("layout", params))
    try:
        result, steps = build(layout)
    except (ValueError, GEOSException) as exc:
        raise Fault("INVALID_ARGUMENT") from exc
    if name == "plan_electrical_layout":
        return result
    if params["fingerprint"] != result["fingerprint"]:
        raise Fault("STALE_PLAN")
    if result["issues"]:
        return result
    bound = {k: params[k] for k in ("instance_id", "model_id", "revision")}

    async def read(tool, **kwargs):
        d = await bridge.call(tool, {**bound, **kwargs})
        if d["session_id"] != params["session_id"]:
            raise Fault("STALE_SESSION")
        if any(d[k] != v for k, v in bound.items()):
            raise Fault("STALE_REVISION")
        return d

    parts = layout.host.path.split(".")
    for i, leaf in enumerate(parts):
        info = await read(
            "get_entity_info",
            persistent_id=leaf,
            instance_path=".".join(parts[: i + 1]),
        )
        if info.get("bounds_frame", "model") != "model":
            raise Fault("EDIT_CONTEXT")
        if info["locked"]:
            raise Fault("LOCKED")
        if not info["visible"] or not info["tag_visible"]:
            raise Fault("HIDDEN")
    measurement = await read(
        "measure_geometry", action="get_face_vertices", target=layout.host.path
    )
    loops = measurement["measurements"]["loops_mm"]
    if len(loops) != len(layout.host.rings_mm) or any(
        len(a) != len(b)
        or any(math.dist(p, q) > EPS for p, q in zip(a, b, strict=True))
        for a, b in zip(loops, layout.host.rings_mm, strict=True)
    ):
        raise Fault("STALE_PLAN")
    return dict(
        result,
        **bound,
        session_id=params["session_id"],
        native_verified=True,
        operations=[
            Step.model_validate(step).model_dump(exclude_none=True) for step in steps
        ],
    )
