"""Remove the postgres harness's compose runs that a dead pytest left behind (#900).

``docker_services`` runs ``down -v`` only after its ``yield``, so a run that
never gets there leaves its container, network and anonymous volume up: a
SIGTERM or SIGKILL of the controller, a setup command that raises, and an xdist
worker that crashes and so never decrements the refcount. Nothing inside the
dying process can clean that up, so the next run does it, before its own
``up``.

Each run labels its compose containers ``dev.isekai.harness=oracle-pytest``
and ``dev.isekai.harness-owner=host/pid/start/pidns/boot_id/pgid``, naming the
pytest controller and its process group. A container is removed only when that
owner is provably dead: same host, same boot, same pid namespace, the pid is
gone or now belongs to a process that started later, and the process group is
also gone. Everything that cannot be proven is spared, the shared
``isekai-oracle-postgres`` container always is, and
``ISEKAI_HARNESS_SWEEP=1`` explicitly enables the sweep. Every removal is logged as
``harness_sweep_removed`` with its evidence, and the sweep never raises into
the fixture: a failed docker call is logged as ``harness_sweep_failed`` and
the run goes on.
"""

from __future__ import annotations

import json
import logging
import os
import re
import shutil
import socket
import subprocess
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field
from enum import StrEnum
from functools import partial
from pathlib import Path
from typing import Protocol

import filelock
import pytest

LOGGER = logging.getLogger(__name__)
# The root logger's default WARNING level would drop ``harness_sweep_removed``
# and ``harness_sweep_skipped`` before any handler saw them.
LOGGER.setLevel(logging.INFO)

HARNESS_LABEL = "dev.isekai.harness"
HARNESS_LABEL_VALUE = "oracle-pytest"
OWNER_LABEL = "dev.isekai.harness-owner"
OWNER_ENV = "ISEKAI_HARNESS_OWNER"
"""The env var ``tests/docker-compose.yml`` interpolates into ``OWNER_LABEL``."""
SWEEP_ENV = "ISEKAI_HARNESS_SWEEP"
SWEEP_ENABLED = "1"
HARNESS_SWEEP_REMOVED = "harness_sweep_removed"
PROJECT_PREFIX = "pytest_"
SERVICE = "postgres"
SHARED_DB_CONTAINER = "isekai-oracle-postgres"
"""``scripts/db-up.sh``'s container, shared by ``scripts/loop-test.sh``. Never removed."""
SHARED_DB_LABEL = "dev.isekai.db-owner"
COMPOSE_PROJECT_LABEL = "com.docker.compose.project"
COMPOSE_SERVICE_LABEL = "com.docker.compose.service"
PROC_ROOT = Path("/proc")
SWEEP_CALL_TIMEOUT_SECONDS = 60

_TOKEN_PARTS = 5
_STAT_START_FIELD = 22
"""``starttime`` in ``proc_pid_stat(5)``, counted from 1."""
_STAT_FIELDS_BEFORE_REST = 2
"""``pid`` and ``comm``, the two fields up to and including the last ``)``."""
_DETAIL_CHARS = 200
_PROJECT_NAME_REFUSED = re.compile(r"[^a-z0-9_-]")


@dataclass(frozen=True, slots=True)
class OwnerToken:
    """Who owns a harness run: the pytest controller, pinned down well enough to prove it dead.

    ``start`` is the process's start time in clock ticks since boot, so a pid
    the kernel has since handed to another process reads as a different
    owner. ``pidns`` and ``boot_id`` say where a pid number means anything.
    ``pgid`` lets the sweep spare a run while an xdist worker remains in the
    owner's process group.
    """

    host: str
    pid: int
    start: int | None
    pidns: str
    boot_id: str
    pgid: int | None = None

    def __str__(self) -> str:
        start = "" if self.start is None else str(self.start)
        group = "" if self.pgid is None else str(self.pgid)
        return f"{self.host}/{self.pid}/{start}/{self.pidns}/{self.boot_id}/{group}"

    @classmethod
    def parse(cls, raw: str) -> OwnerToken | None:
        """The token a label holds, or ``None`` for a label nothing can be proven from (any field empty)."""
        parts = raw.split("/")
        if len(parts) not in {_TOKEN_PARTS, _TOKEN_PARTS + 1} or not all(parts[:_TOKEN_PARTS]):
            return None
        host, pid, start, pidns, boot_id = parts[:_TOKEN_PARTS]
        if not pid.isdigit() or not start.isdigit() or int(pid) == 0:
            return None
        pgid = None
        if len(parts) == _TOKEN_PARTS + 1:
            if not parts[-1].isdigit() or int(parts[-1]) == 0:
                return None
            pgid = int(parts[-1])
        return cls(
            host=host,
            pid=int(pid),
            start=int(start),
            pidns=pidns,
            boot_id=boot_id,
            pgid=pgid,
        )


