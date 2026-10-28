"""The harness sweep of leaked compose runs (#900): selection, owner liveness, removal and wiring.

Pure unit tests. Docker is ``FakeDocker`` and ``/proc`` is ``fake_proc``; no
daemon, database or model is touched. The one docker-shaped payload is the
captured ``docker inspect`` behind ``helpers/docker_fakes.inspect_payload``.
"""

from __future__ import annotations

import dataclasses
import json
import logging
import os
import re
import socket
import subprocess
from collections.abc import Callable, Mapping, Sequence
from pathlib import Path

import pytest
import yaml

from isekai_oracle.tests.helpers.docker_fakes import (
    FakeDocker,
    completed,
    fake_proc,
    inspect_payload,
    load_inspect_template,
)
from isekai_oracle.tests.helpers.docker_sweep import (
    COMPOSE_PROJECT_LABEL,
    COMPOSE_SERVICE_LABEL,
    HARNESS_LABEL,
    HARNESS_LABEL_VALUE,
    HARNESS_SWEEP_REMOVED,
    LOGGER,
    OWNER_ENV,
    OWNER_LABEL,
    SHARED_DB_CONTAINER,
    SHARED_DB_LABEL,
    SWEEP_CALL_TIMEOUT_SECONDS,
    SWEEP_ENV,
    OwnerState,
    OwnerToken,
    SharedContainerError,
    StaleRun,
    SweepDeps,
    Verdict,
    assert_not_shared,
    controller_pid,
    judge_owner,
    owner_token,
    process_group,
    process_start,
    project_name,
    read_or_create_project_name,
    select_stale_runs,
    start_services,
    sweep_stale_runs,
)
from isekai_oracle.tests.helpers.logs import capture_logs, extra_log_fields, logged_named, logged_text

COMPOSE_FILE = Path(__file__).parents[3] / "tests" / "docker-compose.yml"

PIDNS = "pid:[4026531836]"
BOOT = "6a1f0c2e-1b7d-4c55-9a8e-0d3f2b1c4e5a"
HERE = OwnerToken(host="box", pid=4242, start=100, pidns=PIDNS, boot_id=BOOT, pgid=9000)
DEAD = OwnerToken(host="box", pid=1111, start=500, pidns=PIDNS, boot_id=BOOT, pgid=9000)
LIVE = OwnerToken(host="box", pid=2222, start=600, pidns=PIDNS, boot_id=BOOT, pgid=9000)
OWN_PROJECT = "pytest_pytest-9_0000beef"

REMOVED_FIELDS = {"project", "container_ids", "container_names", "owner", "reason", "networks_removed"}


# =============================================================================
# Builders
# =============================================================================


def captured_labels() -> dict[str, str]:
    """The captured container's labels, so a built container carries every label compose really sets."""
    config = load_inspect_template()["Config"]
    assert isinstance(config, dict)
    labels = config["Labels"]
    assert isinstance(labels, dict)
    return {str(key): str(value) for key, value in labels.items()}


def harness_container(
    project: str,
    owner: OwnerToken | str,
    *,
    number: int = 1,
    service: str = "postgres",
) -> dict[str, object]:
    """A harness-labelled compose container of ``project``, owned by ``owner``."""
    labels = {
        **captured_labels(),
        COMPOSE_PROJECT_LABEL: project,
        COMPOSE_SERVICE_LABEL: service,
        HARNESS_LABEL: HARNESS_LABEL_VALUE,
        OWNER_LABEL: str(owner),
    }
    return inspect_payload(f"/{project}-{service}-{number}", labels, container_id=f"{project}-id-{number}")


def killer(alive: Mapping[int, int]) -> Callable[[int, int], None]:
    """An ``os.kill`` that finds only the pids in ``alive``."""

    def kill(pid: int, signal: int) -> None:
        assert signal == 0
        if pid not in alive:
            raise ProcessLookupError(pid)

    return kill


def raising_kill(error: OSError) -> Callable[[int, int], None]:
    def kill(pid: int, signal: int) -> None:
        assert (pid, signal) == (DEAD.pid, 0)
        raise error

    return kill


def never_kill(pid: int, signal: int) -> None:
    pytest.fail(f"kill({pid}, {signal}) must not be called for an unverifiable owner")


def judge(alive: Mapping[int, int] | None = None) -> Callable[[OwnerToken | None], Verdict]:
    live = dict(alive if alive is not None else {LIVE.pid: 600})

    def verdict(token: OwnerToken | None) -> Verdict:
        return judge_owner(
            token,
            here=HERE,
            kill=killer(live),
            start_of=live.get,
            group_alive=lambda _pgid: False,
        )

    return verdict


