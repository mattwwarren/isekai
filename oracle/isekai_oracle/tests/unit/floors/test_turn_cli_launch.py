"""``python -m isekai_oracle.floors.turn`` launches, and its help says what the command is for.

A fresh interpreter, because ``-m`` is the point: ``floors/__init__`` imports
``floors.service``, which imports ``floors.turn``, so ``runpy`` finds the module
already imported and runs a second copy as ``__main__``. Python warns about that
(``RuntimeWarning``); the warning is documented and harmless, so this test does
not forbid it -- it proves the command still runs and prints its help, with the
R19 id-reuse warning in it.
"""

import os
import subprocess
import sys
from pathlib import Path

LAUNCH_TIMEOUT_SECONDS = 60

HELP_SUBSTRINGS = (
    "TESTING TOOL",
    "--reset",
    "A turn builds no floor",
    "keeps every stored floor row",
    "REUSES",
    "persona:r1:...",
    "Disposable worlds only",
)


def test_the_command_prints_its_help_under_python_dash_m(tmp_path: Path) -> None:
    # Wide and colourless, so argparse neither wraps nor styles the text being matched.
    env = {**os.environ, "COLUMNS": "10000", "NO_COLOR": "1"}
    result = subprocess.run(
        [sys.executable, "-m", "isekai_oracle.floors.turn", "--help"],
        cwd=tmp_path,  # no stray .env
        env=env,
        capture_output=True,
        text=True,
        timeout=LAUNCH_TIMEOUT_SECONDS,
        check=False,
    )

    assert result.returncode == 0, result.stderr
    assert "Traceback" not in result.stderr
    help_text = " ".join(result.stdout.split())
    for expected in HELP_SUBSTRINGS:
        assert expected in help_text, expected
