import pytest
from pydantic import ValidationError

from tielsketch_mcp.tools.projects import Candidates, Plan, Project

bound = {"instance_id": "a" * 32, "model_id": "b" * 32, "revision": 1}
session = dict(bound, session_id="c" * 32)


@pytest.mark.parametrize(
    "bad",
    [
        {"paths": ["../1"]},
        {"selection": True, "paths": ["1"]},
        {"region_mm": [[2, 0, 0], [1, 1, 1]]},
        {"limit": 26},
    ],
)
def test_unsafe_query(bad):
    with pytest.raises(ValidationError):
        Candidates(**bound, **bad)


@pytest.mark.parametrize(
    "bad",
    [
        {"action": "restore"},
        {"action": "enroll", "path": "x.skp"},
        {"action": "open_revision"},
        {"action": "recover"},
        {"action": "restore", "number": 1, "backup_id": "d" * 32},
    ],
)
def test_no_path_or_ambiguous_restore(bad):
    with pytest.raises(ValidationError):
        Project(**session, **bad)


def test_precise_edit():
    assert (
        Plan(
            **session,
            operation={"action": "move_entity", "target": "1.2", "offset": [200, 0, 0]},
            fingerprint="a" * 64,
        ).scope
        == "occurrence"
    )
    assert Candidates(**bound, selection=True).limit == 10