def make_deps(
    docker: FakeDocker,
    *,
    environ: Mapping[str, str] | None = None,
    docker_cli: str | None = "/usr/bin/docker",
) -> SweepDeps:
    live = {LIVE.pid: 600}
    return SweepDeps(
        run=docker,
        which=lambda _name: docker_cli,
        environ=dict(environ if environ is not None else {SWEEP_ENV: "1"}),
        here=HERE,
        kill=killer(live),
        start_of=live.get,
        group_alive=lambda _pgid: False,
    )


def scripted(
    containers: Sequence[Mapping[str, object]], **extra: list[subprocess.CompletedProcess[str] | Exception]
) -> FakeDocker:
    """A docker whose ``ps`` lists ``containers`` and whose ``inspect`` returns them."""
    ids = "\n".join(str(container["Id"]) for container in containers)
    responses: dict[str, list[subprocess.CompletedProcess[str] | Exception]] = {
        "ps": [completed(f"{ids}\n")],
        "inspect": [completed(json.dumps(list(containers)))],
    }
    for key, queue in extra.items():
        responses[key.replace("_", " ")] = queue
    return FakeDocker(responses)


def stale_run(project: str, *, names: tuple[str, ...], labels: tuple[Mapping[str, str], ...]) -> StaleRun:
    ids = tuple(f"{project}-id-{index}" for index in range(len(names)))
    return StaleRun(project=project, container_ids=ids, names=names, labels=labels, owner=str(DEAD), reason="pid_gone")


# =============================================================================
# Selection
# =============================================================================


def test_a_dead_owners_container_is_selected_with_its_project_and_id() -> None:
    stale = select_stale_runs([harness_container("pytest_old", DEAD)], own_project=OWN_PROJECT, judge=judge())

    assert [(run.project, run.container_ids, run.names) for run in stale] == [
        ("pytest_old", ("pytest_old-id-1",), ("pytest_old-postgres-1",))
    ]
    assert stale[0].owner == str(DEAD)
    assert stale[0].reason == "pid_gone"


def test_a_project_with_two_containers_is_one_stale_run_carrying_both() -> None:
    containers = [harness_container("pytest_old", DEAD, number=1), harness_container("pytest_old", DEAD, number=2)]

    [run] = select_stale_runs(containers, own_project=OWN_PROJECT, judge=judge())

    assert run.container_ids == ("pytest_old-id-1", "pytest_old-id-2")
    assert run.names == ("pytest_old-postgres-1", "pytest_old-postgres-2")
    assert len(run.labels) == 2


@pytest.mark.parametrize(
    "owner",
    [
        pytest.param(LIVE, id="live"),
        pytest.param("", id="empty-label"),
        pytest.param("garbage", id="unparseable"),
        pytest.param(dataclasses.replace(DEAD, host="elsewhere"), id="other-host"),
    ],
)
def test_a_live_or_unknown_owners_container_is_not_selected(owner: OwnerToken | str) -> None:
    assert select_stale_runs([harness_container("pytest_old", owner)], own_project=OWN_PROJECT, judge=judge()) == []


def test_the_runs_own_project_is_never_selected_even_with_a_dead_owner() -> None:
    assert select_stale_runs([harness_container(OWN_PROJECT, DEAD)], own_project=OWN_PROJECT, judge=judge()) == []


def test_the_shared_database_container_is_never_selected() -> None:
    shared = inspect_payload(f"/{SHARED_DB_CONTAINER}", {SHARED_DB_LABEL: "isekai-oracle"})
    forced = inspect_payload(
        f"/{SHARED_DB_CONTAINER}",
        {SHARED_DB_LABEL: "isekai-oracle", HARNESS_LABEL: HARNESS_LABEL_VALUE, OWNER_LABEL: str(DEAD)},
    )

    assert select_stale_runs([shared, forced], own_project=OWN_PROJECT, judge=judge()) == []


def test_the_legacy_unlabelled_container_is_never_selected() -> None:
    assert select_stale_runs([load_inspect_template()], own_project=OWN_PROJECT, judge=judge()) == []


def test_a_harness_project_without_the_pytest_prefix_is_never_selected() -> None:
    assert select_stale_runs([harness_container("isekai_old", DEAD)], own_project=OWN_PROJECT, judge=judge()) == []