class OwnerState(StrEnum):
    ALIVE = "alive"
    DEAD = "dead"
    UNKNOWN = "unknown"


@dataclass(frozen=True, slots=True)
class Verdict:
    state: OwnerState
    reason: str


@dataclass(frozen=True, slots=True)
class StaleRun:
    """One compose project whose owner is dead. ``names`` and ``labels`` run parallel to ``container_ids``."""

    project: str
    container_ids: tuple[str, ...]
    names: tuple[str, ...]
    labels: tuple[Mapping[str, str], ...]
    owner: str
    reason: str


class SharedContainerError(RuntimeError):
    """The sweep selected the shared database container: a selection bug, refused before any removal."""


class Runner(Protocol):
    def __call__(self, argv: Sequence[str], *, timeout: float) -> subprocess.CompletedProcess[str]: ...


class Selector(Protocol):
    def __call__(
        self,
        inspected: Sequence[Mapping[str, object]],
        *,
        own_project: str,
        judge: Callable[[OwnerToken | None], Verdict],
    ) -> list[StaleRun]: ...


class Executor(Protocol):
    """The slice of pytest-docker's ``DockerComposeExecutor`` that setup uses."""

    def execute(self, subcommand: str) -> object: ...


# =============================================================================
# Names
# =============================================================================


def project_name(root_name: str, run_id: str) -> str:
    """A compose project name unique to one run: ``pytest_<temp root>_<run id>``, folded to what compose accepts."""
    return _PROJECT_NAME_REFUSED.sub("-", f"{PROJECT_PREFIX}{root_name}_{run_id}".lower())


def read_or_create_project_name(root_tmp: Path, make: Callable[[], str]) -> str:
    """The run's project name, made once by the first worker under the name-file lock and read by the rest."""
    name_file = root_tmp / "docker_project_name.txt"
    with filelock.FileLock(root_tmp / "docker_project.lock"):
        if name_file.exists():
            return name_file.read_text().strip()
        name = make()
        name_file.write_text(name)
        return name


def controller_pid(worker_id: str) -> int:
    """The pytest controller's pid: this process without xdist, the parent of an xdist worker."""
    return os.getpid() if worker_id == "master" else os.getppid()


# =============================================================================
# Owner identity
# =============================================================================


def _stat_fields(pid: int, *, proc_root: Path = PROC_ROOT) -> list[str] | None:
    """Return ``/proc/<pid>/stat`` fields after the final ``comm`` parenthesis."""
    try:
        raw = (proc_root / str(pid) / "stat").read_text()
    except (OSError, ValueError):
        return None
    _, closing, rest = raw.rpartition(")")
    return rest.split() if closing else None


def process_start(pid: int, *, proc_root: Path = PROC_ROOT) -> int | None:
    """``pid``'s start time in clock ticks since boot, or ``None`` when it cannot be read."""
    fields = _stat_fields(pid, proc_root=proc_root)
    index = _STAT_START_FIELD - _STAT_FIELDS_BEFORE_REST - 1
    if fields is None or len(fields) <= index or not fields[index].isdigit():
        return None
    return int(fields[index])


def process_group(pid: int, *, proc_root: Path = PROC_ROOT) -> int | None:
    """Return ``pid``'s process-group id, or ``None`` when it cannot be read."""
    fields = _stat_fields(pid, proc_root=proc_root)
    index = 5 - _STAT_FIELDS_BEFORE_REST - 1
    if fields is None or len(fields) <= index or not fields[index].isdigit() or int(fields[index]) == 0:
        return None
    return int(fields[index])


def _read_link(path: Path) -> str:
    try:
        return os.readlink(path)
    except OSError:
        return ""


def _read_text(path: Path) -> str:
    try:
        return path.read_text().strip()
    except (OSError, ValueError):
        return ""


