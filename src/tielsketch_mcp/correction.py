"""Bounded client-side policy for approved, narrowly targeted MCP repairs."""

from dataclasses import dataclass


@dataclass(frozen=True)
class Observation:
    identity: tuple
    revision: int
    checks: list
    image: str
    can_edit: bool
    valid: bool


def correct(request, inspect, apply, plan, *, identity, limit=3):
    """inspect must read native facts, validity, authority and a fresh view.
    apply must enforce the supplied revision and return the committed revision.
    A transport exception escapes without replay. The caller reconciles it.
    """
    if type(limit) is not int or not 0 <= limit <= 10:
        raise ValueError("limit must be 0..10")
    history = []
    previous = None
    revision = None
    for i in range(limit + 1):
        current = inspect(i)
        if (
            current.identity != identity
            or revision is not None
            and current.revision != revision
        ):
            reason = "identity or revision changed"
            break
        rows = current.checks
        history.append(
            {"revision": current.revision, "image": current.image, "checks": rows}
        )
        if (
            not current.valid
            or not rows
            or not current.image
            or any(
                r["status"] not in ("PASS", "FAIL")
                or r.get("expected") is None
                or r.get("evidence") != "GEOMETRICALLY VERIFIED"
                for r in rows
            )
        ):
            reason = "invalid or insufficient evidence"
            break
        failed = [r for r in rows if r["status"] == "FAIL"]
        if not failed:
            reason = "satisfied"
            break
        if not current.can_edit:
            reason = "authorization unavailable"
            break
        pending = {(r.get("path"), r["property"]) for r in failed}
        if previous is not None and not pending < previous:
            reason = "no improvement or new discrepancy"
            break
        if i == limit:
            reason = "iteration limit"
            break
        ops = plan(failed)
        allowed = {
            "move_entity": "position_mm",
            "rotate_entity": "orientation_x",
            "apply_material": "material",
        }
        if (
            not ops
            or len(ops) > len(failed)
            or any(
                not op.get("target")
                or op.get("action") not in allowed
                or (op["target"], allowed[op["action"]]) not in pending
                for op in ops
            )
        ):
            reason = "unsafe or ambiguous repair"
            break
        revision = apply(ops, current.revision)
        if type(revision) is not int or revision <= current.revision:
            raise RuntimeError("Reconcile unconfirmed changes before continuing")
        history[-1]["applied"] = ops
        previous = pending
    return {
        "request": request,
        "limit": limit,
        "history": history,
        "stop": reason,
        "satisfied": reason == "satisfied",
    }