def test_a_harness_container_of_another_service_is_never_selected() -> None:
    container = harness_container("pytest_old", DEAD, service="redis")

    assert select_stale_runs([container], own_project=OWN_PROJECT, judge=judge()) == []


@pytest.mark.parametrize(
    ("owner", "reason"),
    [
        pytest.param(LIVE, "owner_alive", id="live"),
        pytest.param("", "no_token", id="empty-label"),
    ],
)
def test_a_spared_project_is_logged_at_debug_with_its_reason(owner: OwnerToken | str, reason: str) -> None:
    with capture_logs(LOGGER, logging.DEBUG) as records:
        select_stale_runs([harness_container("pytest_old", owner)], own_project=OWN_PROJECT, judge=judge())

    [spared] = logged_named(records, "harness_sweep_spared")
    assert spared.levelno == logging.DEBUG
    assert extra_log_fields(spared) == {"project", "owner", "reason"}
    assert logged_text(spared, "project") == "pytest_old"
    assert logged_text(spared, "owner") == str(owner)
    assert logged_text(spared, "reason") == reason


# =============================================================================
# Owner token
# =============================================================================


def test_an_owner_token_round_trips_through_its_label() -> None:
    assert str(DEAD) == f"box/1111/500/{PIDNS}/{BOOT}/9000"
    assert OwnerToken.parse(str(DEAD)) == DEAD


@pytest.mark.parametrize(
    "raw",
    [
        pytest.param("garbage", id="garbage"),
        pytest.param("box/1111/500/pid:[1]", id="too-few-parts"),
        pytest.param("box/1111/500/pid:[1]/boot/1/2", id="too-many-parts"),
        pytest.param("box/pid/500/pid:[1]/boot", id="non-int-pid"),
        pytest.param("box/-1/500/pid:[1]/boot", id="negative-pid"),
        pytest.param("box/1111/x/pid:[1]/boot", id="non-int-start"),
        pytest.param("/1111/500/pid:[1]/boot", id="empty-host"),
        pytest.param("box//500/pid:[1]/boot", id="empty-pid"),
        pytest.param("box/1111//pid:[1]/boot", id="empty-start"),
        pytest.param("box/1111/500//boot", id="empty-pidns"),
        pytest.param("box/1111/500/pid:[1]/1/", id="empty-boot-id"),
        pytest.param("", id="empty"),
    ],
)
def test_a_malformed_owner_label_parses_to_none(raw: str) -> None:
    assert OwnerToken.parse(raw) is None


def test_owner_token_reads_start_pid_namespace_and_boot_id(tmp_path: Path) -> None:
    proc_root = fake_proc(tmp_path, pid_starts={77: 9001}, pidns=PIDNS, boot_id=BOOT)

    token = owner_token(77, proc_root=proc_root, hostname="box")

    assert token == OwnerToken(host="box", pid=77, start=9001, pidns=PIDNS, boot_id=BOOT, pgid=9000)
    assert OwnerToken.parse(str(token)) == token


def test_owner_token_defaults_to_this_hosts_name(tmp_path: Path) -> None:
    proc_root = fake_proc(tmp_path, pid_starts={77: 9001}, pidns=PIDNS, boot_id=BOOT)

    assert owner_token(77, proc_root=proc_root).host == socket.gethostname()


def test_an_unreadable_proc_gives_empty_fields_that_parse_as_unusable(tmp_path: Path) -> None:
    token = owner_token(77, proc_root=tmp_path, hostname="box")

    assert (token.start, token.pidns, token.boot_id, token.pgid) == (None, "", "", None)
    assert str(token) == "box/77////"
    assert OwnerToken.parse(str(token)) is None


# =============================================================================
# process_start
# =============================================================================


def test_process_start_reads_field_22_past_a_comm_with_spaces_and_parens(tmp_path: Path) -> None:
    proc_root = fake_proc(tmp_path, pid_starts={5: 123456}, pidns=PIDNS, boot_id=BOOT)

    assert process_start(5, proc_root=proc_root) == 123456


def test_process_start_of_a_missing_pid_is_none(tmp_path: Path) -> None:
    proc_root = fake_proc(tmp_path, pid_starts={5: 1}, pidns=PIDNS, boot_id=BOOT)

    assert process_start(6, proc_root=proc_root) is None