def owner_token(pid: int, *, proc_root: Path = PROC_ROOT, hostname: str | None = None) -> OwnerToken:
    """The token naming ``pid`` as seen from this process. A field ``/proc`` cannot give is left empty."""
    return OwnerToken(
        host=socket.gethostname() if hostname is None else hostname,
        pid=pid,
        start=process_start(pid, proc_root=proc_root),
        pidns=_read_link(proc_root / "self" / "ns" / "pid"),
        boot_id=_read_text(proc_root / "sys" / "kernel" / "random" / "boot_id"),
        pgid=process_group(pid, proc_root=proc_root),
    )


def _incomparable(token: OwnerToken, here: OwnerToken) -> Verdict | None:
    """Why a pid probe from ``here`` could prove nothing about ``token``, or ``None`` when it can."""
    if token.start is None or not token.pidns or not token.boot_id or not token.host:
        return Verdict(OwnerState.UNKNOWN, "no_token")
    if token.host != here.host:
        return Verdict(OwnerState.UNKNOWN, "other_host")
    if not here.boot_id or token.boot_id != here.boot_id:
        return Verdict(OwnerState.UNKNOWN, "other_boot")
    if not here.pidns or token.pidns != here.pidns:
        return Verdict(OwnerState.UNKNOWN, "other_pid_namespace")
    return None


def _dead_verdict(token: OwnerToken, reason: str, group_alive: Callable[[int], bool | None]) -> Verdict:
    if token.pgid is None:
        return Verdict(OwnerState.UNKNOWN, "worker_unverifiable")
    group = group_alive(token.pgid)
    if group is True:
        return Verdict(OwnerState.ALIVE, "worker_alive")
    if group is None:
        return Verdict(OwnerState.UNKNOWN, "worker_unverifiable")
    return Verdict(OwnerState.DEAD, reason)


def _probe(
    token: OwnerToken,
    *,
    kill: Callable[[int, int], None],
    start_of: Callable[[int], int | None],
    group_alive: Callable[[int], bool | None],
) -> Verdict:
    try:
        kill(token.pid, 0)
    except ProcessLookupError:
        reason = "pid_gone"
    except PermissionError:
        return Verdict(OwnerState.ALIVE, "owner_alive")
    except OSError:
        return Verdict(OwnerState.UNKNOWN, "owner_unverifiable")
    else:
        current = start_of(token.pid)
        if current is None or current == token.start:
            return Verdict(OwnerState.ALIVE, "owner_alive")
        reason = "pid_reused"
    return _dead_verdict(token, reason, group_alive)


