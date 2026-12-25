"""Private audit store. Only the local caller supplies storage and source paths."""

import hashlib
import json
import sqlite3
from collections import Counter, defaultdict
from pathlib import Path

from . import VERSION
from .evidence import digest, export_rows

MEASUREMENT = "world-mm-v1"
TRAVERSAL = 1


def fingerprint(path):
    with Path(path).open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


class Pages:
    """One transaction per received page. Replay read-only prefixes after reconnect."""

    def __init__(self, folder, source, scope, build=VERSION):
        self.source = Path(source)
        self.sha = fingerprint(self.source)
        self.key = digest([self.sha, scope, build, MEASUREMENT, TRAVERSAL])
        self.db = sqlite3.connect(Path(folder) / (self.key + ".sqlite"))
        self.db.executescript("""
        CREATE TABLE IF NOT EXISTS records(k TEXT PRIMARY KEY, payload TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS pages(seq INTEGER PRIMARY KEY, checksum TEXT NOT NULL, summary TEXT NOT NULL);
        """)
        self.seq = 0

    def verify(self):
        if fingerprint(self.source) != self.sha:
            raise ValueError("Source changed, invalidate scan")

    def add(self, page):
        if page["traversal"] != TRAVERSAL:
            raise ValueError("Traversal changed")
        summary = {
            k: page[k]
            for k in (
                "complete",
                "limited",
                "visited",
                "counts",
                "skipped",
                "stored",
                "units",
                "active_scene",
            )
        }
        summary["more"] = bool(page.get("cursor"))
        checksum = digest([summary, page["items"]])
        with self.db:
            previous = self.db.execute(
                "SELECT checksum FROM pages WHERE seq=?", (self.seq,)
            ).fetchone()
            if previous:
                if checksum != previous[0]:
                    raise ValueError("Unstable prefix, use a fresh scan")
            else:
                for r in page["items"]:
                    key = r["id"] if r["kind"] == "definition" else r["path"]
                    if not key:
                        raise ValueError("Missing stable identifier")
                    self.db.execute(
                        "INSERT INTO records VALUES(?,?)",
                        (r["kind"] + ":" + key, json.dumps(r, ensure_ascii=False)),
                    )
                self.db.execute(
                    "INSERT INTO pages VALUES(?,?,?)",
                    (self.seq, checksum, json.dumps(summary)),
                )
        self.seq += 1

    def read(self):
        self.verify()
        latest = self.db.execute(
            "SELECT seq,summary FROM pages ORDER BY seq DESC LIMIT 1"
        ).fetchone()
        if not latest or latest[0] + 1 != self.seq:
            raise ValueError("Unverified checkpoint")
        return json.loads(latest[1]), [
            json.loads(r[0])
            for r in self.db.execute("SELECT payload FROM records ORDER BY rowid")
        ]

    def close(self):
        self.db.close()


def union(boxes):
    boxes = [b for b in boxes if b and not b["empty"]]
    if not boxes:
        return None
    return {
        k: [fn(v) for v in zip(*(b[k] for b in boxes), strict=True)]
        for k, fn in (("min", min), ("max", max))
    }


