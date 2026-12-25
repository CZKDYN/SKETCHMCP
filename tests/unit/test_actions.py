import json
from pathlib import Path

import pytest
from pydantic import ValidationError

from tielsketch_mcp.tools.actions import ACTIONS, BATCH, MODELING, Step

ROOT = Path(__file__).parents[2]


def test_action_contract():
    assert (
        json.loads((ROOT / "sketchup_extension/tielsketch/contract.json").read_text())
        == ACTIONS
    )
    assert len(ACTIONS) == 81 and len(MODELING) == 11
    assert len([s for s in ACTIONS.values() if s["tool"] == "create_geometry"]) == 18
    assert "delete_entity" not in BATCH
    assert json.loads((ROOT / "docs/modeling-schemas.json").read_text()) == {
        name: model.model_json_schema() for name, (model, _) in MODELING.items()
    }


@pytest.mark.parametrize(
    "args",
    [
        {"action": "create_box", "width": -1, "height": 2, "depth": 3},
        {"action": "create_box", "width": 1, "depth": 2},
        {"action": "create_circle", "diameter": 1, "radius": 2},
        {"action": "create_sphere", "radius": 1, "segments": 200},
        {"action": "create_point", "normal": [0, 0, 0]},
        {"action": "create_point", "origin": [0, 0, float("inf")]},
        {"action": "create_point", "color": "#FFFFFF"},
        {"action": "create_face", "points": [[0, 0, 1]] * 3},
        {"action": "scale_entity", "target": "1", "factors": [1, 0, 1]},
        {
            "action": "move_entity",
            "target": "1",
            "offset": [1, 2, 3],
            "position": [0, 0, 0],
        },
        {"action": "create_material", "name": "Blue", "color": [1, 1, 256]},
        {"action": "assign_tag", "target": "1", "tag": ""},
        {"action": "delete_entity", "target": "1"},
        {"action": "evaluate", "code": ""},
    ],
)
def test_invalid(args):
    with pytest.raises(ValidationError):
        Step.model_validate(args)


def test_typed_batch():
    data = {
        k: "a" * 32 for k in ("instance_id", "model_id", "session_id", "operation_id")
    }
    step = {
        "action": "create_box",
        "width": 10,
        "height": 30,
        "depth": 20,
        "alias": "sample",
    }
    model = MODELING["execute_modeling_batch"][0]
    assert model(**data, revision=0, operations=[step]).operations[0].width == 10
    for ops in ([], [step] * 101):
        with pytest.raises(ValidationError):
            model(**data, revision=0, operations=ops)