@pytest.mark.parametrize("stat", ["", "5 (x) S 1 2", "no parens at all", "5 (x) S " + " ".join(["q"] * 40)])
def test_process_start_of_garbage_stat_is_none(tmp_path: Path, stat: str) -> None:
    (tmp_path / "5").mkdir()
    (tmp_path / "5" / "stat").write_text(stat)

    assert process_start(5, proc_root=tmp_path) is None


def test_process_start_of_this_process_is_a_number() -> None:
    assert isinstance(process_start(os.getpid()), int)


def test_process_group_reads_field_5(tmp_path: Path) -> None:
    proc_root = fake_proc(tmp_path, pid_starts={5: 123456}, pidns=PIDNS, boot_id=BOOT)

    assert process_group(5, proc_root=proc_root) == 9000


# =============================================================================
# judge_owner
# =============================================================================


@pytest.mark.parametrize(
    ("kill", "start_of", "group_alive", "expected"),
    [
        pytest.param(
            killer({}),
            lambda _pid: None,
            lambda _pgid: False,
            Verdict(OwnerState.DEAD, "pid_gone"),
            id="pid-gone",
        ),
        pytest.param(
            raising_kill(PermissionError(1, "Operation not permitted")),
            lambda _pid: None,
            lambda _pgid: False,
            Verdict(OwnerState.ALIVE, "owner_alive"),
            id="permission-error",
        ),
        pytest.param(
            raising_kill(OSError(22, "Invalid argument")),
            lambda _pid: None,
            lambda _pgid: False,
            Verdict(OwnerState.UNKNOWN, "owner_unverifiable"),
            id="other-oserror",
        ),
        pytest.param(
            killer({1111: 500}),
            lambda _pid: 500,
            lambda _pgid: False,
            Verdict(OwnerState.ALIVE, "owner_alive"),
            id="same-start",
        ),
        pytest.param(
            killer({1111: 500}),
            lambda _pid: 501,
            lambda _pgid: False,
            Verdict(OwnerState.DEAD, "pid_reused"),
            id="pid-reused",
        ),
        pytest.param(
            killer({1111: 500}),
            lambda _pid: None,
            lambda _pgid: False,
            Verdict(OwnerState.ALIVE, "owner_alive"),
            id="start-unreadable",
        ),
    ],
)
def test_judge_owner_probes_a_comparable_owner(
    kill: Callable[[int, int], None],
    start_of: Callable[[int], int | None],
    group_alive: Callable[[int], bool | None],
    expected: Verdict,
) -> None:
    assert judge_owner(DEAD, here=HERE, kill=kill, start_of=start_of, group_alive=group_alive) == expected


def test_judge_owner_of_no_token_is_unknown() -> None:
    assert judge_owner(None, here=HERE, kill=never_kill) == Verdict(OwnerState.UNKNOWN, "no_token")


@pytest.mark.parametrize(
    ("group_alive", "expected"),
    [
        pytest.param(lambda _pgid: True, Verdict(OwnerState.ALIVE, "worker_alive"), id="worker-alive"),
        pytest.param(lambda _pgid: None, Verdict(OwnerState.UNKNOWN, "worker_unverifiable"), id="worker-unknown"),
    ],
)
def test_judge_owner_spares_a_dead_controller_when_its_worker_group_is_not_gone(
    group_alive: Callable[[int], bool | None], expected: Verdict
) -> None:
    assert judge_owner(DEAD, here=HERE, kill=killer({}), group_alive=group_alive) == expected


def test_judge_owner_spares_a_legacy_token_without_a_process_group() -> None:
    legacy = dataclasses.replace(DEAD, pgid=None)

    assert judge_owner(legacy, here=HERE, kill=killer({})) == Verdict(OwnerState.UNKNOWN, "worker_unverifiable")


@pytest.mark.parametrize(
    ("token", "here", "reason"),
    [
        pytest.param(dataclasses.replace(DEAD, host="elsewhere"), HERE, "other_host", id="host"),
        pytest.param(dataclasses.replace(DEAD, boot_id="other-boot"), HERE, "other_boot", id="boot-id"),
        pytest.param(dataclasses.replace(DEAD, pidns="pid:[1]"), HERE, "other_pid_namespace", id="pidns"),
        pytest.param(dataclasses.replace(DEAD, pidns=""), HERE, "no_token", id="token-empty-pidns"),
        pytest.param(dataclasses.replace(DEAD, boot_id=""), HERE, "no_token", id="token-empty-boot-id"),
        pytest.param(dataclasses.replace(DEAD, start=None), HERE, "no_token", id="token-no-start"),
        pytest.param(
            dataclasses.replace(DEAD, pidns=""), dataclasses.replace(HERE, pidns=""), "no_token", id="both-empty-pidns"
        ),
        pytest.param(DEAD, dataclasses.replace(HERE, pidns=""), "other_pid_namespace", id="here-empty-pidns"),
        pytest.param(DEAD, dataclasses.replace(HERE, boot_id=""), "other_boot", id="here-empty-boot-id"),
    ],
)
def test_judge_owner_never_probes_an_incomparable_owner(token: OwnerToken, here: OwnerToken, reason: str) -> None:
    assert judge_owner(token, here=here, kill=never_kill) == Verdict(OwnerState.UNKNOWN, reason)


