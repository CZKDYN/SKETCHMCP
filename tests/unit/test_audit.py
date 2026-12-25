import json
import sqlite3

import pytest
from pydantic import ValidationError

from tielsketch_mcp.audit import classify, contact, measure
from tielsketch_mcp.evidence import compare, export_rows
from tielsketch_mcp.inventory import Pages, inventory
from tielsketch_mcp.tools.audit import Contact, Profile, Scan


def rectangle(a, b, c, d, z=0):
    return [[a, b, z], [c, b, z], [c, d, z], [a, d, z]]


def screen(body, outline=None, holes=(), **params):
    obj = Contact(
        host={
            "path": "1.2",
            "rings_mm": [outline or rectangle(0, 0, 100, 100), *holes],
        },
        body=[{"path": "2.3", "rings_mm": [body]}],
        **{"confirmed_host": True, **params},
    )
    return contact(obj.model_dump())


@pytest.mark.parametrize(
    "z,expected",
    [
        (0, "NEAR_CONTACT"),
        (0.999, "NEAR_CONTACT"),
        (1.01, "NO_CROSSING_FOUND"),
        (-4, "NO_CROSSING_FOUND"),
    ],
)
def test_separation(z, expected):
    r = screen(rectangle(10, 10, 20, 20, z))
    assert r["status"] == expected
    assert r["faces"][0]["min_vertical_mm"] == pytest.approx(z)
    assert r["fit"] == "UNKNOWN"


def test_domains():
    hole = rectangle(10, 10, 30, 30)
    assert (
        screen(rectangle(12, 12, 25, 25), holes=[hole])["status"] == "UNRESOLVED_HOST"
    )
    outline = [
        [0, 0, 0],
        [100, 0, 0],
        [100, 10, 0],
        [10, 10, 0],
        [10, 100, 0],
        [0, 100, 0],
    ]
    assert screen(rectangle(20, 20, 50, 50), outline)["status"] == "UNRESOLVED_HOST"
    assert (
        screen(rectangle(1, 1, 5, 5), confirmed_host=False)["status"]
        == "UNRESOLVED_HOST"
    )
    assert screen(rectangle(1, 1, 5, 5), intended=True)["status"] == "INTENDED_CONTACT"
    assert screen(rectangle(-1, -1, 101, 101))["faces"][0]["coplanar"]
    assert screen(rectangle(100, 10, 110, 20))["status"] == "NEAR_CONTACT"


def test_vertical_crossing_and_hole():
    face = [[20, 12, -1], [20, 24, -1], [20, 24, 1], [20, 12, 1]]
    assert screen(face)["status"] == "CROSSING"
    assert (
        screen(face, holes=[rectangle(10, 10, 30, 30)])["status"] == "UNRESOLVED_HOST"
    )
    assert screen(face, outline=face)["status"] == "UNRESOLVED_HOST"


def test_transform():
    a = measure([[0, -2, 0], [-3, 0, 0], [0, 0, 4]], [10, 20, 30])
    assert a["mirrored"] and a["placed_mm"] == [20, 60, 120]
    for axis in [[1, 1, 0], [0, 0, 0]]:
        assert measure([[1, 0, 0], axis, [0, 0, 1]], [10, 20, 30])["placed_mm"] is None


@pytest.mark.parametrize(
    "name,role",
    [
        ("kWh meter", "energy_unspecified"),
        ("import/export meter", "import_export"),
        ("REC meter", "generation"),
        ("Meter", "ambiguous"),
        ("Generation bidirectional meter", "ambiguous"),
    ],
)
def test_meter_role(name, role):
    info = classify(name, None)
    assert info["meter_role"] == role and "connectivity" in info["unknowns"]


def test_equipment_and_exclusions():
    def item(k):
        return {
            "kind": "instance",
            "candidate": "meter",
            "path": k,
            "definition_id": "42",
            "origin_mm": [0, 0, 0],
            "bounds": {"empty": True},
            "reason": "label",
        }

    rows = [item(k) for k in ["1", "1.2", "2", "3"]]
    report, out = inventory(rows, "b" * 64, {"3": "isolated"})
    assert report["candidates"] == {"meter": 2}
    assert len({r["key"] for r in out}) == 4
    assert out[1]["role"] == "subpart" and out[2]["duplicate_warning"]
    with pytest.raises(ValueError):
        inventory(rows, "a" * 64, {"4": "unbound"})


def test_restart_and_invalidation(tmp_path):
    f = tmp_path / "fixture"
    f.write_bytes(b"abc")
    page = {
        "traversal": 1,
        "visited": 2,
        "complete": False,
        "limited": False,
        "counts": {},
        "skipped": [],
        "stored": 1,
        "units": {},
        "active_scene": None,
        "items": [{"kind": "instance", "path": "1.3"}],
        "cursor": "abc",
    }
    db = Pages(tmp_path, f, {})
    db.add(page)
    first = db.key
    db.close()
    db = Pages(tmp_path, f, {})
    db.add(dict(page, cursor="new"))
    with pytest.raises(sqlite3.IntegrityError):
        db.add(page)
    db.add(
        dict(
            page,
            items=[{"kind": "instance", "path": "2.3"}],
            complete=True,
            cursor=None,
        )
    )
    assert len(db.read()[1]) == 2
    f.write_bytes(b"xyz")
    with pytest.raises(ValueError):
        db.read()
    db.close()
    db = Pages(tmp_path, f, {})
    assert db.key != first
    db.close()


