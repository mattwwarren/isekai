"""Test doubles in the docker CLI's and ``/proc``'s shapes, for the harness sweep (#900).

Every ``docker inspect`` object a test builds comes from ``inspect_payload``,
which deep-copies one captured payload (``fixtures/docker/``, a real
``docker inspect`` of a leaked harness container, trimmed to ``Id``, ``Name``,
``State`` and ``Config.Labels`` with its host paths redacted) and replaces
only the name, the labels and the run state. No inspect shape is invented here.

``FakeDocker`` stands in for ``docker_sweep.Runner``: it records each argv and
answers per subcommand from a script. ``fake_proc`` builds the slice of
``/proc`` that ``docker_sweep`` reads.
"""

from __future__ import annotations

import copy
import json
import os
import subprocess
from collections.abc import Mapping, Sequence
from pathlib import Path

INSPECT_TEMPLATE_PATH = Path(__file__).parent.parent / "fixtures" / "docker" / "inspect_postgres_compose.json"

_STAT_FIELDS_BEFORE_START = 18
"""``/proc/<pid>/stat`` fields 4 to 21, between the state (field 3) and the start ticks (field 22)."""

_STAT_FIELDS_AFTER_START = 30

Response = subprocess.CompletedProcess[str] | Exception
"""What ``FakeDocker`` answers one call with: a finished process, or an exception to raise."""


def load_inspect_template() -> dict[str, object]:
    """The captured ``docker inspect`` object, freshly parsed."""
    payload = json.loads(INSPECT_TEMPLATE_PATH.read_text())
    assert isinstance(payload, list), "the captured inspect payload is a JSON array"
    [container] = payload
    assert isinstance(container, dict), "each inspected container is a JSON object"
    return container


def inspect_payload(
    name: str,
    labels: Mapping[str, str],
    status: str = "running",
    *,
    container_id: str | None = None,
) -> dict[str, object]:
    """The captured payload with ``Name``, ``Config.Labels`` and ``State.Status``/``Running`` replaced.

    ``container_id`` replaces ``Id`` too, for a test that needs two
    containers apart; left out, the captured id stays.
    """
    payload = copy.deepcopy(load_inspect_template())
    payload["Name"] = name
    if container_id is not None:
        payload["Id"] = container_id
    config = payload["Config"]
    state = payload["State"]
    assert isinstance(config, dict)
    assert isinstance(state, dict)
    config["Labels"] = dict(labels)
    state["Status"] = status
    state["Running"] = status == "running"
    return payload


def completed(stdout: str = "", *, returncode: int = 0, stderr: str = "") -> subprocess.CompletedProcess[str]:
    """One finished docker call."""
    return subprocess.CompletedProcess(args=["docker"], returncode=returncode, stdout=stdout, stderr=stderr)


def subcommand(argv: Sequence[str]) -> str:
    """The docker subcommand an argv runs: ``ps``, ``inspect``, ``rm``, ``network ls`` or ``network rm``."""
    if len(argv) > 2 and argv[1] == "network":
        return f"network {argv[2]}"
    return argv[1]


class FakeDocker:
    """A scripted ``Runner``: each subcommand answers from its own queue, and an empty queue answers success.

    ``log``, when given, is a call log shared with another double, so a test
    can assert the order of docker calls against something else's calls.
    """

    def __init__(
        self,
        responses: Mapping[str, Sequence[Response]] | None = None,
        *,
        log: list[str] | None = None,
    ) -> None:
        self.calls: list[list[str]] = []
        self.timeouts: list[float] = []
        self._queues = {key: list(queue) for key, queue in (responses or {}).items()}
        self._log = log

    def __call__(self, argv: Sequence[str], *, timeout: float) -> subprocess.CompletedProcess[str]:
        assert isinstance(argv, list), "the sweep passes every docker call as an argv list, never a shell string"
        self.calls.append(list(argv))
        self.timeouts.append(timeout)
        key = subcommand(argv)
        if self._log is not None:
            self._log.append(f"docker {key}")
        queue = self._queues.get(key, [])
        answer = queue.pop(0) if queue else completed()
        if isinstance(answer, Exception):
            raise answer
        return answer

    def called(self, key: str) -> list[list[str]]:
        """Every recorded argv for one subcommand, in call order."""
        return [argv for argv in self.calls if subcommand(argv) == key]


def fake_proc(tmp_path: Path, *, pid_starts: Mapping[int, int], pidns: str, boot_id: str) -> Path:
    """A ``/proc`` root holding ``<pid>/stat`` per pid, ``self/ns/pid`` and ``sys/kernel/random/boot_id``.

    Each ``comm`` carries a space and a ``)``, as a real one may, so a reader
    that splits before the last ``)`` reads the wrong field.
    """
    proc_root = tmp_path / "proc"
    for pid, start in pid_starts.items():
        fields = [
            "S",
            "9000",
            "9000",
            *(["0"] * (_STAT_FIELDS_BEFORE_START - 2)),
            str(start),
            *(["0"] * _STAT_FIELDS_AFTER_START),
        ]
        (proc_root / str(pid)).mkdir(parents=True)
        (proc_root / str(pid) / "stat").write_text(f"{pid} (py test) x) {' '.join(fields)}\n")
    (proc_root / "self" / "ns").mkdir(parents=True)
    os.symlink(pidns, proc_root / "self" / "ns" / "pid")
    (proc_root / "sys" / "kernel" / "random").mkdir(parents=True)
    (proc_root / "sys" / "kernel" / "random" / "boot_id").write_text(f"{boot_id}\n")
    return proc_root
