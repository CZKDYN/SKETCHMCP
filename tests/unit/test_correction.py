import pytest

from tielsketch_mcp.correction import Observation, correct


def run(states, *, op="move_entity", limit=3, **change):
    writes = []

    def read(i):
        row = {
            "property": "position_mm",
            "path": "1",
            "expected": [1, 2, 3],
            "status": states[i],
            "evidence": "GEOMETRICALLY VERIFIED",
        }
        return Observation(
            **(
                {
                    "checks": [row],
                    "identity": (1,),
                    "revision": i,
                    "can_edit": True,
                    "valid": True,
                    "image": "test.png",
                }
                | change
            )
        )

    def send(ops, rev):
        writes.append(ops)
        return rev + 1

    r = correct(
        "check",
        read,
        send,
        lambda rows: [{"action": op, "target": "1"}],
        identity=(1,),
        limit=limit,
    )
    return r["stop"], len(writes)


def test_correct():
    assert run(["FAIL", "PASS"]) == ("satisfied", 1)
    assert run(["PASS"]) == ("satisfied", 0)
    assert run(["FAIL", "FAIL"])[1] == 1
    with pytest.raises(ValueError):
        run([], limit=11)


@pytest.mark.parametrize(
    "kw",
    [
        {"limit": 0},
        {"op": "erase_entity"},
        {"identity": (2,)},
        {"can_edit": False},
        {"valid": False},
        {"image": ""},
        {"op": "apply_material"},
    ],
)
def test_no_write(kw):
    assert run(["FAIL"], **kw)[1] == 0
    assert run(["UNVERIFIED"])[1] == 0