def process_group_alive(pgid: int) -> bool | None:
    """Whether a process remains in ``pgid``: false means the group is gone, unknown spares it."""
    try:
        os.kill(-pgid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return None
    return True


def judge_owner(
    token: OwnerToken | None,
    *,
    here: OwnerToken,
    kill: Callable[[int, int], None] = os.kill,
    start_of: Callable[[int], int | None] = process_start,
    group_alive: Callable[[int], bool | None] = process_group_alive,
) -> Verdict:
    """Dead only when the owner process and its process group are provably gone.

    A differing or unreadable host, boot id or pid namespace is Unknown, and
    ``kill`` is never called: a pid seen from elsewhere proves nothing. A pid
    that exists under another uid (``PermissionError``) is Alive, and so is
    one whose start time can no longer be read. A live or unverifiable process
    group is spared because an xdist worker may still be using the database.
    """
    if token is None:
        return Verdict(OwnerState.UNKNOWN, "no_token")
    return _incomparable(token, here) or _probe(token, kill=kill, start_of=start_of, group_alive=group_alive)


# =============================================================================
# Selection
# =============================================================================


def _labels(container: Mapping[str, object]) -> dict[str, str]:
    config = container.get("Config")
    if not isinstance(config, dict):
        return {}
    labels = config.get("Labels")
    if not isinstance(labels, dict):
        return {}
    return {str(key): value for key, value in labels.items() if isinstance(value, str)}


def _text(container: Mapping[str, object], key: str) -> str:
    value = container.get(key)
    return value if isinstance(value, str) else ""


def _harness_project(labels: Mapping[str, str], own_project: str) -> str | None:
    """The container's compose project when every selection filter but the owner's holds, else ``None``."""
    project = labels.get(COMPOSE_PROJECT_LABEL, "")
    if (
        labels.get(HARNESS_LABEL) != HARNESS_LABEL_VALUE
        or not project.startswith(PROJECT_PREFIX)
        or labels.get(COMPOSE_SERVICE_LABEL) != SERVICE
        or project == own_project
    ):
        return None
    return project


def _judge_project(
    project: str,
    containers: Sequence[Mapping[str, object]],
    judge: Callable[[OwnerToken | None], Verdict],
) -> StaleRun | None:
    """The project as a ``StaleRun`` when every container's owner is Dead, else ``None`` (logged as spared)."""
    labels = tuple(_labels(container) for container in containers)
    owners = [entry.get(OWNER_LABEL, "") for entry in labels]
    verdicts = [judge(OwnerToken.parse(owner)) for owner in owners]
    for owner, verdict in zip(owners, verdicts, strict=True):
        if verdict.state is not OwnerState.DEAD:
            LOGGER.debug("harness_sweep_spared", extra={"project": project, "owner": owner, "reason": verdict.reason})
            return None
    return StaleRun(
        project=project,
        container_ids=tuple(_text(container, "Id") for container in containers),
        names=tuple(_text(container, "Name").lstrip("/") for container in containers),
        labels=labels,
        owner=owners[0],
        reason=verdicts[0].reason,
    )


def select_stale_runs(
    inspected: Sequence[Mapping[str, object]],
    *,
    own_project: str,
    judge: Callable[[OwnerToken | None], Verdict],
) -> list[StaleRun]:
    """The harness runs to remove, by project name, from ``docker inspect`` objects.

    A container counts only when it carries the harness label, its compose
    project starts ``pytest_`` and is not ``own_project``, its compose service
    is ``postgres``, and ``judge`` finds its owner Dead. A project is removed
    whole or not at all.
    """
    projects: dict[str, list[Mapping[str, object]]] = {}
    for container in inspected:
        project = _harness_project(_labels(container), own_project)
        if project is not None:
            projects.setdefault(project, []).append(container)
    judged = (_judge_project(project, projects[project], judge) for project in sorted(projects))
    return [run for run in judged if run is not None]


def assert_not_shared(stale: Sequence[StaleRun]) -> None:
    """Refuse a selection that reaches the shared database container, by name or by its owner label."""
    for run in stale:
        if SHARED_DB_CONTAINER in run.names or any(SHARED_DB_LABEL in labels for labels in run.labels):
            error_msg = f"harness sweep selected the shared database container in project {run.project}"
            raise SharedContainerError(error_msg)


# =============================================================================
# Sweep
# =============================================================================


def _run(argv: Sequence[str], *, timeout: float) -> subprocess.CompletedProcess[str]:
    return subprocess.run(list(argv), capture_output=True, text=True, timeout=timeout, check=False)


def _which(name: str) -> str | None:
    return shutil.which(name)


def _here() -> OwnerToken:
    return owner_token(os.getpid())


@dataclass(frozen=True)
class SweepDeps:
    """The sweep's seams: docker, the environment, this process's identity and the liveness probes."""

    run: Runner = _run
    which: Callable[[str], str | None] = _which
    environ: Mapping[str, str] = field(default_factory=lambda: os.environ)
    here: OwnerToken = field(default_factory=_here)
    kill: Callable[[int, int], None] = os.kill
    start_of: Callable[[int], int | None] = process_start
    group_alive: Callable[[int], bool | None] = process_group_alive
    select: Selector = select_stale_runs


def _log_failure(step: str, error_class: str, detail: str, project: str | None = None) -> None:
    extra = {"step": step, "error_class": error_class, "detail": detail[:_DETAIL_CHARS]}
    if project is not None:
        extra["project"] = project
    LOGGER.warning("harness_sweep_failed", extra=extra)


def _call(deps: SweepDeps, argv: list[str], *, step: str, project: str | None = None) -> str | None:
    """One docker call's stdout, or ``None`` after logging why it failed."""
    try:
        result = deps.run(argv, timeout=SWEEP_CALL_TIMEOUT_SECONDS)
    except (OSError, subprocess.SubprocessError) as exc:
        _log_failure(step, type(exc).__name__, str(exc), project)
        return None
    if result.returncode != 0:
        _log_failure(step, f"exit_{result.returncode}", result.stderr, project)
        return None
    return result.stdout


def _skip_reason(deps: SweepDeps) -> str | None:
    if deps.environ.get(SWEEP_ENV) != SWEEP_ENABLED:
        return "disabled"
    docker_host = deps.environ.get("DOCKER_HOST", "")
    if docker_host and not docker_host.startswith("unix://"):
        return "remote_docker_host"
    if deps.which("docker") is None:
        return "no_docker_cli"
    return None


def _list_ids(deps: SweepDeps) -> list[str]:
    argv = ["docker", "ps", "-a", "-q", "--filter", f"label={HARNESS_LABEL}={HARNESS_LABEL_VALUE}"]
    out = _call(deps, argv, step="list")
    return out.split() if out is not None else []


def _inspect(deps: SweepDeps, ids: Sequence[str]) -> list[Mapping[str, object]]:
    out = _call(deps, ["docker", "inspect", *ids], step="inspect")
    if out is None:
        return []
    try:
        payload = json.loads(out)
    except json.JSONDecodeError as exc:
        _log_failure("inspect", type(exc).__name__, str(exc))
        return []
    if not isinstance(payload, list):
        _log_failure("inspect", "unexpected_shape", out)
        return []
    return [item for item in payload if isinstance(item, dict)]


def _select(deps: SweepDeps, inspected: Sequence[Mapping[str, object]], own_project: str) -> list[StaleRun]:
    judge = partial(
        judge_owner,
        here=deps.here,
        kill=deps.kill,
        start_of=deps.start_of,
        group_alive=deps.group_alive,
    )
    stale = deps.select(inspected, own_project=own_project, judge=judge)
    try:
        assert_not_shared(stale)
    except SharedContainerError as exc:
        _log_failure("guard", type(exc).__name__, str(exc))
        return []
    return stale


def _remove_networks(deps: SweepDeps, project: str) -> list[str]:
    argv = ["docker", "network", "ls", "-q", "--filter", f"label={COMPOSE_PROJECT_LABEL}={project}"]
    out = _call(deps, argv, step="network_list", project=project)
    if out is None:
        return []
    return [
        network
        for network in out.split()
        if _call(deps, ["docker", "network", "rm", network], step="network_remove", project=project) is not None
    ]


def _remove_run(deps: SweepDeps, run: StaleRun) -> bool:
    argv = ["docker", "rm", "--force", "--volumes", *run.container_ids]
    if _call(deps, argv, step="remove", project=run.project) is None:
        return False
    networks = _remove_networks(deps, run.project)
    LOGGER.info(
        HARNESS_SWEEP_REMOVED,
        extra={
            "project": run.project,
            "container_ids": list(run.container_ids),
            "container_names": list(run.names),
            "owner": run.owner,
            "reason": run.reason,
            "networks_removed": networks,
        },
    )
    return True


def sweep_stale_runs(own_project: str, *, deps: SweepDeps | None = None) -> list[str]:
    """Remove every harness run whose owner is provably dead; return their project names, sorted.

    An empty list means nothing was removed: nothing was stale, the sweep was
    off or skipped, or every attempt failed. The log says which. Never raises.
    """
    deps = deps if deps is not None else SweepDeps()
    skip = _skip_reason(deps)
    if skip is not None:
        LOGGER.info("harness_sweep_skipped", extra={"reason": skip})
        return []
    ids = _list_ids(deps)
    if not ids:
        return []
    stale = _select(deps, _inspect(deps, ids), own_project)
    return sorted(run.project for run in stale if _remove_run(deps, run))


def start_services(
    executor: Executor,
    *,
    setup_commands: Sequence[str],
    own_project: str,
    owner: OwnerToken,
    deps: SweepDeps | None = None,
) -> list[str]:
    """Sweep stale runs, then run the setup commands with ``OWNER_ENV`` naming this run's owner.

    The env var is set only around the setup commands and restored when they
    return or raise, so nothing after setup inherits it. Returns the sweep's
    removed projects.
    """
    removed = sweep_stale_runs(own_project, deps=deps)
    with pytest.MonkeyPatch.context() as patch:
        patch.setenv(OWNER_ENV, str(owner))
        for command in setup_commands:
            executor.execute(command)
    return removed