# =============================================================================
# assert_not_shared
# =============================================================================


def test_the_guard_refuses_a_run_naming_the_shared_container() -> None:
    run = stale_run("pytest_old", names=("pytest_old-postgres-1", SHARED_DB_CONTAINER), labels=({}, {}))

    with pytest.raises(SharedContainerError, match="pytest_old"):
        assert_not_shared([run])


def test_the_guard_refuses_a_run_carrying_the_shared_database_label() -> None:
    run = stale_run("pytest_old", names=("pytest_old-postgres-1",), labels=({SHARED_DB_LABEL: "isekai-oracle"},))

    with pytest.raises(SharedContainerError, match="pytest_old"):
        assert_not_shared([run])


def test_the_guard_passes_an_ordinary_harness_run() -> None:
    labels = ({HARNESS_LABEL: HARNESS_LABEL_VALUE, COMPOSE_PROJECT_LABEL: "pytest_old"},)

    assert_not_shared([stale_run("pytest_old", names=("pytest_old-postgres-1",), labels=labels)])


# =============================================================================
# sweep_stale_runs
# =============================================================================


def test_no_docker_cli_skips_the_sweep_without_a_call() -> None:
    docker = FakeDocker()

    with capture_logs(LOGGER, logging.DEBUG) as records:
        removed = sweep_stale_runs(OWN_PROJECT, deps=make_deps(docker, docker_cli=None))

    assert removed == []
    assert docker.calls == []
    [skipped] = logged_named(records, "harness_sweep_skipped")
    assert skipped.levelno == logging.INFO
    assert extra_log_fields(skipped) == {"reason"}
    assert logged_text(skipped, "reason") == "no_docker_cli"


@pytest.mark.parametrize(
    ("environ", "reason"),
    [
        pytest.param({SWEEP_ENV: "1", "DOCKER_HOST": "tcp://10.0.0.5:2376"}, "remote_docker_host", id="tcp"),
        pytest.param({SWEEP_ENV: "1", "DOCKER_HOST": "ssh://box"}, "remote_docker_host", id="ssh"),
        pytest.param({SWEEP_ENV: "0"}, "disabled", id="disabled"),
        pytest.param({SWEEP_ENV: "0", "DOCKER_HOST": "tcp://10.0.0.5:2376"}, "disabled", id="disabled-first"),
    ],
)
def test_a_skipped_sweep_makes_no_docker_call(environ: dict[str, str], reason: str) -> None:
    docker = FakeDocker()

    with capture_logs(LOGGER, logging.DEBUG) as records:
        removed = sweep_stale_runs(OWN_PROJECT, deps=make_deps(docker, environ=environ))

    assert removed == []
    assert docker.calls == []
    [skipped] = logged_named(records, "harness_sweep_skipped")
    assert logged_text(skipped, "reason") == reason


def test_unset_setting_disables_destructive_cleanup() -> None:
    docker = scripted([harness_container("pytest_old", DEAD)])

    with capture_logs(LOGGER, logging.DEBUG) as records:
        removed = sweep_stale_runs(OWN_PROJECT, deps=make_deps(docker, environ={}))

    assert removed == []
    assert docker.calls == []
    [skipped] = logged_named(records, "harness_sweep_skipped")
    assert logged_text(skipped, "reason") == "disabled"


def test_explicit_zero_disables_destructive_cleanup() -> None:
    docker = scripted([harness_container("pytest_old", DEAD)])

    with capture_logs(LOGGER, logging.DEBUG) as records:
        removed = sweep_stale_runs(OWN_PROJECT, deps=make_deps(docker, environ={SWEEP_ENV: "0"}))

    assert removed == []
    assert docker.calls == []
    [skipped] = logged_named(records, "harness_sweep_skipped")
    assert logged_text(skipped, "reason") == "disabled"


