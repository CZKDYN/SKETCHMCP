import json
import math
import subprocess
from pathlib import Path

import pytest


@pytest.mark.parametrize("case", ["protection", "camera", "workspace"])
def test_native_contract(case, ruby, isolated):
    subprocess.run(
        [ruby, str(Path(__file__).parents[1] / "fixtures" / f"{case}.rb")],
        check=True,
        timeout=12,
    )


def test_geometry_units(ruby):
    path = Path(__file__).parents[1] / "fixtures" / "precision.rb"
    values = json.loads(subprocess.check_output([ruby, str(path)]))
    assert values == pytest.approx(
        [1, 1, 1, 1, 1, math.pi / 2, math.pi, math.tau, 3, 3, -1, 1.5],
        abs=1e-12,
    )
