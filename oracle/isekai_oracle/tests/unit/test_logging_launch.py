"""Plain uvicorn launch emits app log lines (issue #299).

Each case runs a fresh interpreter, because the bug is about process-level
logging state: uvicorn configures its own loggers, then imports the app, and
nothing installs a handler for ``isekai_oracle.*``. The script follows that
order (``uvicorn.Config(...).load()`` configures logging, then imports the
app) without binding a socket or opening a database connection.
"""

import os
import subprocess
import sys
import textwrap
from pathlib import Path

PROBE_LINE = "INFO isekai_oracle.probe: probe-line"
LAUNCH_TIMEOUT_SECONDS = 60

_LAUNCH_SCRIPT = textwrap.dedent(
    """
    import logging, uvicorn
    {preamble}
    uvicorn.Config("isekai_oracle.main:app").load()
    logging.getLogger("isekai_oracle.probe").info("probe-line"{extra})
    """
)


def _launch(
    tmp_path: Path, log_level: str, preamble: str = "", extra: str = ""
) -> subprocess.CompletedProcess[str]:
    """Run the launch script in a fresh interpreter with LOG_LEVEL set.

    ``extra`` is source text appended to the probe call's arguments.
    """
    env = {**os.environ, "LOG_LEVEL": log_level}
    return subprocess.run(
        [sys.executable, "-c", _LAUNCH_SCRIPT.format(preamble=preamble, extra=extra)],
        cwd=tmp_path,  # no stray .env
        env=env,
        capture_output=True,
        text=True,
        timeout=LAUNCH_TIMEOUT_SECONDS,
        check=False,
    )


def test_plain_uvicorn_launch_emits_app_info_lines(tmp_path: Path) -> None:
    result = _launch(tmp_path, "info")

    assert result.returncode == 0, result.stderr
    assert PROBE_LINE in result.stderr
    assert (result.stdout + result.stderr).count(PROBE_LINE) == 1


def test_log_level_env_is_honoured(tmp_path: Path) -> None:
    result = _launch(tmp_path, "warning")

    assert result.returncode == 0, result.stderr
    assert "probe-line" not in result.stdout + result.stderr


def test_preconfigured_root_is_not_doubled(tmp_path: Path) -> None:
    preamble = 'logging.basicConfig(level=logging.INFO, format="%(levelname)s %(name)s: %(message)s")'

    result = _launch(tmp_path, "info", preamble=preamble)

    assert result.returncode == 0, result.stderr
    assert (result.stdout + result.stderr).count(PROBE_LINE) == 1


def test_plain_uvicorn_launch_renders_extras(tmp_path: Path) -> None:
    extra = ', extra={"waited_s": 1.5, "ready": 2, "email": "a@example.com"}'

    result = _launch(tmp_path, "info", extra=extra)

    assert result.returncode == 0, result.stderr
    assert (result.stdout + result.stderr).count(f"{PROBE_LINE} ready=2 waited_s=1.5") == 1
    assert "a@example.com" not in result.stdout + result.stderr
