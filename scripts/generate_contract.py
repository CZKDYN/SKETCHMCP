"""Run after changing the action table. Check the generated artifacts into Git."""

import json
from pathlib import Path

from tielsketch_mcp.tools.actions import ACTIONS, MODELING

ROOT = Path(__file__).resolve().parents[1]
if __name__ == "__main__":
    for path, data in [
        ("sketchup_extension/tielsketch/contract.json", ACTIONS),
        (
            "docs/modeling-schemas.json",
            {k: t.model_json_schema() for k, (t, _) in MODELING.items()},
        ),
    ]:
        (ROOT / path).write_text(
            json.dumps(data, indent=2) + "\n", encoding="utf8", newline="\n"
        )
