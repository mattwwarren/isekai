"""New alembic revisions come out ``ruff format`` clean (issue #475).

``oracle/alembic.ini`` carries a ``[post_write_hooks]`` entry that runs
``ruff format`` on every generated revision. Alembic ignores a non-zero exit
from that hook, and CI's ``ruff format --check .`` only sees a bad migration
after it is committed, so these tests generate a revision and check it.

Revisions are written to ``tmp_path``, never to the real ``alembic/versions/``,
and plain ``command.revision`` never runs ``env.py``, so no database is needed.
"""

import shutil
import subprocess
import sys
from pathlib import Path

from alembic import command
from alembic.config import Config
from alembic.script import Script, ScriptDirectory

ORACLE_ROOT = Path(__file__).parents[3]
RUFF_TIMEOUT_SECONDS = 60


def _revision_config(tmp_path: Path) -> Config:
    """Config that writes new revisions into ``tmp_path / "versions"``.

    The pyproject copy makes the hook and the check resolve the same ruff
    config; nothing above ``tmp_path`` provides one.
    """
    shutil.copy(ORACLE_ROOT / "pyproject.toml", tmp_path / "pyproject.toml")
    versions = tmp_path / "versions"
    versions.mkdir()
    config = Config(str(ORACLE_ROOT / "alembic.ini"))
    config.set_main_option("script_location", str(ORACLE_ROOT / "alembic"))
    config.set_main_option("path_separator", "os")
    config.set_main_option("version_locations", str(versions))
    return config


def _generate_revision(config: Config) -> Path:
    script = command.revision(config, message="x")
    assert isinstance(script, Script)
    return Path(script.path)


def _ruff_format_check(path: Path) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, "-m", "ruff", "format", "--check", str(path)],
        capture_output=True,
        text=True,
        timeout=RUFF_TIMEOUT_SECONDS,
        check=False,
    )


def test_new_revision_is_ruff_format_clean(tmp_path: Path) -> None:
    path = _generate_revision(_revision_config(tmp_path))

    result = _ruff_format_check(path)

    assert result.returncode == 0, result.stdout + result.stderr


def test_revision_without_hook_is_not_format_clean(tmp_path: Path) -> None:
    config = _revision_config(tmp_path)
    config.file_config.remove_section("post_write_hooks")

    path = _generate_revision(config)
    result = _ruff_format_check(path)

    assert result.returncode != 0, result.stdout + result.stderr


def test_single_alembic_head() -> None:
    config = Config(str(ORACLE_ROOT / "alembic.ini"))
    config.set_main_option("script_location", str(ORACLE_ROOT / "alembic"))

    heads = ScriptDirectory.from_config(config).get_heads()

    assert len(heads) == 1, heads