@pytest.mark.parametrize(
    ("docker", "step", "error_class"),
    [
        pytest.param(
            FakeDocker({"ps": [completed(returncode=1, stderr="Cannot connect to the Docker daemon")]}),
            "list",
            "exit_1",
            id="ps-nonzero",
        ),
        pytest.param(
            FakeDocker({"ps": [FileNotFoundError(2, "docker")]}), "list", "FileNotFoundError", id="ps-oserror"
        ),
        pytest.param(
            FakeDocker({"ps": [subprocess.TimeoutExpired(["docker", "ps"], SWEEP_CALL_TIMEOUT_SECONDS)]}),
            "list",
            "TimeoutExpired",
            id="ps-timeout",
        ),
        pytest.param(
            FakeDocker({"ps": [completed("abc\n")], "inspect": [completed(returncode=1, stderr="No such object")]}),
            "inspect",
            "exit_1",
            id="inspect-nonzero",
        ),
        pytest.param(
            FakeDocker({"ps": [completed("abc\n")], "inspect": [completed("{not json")]}),
            "inspect",
            "JSONDecodeError",
            id="inspect-bad-json",
        ),
        pytest.param(
            FakeDocker({"ps": [completed("abc\n")], "inspect": [completed('{"Id": "abc"}')]}),
            "inspect",
            "unexpected_shape",
            id="inspect-not-a-list",
        ),
    ],
)
def test_a_failed_docker_call_fails_open(docker: FakeDocker, step: str, error_class: str) -> None:
    with capture_logs(LOGGER, logging.DEBUG) as records:
        removed = sweep_stale_runs(OWN_PROJECT, deps=make_deps(docker))

    assert removed == []
    assert docker.called("rm") == []
    [failed] = logged_named(records, "harness_sweep_failed")
    assert failed.levelno == logging.WARNING
    assert extra_log_fields(failed) == {"step", "error_class", "detail"}
    assert logged_text(failed, "step") == step
    assert logged_text(failed, "error_class") == error_class


def test_a_failure_detail_is_cut_to_200_characters() -> None:
    docker = FakeDocker({"ps": [completed(returncode=1, stderr="x" * 500)]})

    with capture_logs(LOGGER, logging.DEBUG) as records:
        sweep_stale_runs(OWN_PROJECT, deps=make_deps(docker))

    [failed] = logged_named(records, "harness_sweep_failed")
    assert logged_text(failed, "detail") == "x" * 200


def test_no_harness_container_makes_no_inspect() -> None:
    docker = FakeDocker({"ps": [completed("\n")]})

    assert sweep_stale_runs(OWN_PROJECT, deps=make_deps(docker)) == []
    assert [argv[1] for argv in docker.calls] == ["ps"]


def test_only_the_stale_project_is_removed_with_its_network() -> None:
    docker = scripted(
        [harness_container("pytest_old", DEAD), harness_container("pytest_live", LIVE)],
        network_ls=[completed("net123\n")],
    )

    removed = sweep_stale_runs(OWN_PROJECT, deps=make_deps(docker))

    assert removed == ["pytest_old"]
    assert docker.calls == [
        ["docker", "ps", "-a", "-q", "--filter", f"label={HARNESS_LABEL}={HARNESS_LABEL_VALUE}"],
        ["docker", "inspect", "pytest_old-id-1", "pytest_live-id-1"],
        ["docker", "rm", "--force", "--volumes", "pytest_old-id-1"],
        ["docker", "network", "ls", "-q", "--filter", f"label={COMPOSE_PROJECT_LABEL}=pytest_old"],
        ["docker", "network", "rm", "net123"],
    ]
    assert docker.timeouts == [SWEEP_CALL_TIMEOUT_SECONDS] * len(docker.calls)


