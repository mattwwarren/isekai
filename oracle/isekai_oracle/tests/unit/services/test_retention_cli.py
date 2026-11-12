"""The retention command's argument parsing and its printed report (#210), no database.

The report is the operator's record of an irreversible delete, so its wording
and layout are pinned line by line here; the service tests own the counts.
"""

from __future__ import annotations

from datetime import UTC, datetime

import pytest

from isekai_oracle.models.vital_credit import VitalKind
from isekai_oracle.services import retention_cli
from isekai_oracle.services.retention_cli import _format_applied, _format_report, _parse_args, _resolve_older_than
from isekai_oracle.services.retention_service import PRUNABLE_ACTOR_PREFIXES, LivenessSource, PruneReport, StaleActor

CUTOFF = datetime(2026, 9, 5, 12, tzinfo=UTC)

LISTING_HEADER = (
    "  stale actor ids (id, newest timestamp across vital_credit, actor_progress, verb_proficiency and "
    "actor_event_window, table it came from):"
)


def _zero_vitals() -> dict[tuple[str, VitalKind], int]:
    return {(prefix, kind): 0 for prefix in PRUNABLE_ACTOR_PREFIXES for kind in VitalKind}


def _report(
    *,
    dry_run: bool = True,
    actors: int = 3,
    stale_actors: tuple[StaleActor, ...] | None = None,
    skipped: dict[str, int] | None = None,
) -> PruneReport:
    vitals = _zero_vitals()
    vitals[("enemy:", VitalKind.VITALITY)] = 2
    vitals[("enemy:", VitalKind.RESOLVE)] = 1
    vitals[("enemy:", VitalKind.CALM)] = 1
    listed = (
        stale_actors
        if stale_actors is not None
        else (
            StaleActor("enemy:room:0:0", datetime(2026, 8, 1, 9, 30, tzinfo=UTC), LivenessSource.ACTOR_PROGRESS),
            StaleActor("enemy:room:0:1", datetime(2026, 7, 30, tzinfo=UTC), LivenessSource.VITAL_CREDIT),
            StaleActor("npc:persona:1:0", datetime(2026, 8, 2, 10, tzinfo=UTC), LivenessSource.ACTOR_EVENT_WINDOW),
        )
    )
    return PruneReport(
        older_than_days=30,
        cutoff=CUTOFF,
        dry_run=dry_run,
        actors=actors,
        stale_actors=listed,
        actor_progress_by_prefix={"enemy:": 2, "npc:": 1},
        vital_credit_by_prefix_kind=vitals,
        skipped_by_prefix={"player:": 4} if skipped is None else skipped,
        deleted_actor_progress=None if dry_run else 3,
        deleted_vital_credit=None if dry_run else 4,
    )


class TestParseArgs:
    def test_prune_alone_is_a_dry_run_with_the_default_window(self) -> None:
        args = _parse_args(["prune"])

        assert args.command == "prune"
        assert args.older_than is None
        assert args.apply is False
        assert args.dry_run is False
        assert args.list_all is False

    def test_apply_is_its_own_flag(self) -> None:
        assert _parse_args(["prune", "--apply"]).apply is True

    def test_an_explicit_dry_run_is_accepted(self) -> None:
        args = _parse_args(["prune", "--dry-run"])

        assert args.dry_run is True
        assert args.apply is False

    def test_list_all(self) -> None:
        assert _parse_args(["prune", "--list-all"]).list_all is True

    def test_an_explicit_older_than_is_kept(self) -> None:
        assert _parse_args(["prune", "--older-than", "7"]).older_than == 7

    @pytest.mark.parametrize("value", ["0", "-5", "abc", "36501"])
    def test_an_invalid_older_than_exits_2(self, value: str) -> None:
        with pytest.raises(SystemExit) as exited:
            _parse_args(["prune", "--older-than", value])

        assert exited.value.code == 2

    @pytest.mark.parametrize(
        ("value", "message"), [("abc", "invalid integer: 'abc'"), ("0", "must be between 1 and 36500, got 0")]
    )
    def test_the_argument_error_names_the_problem(
        self, value: str, message: str, capsys: pytest.CaptureFixture[str]
    ) -> None:
        with pytest.raises(SystemExit):
            _parse_args(["prune", "--older-than", value])

        assert message in capsys.readouterr().err

    def test_apply_and_dry_run_together_exit_2(self) -> None:
        with pytest.raises(SystemExit) as exited:
            _parse_args(["prune", "--apply", "--dry-run"])

        assert exited.value.code == 2

    def test_a_missing_subcommand_exits_2(self) -> None:
        with pytest.raises(SystemExit) as exited:
            _parse_args([])

        assert exited.value.code == 2