def test_comparison(tmp_path):
    def obs(v, u):
        return {
            "source": "test",
            "revision": "1",
            "locator": "table",
            "kind": "manual",
            "value": v,
            "unit": u,
        }

    profile = Profile(
        project="one",
        revision="a",
        claims=[
            {"field": "span", "intended": [obs(1, "m")], "observed": [obs(1000, "mm")]},
            {"field": "unit", "intended": [obs(1, "kW")], "observed": [obs(1, "kWp")]},
        ],
    )
    first = compare(profile.model_dump())
    assert [r["status"] for r in first["results"]] == ["MATCH", "UNKNOWN"]
    profile.claims[0].intended.append(
        profile.claims[0].intended[0].model_copy(update={"value": 2.0})
    )
    second = compare(profile.model_dump())
    assert second["results"][0]["status"] == "SOURCE CONFLICT"
    assert first["results"][1] == second["results"][1]
    assert first["results"][0]["fingerprint"] != second["results"][0]["fingerprint"]
    export_rows(
        tmp_path,
        "records",
        [{"label": "=SUM(1,2)", "delta": -2, "note": "\n@Ω", "raw": first}],
    )
    assert (
        json.loads((tmp_path / "records.json").read_text(encoding="utf8"))[0]["raw"]
        == first
    )


@pytest.mark.parametrize(
    "params",
    [
        {"cursor": "a" * 32},
        {"action": "next"},
        {"limit": 101},
        {"selection": True, "branch": "1"},
        {"region_mm": [[1, 1, 1], [0, 0, 0]]},
        {"path": "file"},
    ],
)
def test_scope(params):
    with pytest.raises(ValidationError):
        Scan(
            instance_id="1" * 32,
            model_id="2" * 32,
            session_id="3" * 32,
            revision=0,
            **params,
        )


def test_multi_host_screen():
    from tielsketch_mcp.inventory import screen_hosts

    def face(path, z):
        return {"path": path, "rings_mm": [rectangle(0, 0, 10, 10, z)]}

    hosts = [face("1", 0), face("2", 10)]
    body = [face(f"3.{i}", 0) for i in range(1, 34)] + [face("4.3", 10)]
    roles = {"3": "module", "4": "hardware"}
    results = list(screen_hosts(hosts, body, roles, confirmed=["1"]))
    assert [r["offset"] for r in results] == [0, 32, 0] * 2
    assert results[0]["status"] == "NEAR_CONTACT"
    assert (
        results[2]["role"] == "hardware" and results[2]["status"] == "NO_CROSSING_FOUND"
    )
    assert results[-1]["status"] == "UNRESOLVED_HOST"
    for bad in [body[:-1], body + body, body + hosts, body + [face("5.1", 0)]]:
        with pytest.raises(ValueError):
            list(screen_hosts(hosts, bad, roles))


def test_grazing_and_bad_face():
    f = screen([[10, 10, 0], [10, 20, 0], [10, 20, 10], [10, 10, 10]])
    assert f["faces"][0]["grazing"] and f["status"] == "NEAR_CONTACT"
    f = screen([[10, 10, 0], [10, 20, 0], [20, 20, 1], [20, 10, 0]])
    assert f["status"] == "UNRESOLVED_HOST" and f["warning"]


def test_server_pure_operations():
    import asyncio

    from tielsketch_mcp.server import TielSketchServer

    server = TielSketchServer()

    def call(name, **args):
        r = asyncio.run(server.call_tool(name, args))
        return json.loads(r.content[0].text)

    assert call("audit_model", limit=1)["error"]["code"] == "INVALID_ARGUMENT"
    f = {"path": "2", "rings_mm": [rectangle(0, 0, 10, 10)]}
    assert (
        call("analyze_contact", host=f, body=[dict(f, path="3")])["data"]["fit"]
        == "UNKNOWN"
    )
    c = {
        "source": "a" * 128,
        "revision": "b" * 128,
        "locator": "table",
        "kind": "manual",
        "value": "c" * 128,
        "unit": "text",
    }
    p = {
        "project": "B",
        "revision": "1",
        "claims": [{"field": "label", "intended": [c], "observed": [c]}],
    }
    assert call("compare_evidence", **p)["data"]["results"][0]["status"] == "MATCH"
    p["claims"] = [
        {"field": str(i), "intended": [c] * 8, "observed": [c] * 8} for i in range(32)
    ]
    assert call("compare_evidence", **p)["error"]["code"] == "TOO_LARGE"


def test_reject_changed_prefix(tmp_path):
    source = tmp_path / "model"
    source.write_bytes(b"data")
    page = {
        "traversal": 1,
        "visited": 3,
        "complete": True,
        "limited": False,
        "counts": {},
        "skipped": [],
        "stored": 0,
        "units": {},
        "active_scene": None,
        "items": [],
    }
    db = Pages(tmp_path, source, {})
    db.add(page)
    db.close()
    db = Pages(tmp_path, source, {})
    with pytest.raises(ValueError, match="Unstable"):
        db.add(dict(page, visited=4))
    db.close()


def test_discovery_and_published_schemas():
    import asyncio
    from pathlib import Path

    from tielsketch_mcp.server import TielSketchServer
    from tielsketch_mcp.tools.audit import AUDIT

    root = Path(__file__).resolve().parents[2]
    published = json.loads((root / "docs/audit-schemas.json").read_bytes())
    live = {tool.name: tool for tool in asyncio.run(TielSketchServer().list_tools())}
    assert published == {n: live[n].input_schema for n in AUDIT}
    for name in AUDIT:
        hints = live[name].annotations
        assert hints.read_only_hint and not hints.destructive_hint
        assert hints.idempotent_hint == (name != "audit_model")