def test_each_removed_project_is_logged_once_at_info_with_its_evidence() -> None:
    docker = scripted(
        [
            harness_container("pytest_b", DEAD, number=1),
            harness_container("pytest_b", DEAD, number=2),
            harness_container("pytest_a", DEAD),
        ],
        network_ls=[completed("net-a\n"), completed("")],
    )

    with capture_logs(LOGGER, logging.DEBUG) as records:
        removed = sweep_stale_runs(OWN_PROJECT, deps=make_deps(docker))

    assert removed == ["pytest_a", "pytest_b"]
    lines = {logged_text(record, "project"): record for record in logged_named(records, HARNESS_SWEEP_REMOVED)}
    assert set(lines) == {"pytest_a", "pytest_b"}
    for record in lines.values():
        assert record.levelno == logging.INFO
        assert extra_log_fields(record) == REMOVED_FIELDS
        assert logged_text(record, "owner") == str(DEAD)
        assert logged_text(record, "reason") == "pid_gone"
    assert lines["pytest_a"].__dict__["container_ids"] == ["pytest_a-id-1"]
    assert lines["pytest_a"].__dict__["networks_removed"] == ["net-a"]
    assert lines["pytest_b"].__dict__["container_ids"] == ["pytest_b-id-1", "pytest_b-id-2"]
    assert lines["pytest_b"].__dict__["container_names"] == ["pytest_b-postgres-1", "pytest_b-postgres-2"]
    assert lines["pytest_b"].__dict__["networks_removed"] == []


def test_a_reused_pid_is_removed_with_reason_pid_reused() -> None:
    reused = dataclasses.replace(LIVE, start=599)
    docker = scripted([harness_container("pytest_old", reused)])

    with capture_logs(LOGGER, logging.DEBUG) as records:
        removed = sweep_stale_runs(OWN_PROJECT, deps=make_deps(docker))

    assert removed == ["pytest_old"]
    [line] = logged_named(records, HARNESS_SWEEP_REMOVED)
    assert logged_text(line, "reason") == "pid_reused"


def test_one_failed_removal_does_not_stop_the_next_project() -> None:
    docker = scripted(
        [harness_container("pytest_a", DEAD), harness_container("pytest_b", DEAD)],
        rm=[completed(returncode=1, stderr="device or resource busy"), completed()],
    )

    with capture_logs(LOGGER, logging.DEBUG) as records:
        removed = sweep_stale_runs(OWN_PROJECT, deps=make_deps(docker))

    assert removed == ["pytest_b"]
    assert len(docker.called("rm")) == 2
    [failed] = logged_named(records, "harness_sweep_failed")
    assert logged_text(failed, "step") == "remove"
    assert logged_text(failed, "project") == "pytest_a"
    assert extra_log_fields(failed) == {"step", "error_class", "detail", "project"}


def test_a_failed_network_step_still_counts_the_project_removed() -> None:
    docker = scripted(
        [harness_container("pytest_a", DEAD)],
        network_ls=[completed("net-a\n")],
        network_rm=[completed(returncode=1, stderr="has active endpoints")],
    )

    with capture_logs(LOGGER, logging.DEBUG) as records:
        removed = sweep_stale_runs(OWN_PROJECT, deps=make_deps(docker))

    assert removed == ["pytest_a"]
    [failed] = logged_named(records, "harness_sweep_failed")
    assert logged_text(failed, "step") == "network_remove"
    [line] = logged_named(records, HARNESS_SWEEP_REMOVED)
    assert line.__dict__["networks_removed"] == []


def test_the_guard_wired_in_stops_every_removal() -> None:
    docker = scripted([harness_container("pytest_old", DEAD)])
    shared = stale_run("pytest_old", names=(SHARED_DB_CONTAINER,), labels=({},))
    selected_for: list[str] = []

    def select(
        inspected: Sequence[Mapping[str, object]],
        *,
        own_project: str,
        judge: Callable[[OwnerToken | None], Verdict],
    ) -> list[StaleRun]:
        assert len(inspected) == 1
        assert judge(None) == Verdict(OwnerState.UNKNOWN, "no_token")
        selected_for.append(own_project)
        return [shared]

    with capture_logs(LOGGER, logging.DEBUG) as records:
        removed = sweep_stale_runs(OWN_PROJECT, deps=dataclasses.replace(make_deps(docker), select=select))

    assert removed == []
    assert selected_for == [OWN_PROJECT]
    assert docker.called("rm") == []
    assert docker.called("network ls") == []
    [failed] = logged_named(records, "harness_sweep_failed")
    assert logged_text(failed, "step") == "guard"
    assert logged_text(failed, "error_class") == "SharedContainerError"


# =============================================================================
# start_services
# =============================================================================


class FakeExecutor:
    """A ``DockerComposeExecutor`` that records each subcommand and the owner env it ran under."""

    def __init__(self, log: list[str], *, fail_on: str | None = None) -> None:
        self.log = log
        self.owners: list[str | None] = []
        self._fail_on = fail_on

    def execute(self, subcommand: str) -> object:
        self.log.append(f"execute {subcommand}")
        self.owners.append(os.environ.get(OWNER_ENV))
        if subcommand == self._fail_on:
            error_msg = f"compose {subcommand} failed"
            raise RuntimeError(error_msg)
        return b""


