import os
import shutil
import subprocess
import time
from pathlib import Path

import pytest

from tielsketch_mcp.config import Settings, provision


@pytest.fixture
def isolated(tmp_path, monkeypatch):
    monkeypatch.setenv("LOCALAPPDATA", str(tmp_path))
    cfg = Settings.load()
    provision(cfg.root)
    return cfg


@pytest.fixture
def ruby():
    exe = os.environ.get("TIELSKETCH_TEST_RUBY") or shutil.which("ruby")
    if not exe:
        pytest.skip(
            "Set TIELSKETCH_TEST_RUBY to a standalone Windows x64 Ruby 3.2 executable"
        )
    return exe


@pytest.fixture
def host(isolated, ruby, tmp_path):
    signal = tmp_path / "action"
    script = Path(__file__).parent / "fixtures/host.rb"
    proc = subprocess.Popen(
        [ruby, str(script), str(signal)],
        stdout=subprocess.PIPE,
        stdin=subprocess.DEVNULL,
        text=True,
    )
    try:
        assert proc.stdout.readline().strip() == "ready"

        def trigger(command):
            signal.write_text(command)
            for _ in range(100):
                if not signal.exists():
                    return
                time.sleep(0.01)
            raise AssertionError("Test host not responsive")

        yield trigger
    finally:
        if proc.poll() is None:
            signal.write_text("stop")
            try:
                proc.wait(3)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
        assert proc.returncode == 0
        assert not list(isolated.root.iterdir())