class TestResolveOlderThan:
    def test_none_is_the_default(self) -> None:
        assert _resolve_older_than(None) == (30, "default")

    def test_thirty_passed_explicitly_is_still_explicit(self) -> None:
        assert _resolve_older_than(30) == (30, "explicit")

    def test_any_other_value_is_explicit(self) -> None:
        assert _resolve_older_than(7) == (7, "explicit")


class TestFormatReport:
    def test_the_dry_run_report(self) -> None:
        assert _format_report(_report(), "default").splitlines() == [
            "retention prune: DRY RUN, nothing deleted (add --apply to delete)",
            "  older than:  30 days (default)",
            "  cutoff:      2026-09-05T12:00:00+00:00",
            "  stale actors (enemy:, npc:): 3",
            "  actor_progress rows matched, by prefix:",
            "    enemy:  2",
            "    npc:    1",
            "  vital_credit rows matched, by prefix and kind:",
            "    enemy:  vitality=2 resolve=1 luck=0 calm=1 body=0 mana=0",
            "    npc:    vitality=0 resolve=0 luck=0 calm=0 body=0 mana=0",
            "  skipped, idle but not enemy:/npc: (never deleted):",
            "    player:  4",
            LISTING_HEADER,
            "    enemy:room:0:0   2026-08-01T09:30:00+00:00  actor_progress",
            "    enemy:room:0:1   2026-07-30T00:00:00+00:00  vital_credit",
            "    npc:persona:1:0  2026-08-02T10:00:00+00:00  actor_event_window",
        ]

    def test_an_explicit_window_says_so(self) -> None:
        assert "  older than:  30 days (explicit)" in _format_report(_report(), "explicit").splitlines()

    def test_every_kind_is_shown_even_at_zero(self) -> None:
        assert (
            "    npc:    vitality=0 resolve=0 luck=0 calm=0 body=0 mana=0"
            in _format_report(_report(), "default").splitlines()
        )

    def test_skipped_prefixes_are_sorted_and_aligned(self) -> None:
        lines = _format_report(_report(skipped={"player:": 4, "actor:": 1, "(none)": 2}), "default").splitlines()

        start = lines.index("  skipped, idle but not enemy:/npc: (never deleted):")
        assert lines[start + 1 : start + 4] == ["    (none)   2", "    actor:   1", "    player:  4"]

    def test_no_skipped_ids_is_one_line(self) -> None:
        lines = _format_report(_report(skipped={}), "default").splitlines()

        assert "  skipped, idle but not enemy:/npc: (never deleted): none" in lines
        assert "  skipped, idle but not enemy:/npc: (never deleted):" not in lines

    def test_no_stale_actors_is_one_line(self) -> None:
        lines = _format_report(_report(actors=0, stale_actors=()), "default").splitlines()

        assert lines[-1] == "  stale actor ids: none"
        assert LISTING_HEADER not in lines

    def test_a_complete_listing_has_no_footer(self) -> None:
        lines = _format_report(_report(), "default").splitlines()

        assert not any(line.startswith("  showing ") for line in lines)

    def test_a_truncated_listing_says_how_much_is_missing(self) -> None:
        listed = tuple(
            StaleActor(f"enemy:bulk:{index:04d}", datetime(2026, 8, 1, tzinfo=UTC), LivenessSource.ACTOR_PROGRESS)
            for index in range(200)
        )

        lines = _format_report(_report(actors=1234, stale_actors=listed), "default").splitlines()

        assert lines[-1] == "  showing 200 of 1234 stale actors; add --list-all to see the rest"
        assert lines[-2] == "    enemy:bulk:0199  2026-08-01T00:00:00+00:00  actor_progress"

    def test_an_apply_report_says_it_is_deleting(self) -> None:
        lines = _format_report(_report(dry_run=False), "default").splitlines()

        assert lines[0] == "retention prune: APPLY, deleting the rows below"


class TestFormatApplied:
    def test_it_reports_both_deleted_counts(self) -> None:
        assert _format_applied(_report(dry_run=False)).splitlines() == [
            "retention prune: APPLIED",
            "  deleted actor_progress rows: 3",
            "  deleted vital_credit rows:   4",
        ]


def test_the_cli_logger_is_named_inside_the_oracle_hierarchy() -> None:
    """``__name__`` is ``"__main__"`` under ``python -m``, outside the logger ``configure_logging`` sets a level on."""
    assert retention_cli.LOGGER.name == "isekai_oracle.services.retention_cli"