def test_start_services_sweeps_before_the_first_setup_command(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv(OWNER_ENV, raising=False)
    log: list[str] = []
    containers = [harness_container("pytest_old", DEAD)]
    docker = FakeDocker(
        {"ps": [completed("pytest_old-id-1\n")], "inspect": [completed(json.dumps(containers))]},
        log=log,
    )
    executor = FakeExecutor(log)

    removed = start_services(
        executor,
        setup_commands=["up --build --wait", "ps"],
        own_project=OWN_PROJECT,
        owner=HERE,
        deps=make_deps(docker),
    )

    assert removed == ["pytest_old"]
    assert log == [
        "docker ps",
        "docker inspect",
        "docker rm",
        "docker network ls",
        "execute up --build --wait",
        "execute ps",
    ]
    assert executor.owners == [str(HERE), str(HERE)]
    assert OWNER_ENV not in os.environ


def test_start_services_runs_no_command_for_an_empty_setup(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv(OWNER_ENV, raising=False)
    log: list[str] = []
    executor = FakeExecutor(log)

    removed = start_services(
        executor,
        setup_commands=[],
        own_project=OWN_PROJECT,
        owner=HERE,
        deps=make_deps(FakeDocker({"ps": [completed("")]}, log=log)),
    )

    assert removed == []
    assert log == ["docker ps"]


def test_start_services_unsets_the_owner_env_when_a_setup_command_raises(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv(OWNER_ENV, raising=False)
    executor = FakeExecutor([], fail_on="up --build --wait")

    with pytest.raises(RuntimeError, match="compose up"):
        start_services(
            executor,
            setup_commands=["up --build --wait"],
            own_project=OWN_PROJECT,
            owner=HERE,
            deps=make_deps(FakeDocker()),
        )

    assert executor.owners == [str(HERE)]
    assert OWNER_ENV not in os.environ


def test_start_services_restores_an_owner_env_set_before_it(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv(OWNER_ENV, "outer")
    executor = FakeExecutor([])

    start_services(executor, setup_commands=["up"], own_project=OWN_PROJECT, owner=HERE, deps=make_deps(FakeDocker()))

    assert executor.owners == [str(HERE)]
    assert os.environ[OWNER_ENV] == "outer"


# =============================================================================
# Names
# =============================================================================

COMPOSE_PROJECT_NAME = re.compile(r"^[a-z0-9][a-z0-9_-]*$")


def test_a_project_name_is_a_valid_compose_name_unique_per_run() -> None:
    first = project_name("pytest-3", "ab12cd34")

    assert first == "pytest_pytest-3_ab12cd34"
    assert COMPOSE_PROJECT_NAME.match(first)
    assert first != project_name("pytest-3", "ab12cd35")


def test_a_project_name_folds_characters_compose_refuses() -> None:
    name = project_name("Pytest.3 X", "AB12cd34")

    assert name == "pytest_pytest-3-x_ab12cd34"
    assert COMPOSE_PROJECT_NAME.match(name)


def test_the_project_name_is_generated_once_under_the_lock(tmp_path: Path) -> None:
    made: list[str] = []

    def make() -> str:
        made.append("pytest_pytest-3_ab12cd34")
        return made[-1]

    first = read_or_create_project_name(tmp_path, make)
    second = read_or_create_project_name(tmp_path, make)

    assert first == second == "pytest_pytest-3_ab12cd34"
    assert made == ["pytest_pytest-3_ab12cd34"]
    assert (tmp_path / "docker_project_name.txt").read_text() == first


def test_the_controller_pid_is_this_process_in_master_mode_and_the_parent_in_a_worker() -> None:
    assert controller_pid("master") == os.getpid()
    assert controller_pid("gw0") == os.getppid()


# =============================================================================
# Compose file drift
# =============================================================================


def test_the_compose_file_declares_exactly_the_harness_labels() -> None:
    document = yaml.safe_load(COMPOSE_FILE.read_text())
    assert isinstance(document, dict)
    services = document["services"]
    assert isinstance(services, dict)
    postgres = services["postgres"]
    assert isinstance(postgres, dict)

    assert postgres["labels"] == {
        HARNESS_LABEL: HARNESS_LABEL_VALUE,
        OWNER_LABEL: f"${{{OWNER_ENV}:-}}",
    }