def inventory(rows, sha, exclusions=None, full=False):
    """Classify candidate occurrences without conflating a repeated leaf or wrapper."""
    instances = {r["path"]: r.copy() for r in rows if r["kind"] == "instance"}
    refs = Counter(r["definition_id"] for r in instances.values())
    missing = (
        [d for d in rows if d["kind"] == "definition" and d["id"] not in refs]
        if full
        else []
    )
    exclusions = dict(exclusions or {})
    if set(exclusions) - instances.keys():
        raise ValueError("Unresolved exclusion path")
    duplicates = defaultdict(list)
    children = defaultdict(list)
    for p, r in instances.items():
        children[p.rpartition(".")[0]].append(p)
        r["uses_in_scope"] = refs[r["definition_id"]]
        r["key"] = digest([sha, p, MEASUREMENT])
        r["source_sha256"] = sha
        r["measurement"] = MEASUREMENT
        if r["candidate"] == "reference":
            exclusions.setdefault(p, "reference label, check independently")
        duplicates[
            (r["definition_id"], tuple(round(x, 3) for x in r["origin_mm"]))
        ].append(p)
    boxes = []
    ledger = []
    for p, r in instances.items():
        parts = p.split(".")
        ancestors = [".".join(parts[:i]) for i in range(1, len(parts))]
        r["parent"] = p.rpartition(".")[0] or None
        reason = next((exclusions[k] for k in [*ancestors, p] if k in exclusions), None)
        same = [
            a
            for a in ancestors
            if a in instances and instances[a]["candidate"] == r["candidate"]
        ]
        if reason:
            role = "excluded"
            ledger.append({"path": p, "reason": reason})
        elif same and r["candidate"] == "meter":
            role = "subpart"
        elif (
            any(instances[c]["candidate"] == r["candidate"] for c in children[p])
            and r["candidate"] != "meter"
        ):
            role = "wrapper"
        elif r["candidate"] in ("unknown", "ambiguous_panel"):
            role = "unresolved"
        else:
            role = "candidate"
        r["role"] = role
        if not reason and not children[p]:
            boxes.append(r["bounds"])
        if refs[r["definition_id"]] > 1:
            r["reason"] += "; repeated definition"
        r["duplicate_warning"] = (
            len(
                duplicates[
                    (r["definition_id"], tuple(round(x, 3) for x in r["origin_mm"]))
                ]
            )
            > 1
        )
    summary = {
        "source_sha256": sha,
        "measurement": MEASUREMENT,
        "excluded": ledger,
        "instance_bounds_mm": union(r["bounds"] for r in instances.values()),
        "building_candidate_bounds_mm": union(boxes),
        "bounds_scope": "Retained leaf occurrence boxes only. Loose and wrapper-owned raw geometry omitted. Review isolated assets.",
        "unplaced": missing,
        "reachable": len(refs),
        "candidates": dict(
            Counter(
                r["candidate"] for r in instances.values() if r["role"] == "candidate"
            )
        ),
    }
    return summary, list(instances.values())


def export_inventory(folder, rows, sha, exclusions=None, full=False):
    summary, items = inventory(rows, sha, exclusions, full)
    if items:
        export_rows(folder, "inventory", items)
    with (folder / "summary.json").open("x", encoding="utf8") as f:
        json.dump(summary, f, ensure_ascii=False, indent=1)
    return summary


def screen_hosts(hosts, faces, roles, confirmed=(), tolerance_mm=1.0):
    """Offline only. Group exact native face paths under explicit equipment paths.

    Return one bounded result per batch and host. No nearest-host assignment.
    Roles are supplied by the reviewer. Ambiguous hosts retain their raw samples.
    """
    from .audit import contact
    from .tools.audit import Contact

    if not hosts or not faces or not roles:
        raise ValueError("Missing evidence")
    host_ids = {h["path"] for h in hosts}
    if len(host_ids) != len(hosts) or set(confirmed) - host_ids:
        raise ValueError("Ambiguous host binding")
    seen = set()
    by_path = defaultdict(list)
    for f in faces:
        key = f["path"]
        if key in seen or key in host_ids:
            raise ValueError("Duplicate body face or host")
        seen.add(key)
        parts = key.split(".")
        owner = next(
            (
                ".".join(parts[:i])
                for i in range(len(parts) - 1, 0, -1)
                if ".".join(parts[:i]) in roles
            ),
            None,
        )
        if not owner:
            raise ValueError("Unassigned equipment face")
        by_path[owner].append({"path": key, "rings_mm": f["rings_mm"]})
    if by_path.keys() != roles.keys():
        raise ValueError("Missing equipment faces")
    for host in hosts:
        h = {"path": host["path"], "rings_mm": host["rings_mm"]}
        for owner, group in by_path.items():
            offset = 0
            while offset < len(group):
                batch = []
                count = 0
                for face in group[offset : offset + 32]:
                    size = sum(map(len, face["rings_mm"]))
                    if count + size > 512:
                        break
                    count += size
                    batch.append(face)
                if not batch:
                    raise ValueError("Unsupported face budget")
                spec = Contact(
                    host=h,
                    body=batch,
                    role=roles[owner],
                    confirmed_host=h["path"] in confirmed,
                    tolerance_mm=tolerance_mm,
                )
                yield dict(
                    contact(spec.model_dump()),
                    occurrence=owner,
                    offset=offset,
                    supplied_faces=len(group),
                )
                offset += len(batch)
