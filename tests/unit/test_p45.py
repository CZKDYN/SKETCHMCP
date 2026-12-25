"""Regression cases exercised through the release workspace implementation."""

import subprocess
from pathlib import Path

import pytest


@pytest.mark.parametrize(
    "case", ["report", "checkpoint", "source", "branch", "preview"]
)
def test_workspace_boundary(case, isolated, ruby):
    script = Path(__file__).parents[1] / "fixtures/p45.rb"
    subprocess.run([ruby, str(script), case], check=True, timeout=12)
