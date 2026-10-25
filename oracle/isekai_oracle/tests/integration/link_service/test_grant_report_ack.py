"""The link's grant-delivery bookkeeping (#786): acks, ``grant_report`` frames, unreported grants
and the degraded-hello cap.

Integration rather than unit because every step is a write:
``tests/unit/conftest`` refuses a database session.
"""

from __future__ import annotations

import logging
from collections.abc import Callable

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.link_report import GrantReportPayload
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.core.metrics import link_grant_reports_total, link_grants_undeliverable_total
from isekai_oracle.services import link_service
from isekai_oracle.tests.helpers.logs import logged_extra_fields, logged_named, logged_number, logged_text
from isekai_oracle.tests.helpers.mining import MINED_MOTIF_ID, mined_motif_document
from isekai_oracle.tests.integration.link_service.conftest import CROWD
from isekai_oracle.tests.integration.support.grant_reports import counter_value
from isekai_oracle.tests.integration.support.link_frames import LinkLogs
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory, MinedMotifRowFactory

# --- #786: a grant counts as delivered only when the game reports it applied ---------------------------------

TRACKED = "skill:tracked"
OTHER = "skill:other"
UNDELIVERABLE = "link_grant_undeliverable"
REFUSED = "link_grant_refused"
IGNORED = "link_grant_report_ignored"
CONFIRMED = "link_grant_confirmed"
UNRESOLVED = "link_grant_motif_unresolved"
STRIPPED = link_service.DEGRADED_MOTIF_STRIPPED
UNRESOLVED_REASON = link_service.DEGRADED_MOTIF_UNRESOLVED
WORLD = settings.world_id
HELLO = link_service.DispatchInfo(hello_attempt=True)
"""A complete dispatch made on the hello path to a connection that hosts the actor, in ack mode."""
CAPABLE = link_service.DispatchInfo(awaiting_report=True)
"""A complete dispatch to a game that declared ``grant_report``, made on an event reply."""
CAPABLE_HELLO = link_service.DispatchInfo(awaiting_report=True, hello_attempt=True)


def _attempts(actor: str, skill_id: str) -> link_service.GrantAttempts | None:
    return link_service._STATE.delivery[actor].attempts.get(skill_id)


def _hello_resends(actor: str, skill_id: str) -> int:
    attempts = _attempts(actor, skill_id)
    assert attempts is not None
    return attempts.hello_resends


def _reason(actor: str, skill_id: str) -> str | None:
    attempts = _attempts(actor, skill_id)
    assert attempts is not None
    return attempts.reason


def _dispatch(actor: str, skill_id: str, dispatch: link_service.DispatchInfo | None = None) -> int:
    seq = link_service.next_seq()
    link_service.record_dispatch(actor, seq, skill_id, dispatch)
    return seq


def _report(actor: str, skill_id: str, grant_seq: int, reason: str | None = None) -> GrantReportPayload:
    if reason is None:
        return GrantReportPayload.model_validate(
            {"actor": actor, "skill_id": skill_id, "grant_seq": grant_seq, "outcome": "applied"}
        )
    return GrantReportPayload.model_validate(
        {"actor": actor, "skill_id": skill_id, "grant_seq": grant_seq, "outcome": "refused", "reason": reason}
    )


def _reports(outcome: str, disposition: str) -> float:
    return counter_value(link_grant_reports_total, world=WORLD, outcome=outcome, disposition=disposition)


def _undeliverable(reason: str) -> float:
    return counter_value(link_grants_undeliverable_total, world=WORLD, reason=reason)


async def _owed_ids(session: AsyncSession, actor: str, *, dispatched: bool = True) -> list[str]:
    grants = (
        await link_service.undelivered_grants(session, [actor])
        if dispatched
        else await link_service.undispatched_grants(session, [actor])
    )
    return [grant.skill.id for grant in grants]


def _to_the_cap(actor: str, skill_id: str, dispatch: link_service.DispatchInfo) -> None:
    """``MAX_DEGRADED_HELLOS`` allowed hello dispatches of ``skill_id``, each checked first as ``send_grants`` does."""
    for _hello in range(link_service.MAX_DEGRADED_HELLOS):
        assert link_service.grant_send_allowed(actor, skill_id, dispatch.degraded)
        _dispatch(actor, skill_id, dispatch)


class TestTheAckPathIsUnchanged:
    async def test_a_plain_dispatch_and_its_ack_are_final(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, link_logs: LinkLogs
    ) -> None:
        await grant_skill(actor, id=TRACKED, motif_id=CROWD)
        seq = _dispatch(actor, TRACKED)

        link_service.apply_ack(seq, [actor])

        assert await _owed_ids(session, actor) == []
        (confirmed,) = logged_named(link_logs.dispatch, CONFIRMED)
        assert confirmed.__dict__["via"] == "ack"
        assert confirmed.__dict__["degraded"] is None
        assert logged_number(confirmed, "watermark") == seq
        (dispatched,) = logged_named(link_logs.dispatch, "link_grant_dispatched")
        assert dispatched.__dict__["degraded"] is None
        assert dispatched.__dict__["awaiting_report"] is False

    async def test_a_degraded_dispatch_stays_owed_through_its_ack(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, link_logs: LinkLogs
    ) -> None:
        await grant_skill(actor, id=TRACKED, motif_id=CROWD)
        seq = _dispatch(actor, TRACKED, link_service.DispatchInfo(degraded=STRIPPED))

        link_service.apply_ack(seq, [actor])

        assert await _owed_ids(session, actor) == [TRACKED]
        assert await _owed_ids(session, actor, dispatched=False) == [], "a tracked item goes out only at a hello"
        (confirmed,) = logged_named(link_logs.dispatch, CONFIRMED)
        assert confirmed.__dict__["degraded"] == STRIPPED
        assert _reason(actor, TRACKED) == STRIPPED

        complete = _dispatch(actor, TRACKED, HELLO)
        link_service.apply_ack(complete, [actor])

        assert await _owed_ids(session, actor) == []
        assert _attempts(actor, TRACKED) is None

    async def test_a_degraded_grant_does_not_block_a_later_grants_delivery(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        """R2 test A: nothing pins the watermark; the later grant is final and the degraded one alone stays owed."""
        await grant_skill(actor, id=TRACKED, motif_id=CROWD)
        await grant_skill(actor, id=OTHER, motif_id=CROWD)
        _dispatch(actor, TRACKED, link_service.DispatchInfo(degraded=UNRESOLVED_REASON))
        later = _dispatch(actor, OTHER)

        link_service.apply_ack(later, [actor])

        assert await _owed_ids(session, actor) == [TRACKED]

    async def test_a_refused_grant_does_not_block_a_later_grants_delivery(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id=TRACKED, motif_id=CROWD)
        await grant_skill(actor, id=OTHER, motif_id=CROWD)
        refused = _dispatch(actor, TRACKED, CAPABLE)
        link_service.apply_grant_report(_report(actor, TRACKED, refused, "frame_invalid"), hosted=True, declared=True)
        later = _dispatch(actor, OTHER)

        link_service.apply_ack(later, [actor])

        assert await _owed_ids(session, actor) == [TRACKED]

    async def test_an_ack_cannot_settle_a_capable_dispatch(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        """The headline loss: a cumulative ack covers a frame the game may have refused, so it settles nothing here."""
        await grant_skill(actor, id=TRACKED, motif_id=CROWD)
        seq = _dispatch(actor, TRACKED, CAPABLE)

        link_service.apply_ack(seq, [actor])

        assert await _owed_ids(session, actor) == [TRACKED]
        assert link_service._STATE.delivery[actor].pending == {seq: TRACKED}


class TestTheCap:
    def test_only_hello_dispatches_count_and_the_check_blocks_at_the_cap(self, actor: str) -> None:
        degraded = link_service.DispatchInfo(degraded=STRIPPED, hello_attempt=True)
        allowed = []
        for count in range(link_service.MAX_DEGRADED_HELLOS + 1):
            delivery = link_service._STATE.delivery.get(actor)
            at_cap = delivery is not None and link_service._at_cap(delivery, TRACKED)
            allowed.append(link_service.grant_send_allowed(actor, TRACKED, STRIPPED))
            assert at_cap is not allowed[-1], f"_at_cap disagrees with the check at {count}"
            if allowed[-1]:
                _dispatch(actor, TRACKED, degraded)

        assert allowed == [True, True, True, False]
        assert _hello_resends(actor, TRACKED) == link_service.MAX_DEGRADED_HELLOS

    def test_a_complete_item_with_no_failure_never_blocks(self, actor: str) -> None:
        for _hello in range(link_service.MAX_DEGRADED_HELLOS + 3):
            assert link_service.grant_send_allowed(actor, TRACKED, None)
            _dispatch(actor, TRACKED, HELLO)

        assert _reason(actor, TRACKED) is None

    def test_non_hello_dispatches_never_advance_the_count(self, actor: str) -> None:
        """R5: an event reply, a pick reply or an unhosted hello dispatch passes ``hello_attempt=False``."""
        for _dispatched in range(5):
            assert link_service.grant_send_allowed(actor, TRACKED, STRIPPED)
            _dispatch(actor, TRACKED, link_service.DispatchInfo(degraded=STRIPPED))

        assert _hello_resends(actor, TRACKED) == 0
        assert link_service.grant_send_allowed(actor, TRACKED, STRIPPED)

    def test_a_refused_report_leaves_the_count_alone(self, actor: str) -> None:
        _dispatch(actor, TRACKED, CAPABLE_HELLO)
        seq = _dispatch(actor, TRACKED, CAPABLE_HELLO)
        before = _hello_resends(actor, TRACKED)

        link_service.apply_grant_report(_report(actor, TRACKED, seq, "motif_refused"), hosted=True, declared=True)

        assert _hello_resends(actor, TRACKED) == before == 2
        assert _reason(actor, TRACKED) == link_service.REASON_REFUSED

    def test_the_cap_logs_once_counts_once_and_rearms_only_on_reset(self, actor: str, link_logs: LinkLogs) -> None:
        """R2 test B at the service, and the once-per-lifecycle rule (R5)."""
        _to_the_cap(actor, TRACKED, link_service.DispatchInfo(degraded=STRIPPED, hello_attempt=True))
        before = _undeliverable(STRIPPED)

        assert not link_service.grant_send_allowed(actor, TRACKED, STRIPPED)
        assert not link_service.grant_send_allowed(actor, TRACKED, STRIPPED)
        assert not link_service.grant_send_allowed(actor, TRACKED, STRIPPED)

        (line,) = logged_named(link_logs.dispatch, UNDELIVERABLE)
        assert line.levelno == logging.WARNING
        assert logged_extra_fields(line) == {"actor", "skill_id", "reason", "hello_resends"}
        assert set(get_logging_context()) <= set(line.__dict__)
        assert logged_text(line, "actor") == actor
        assert logged_text(line, "skill_id") == TRACKED
        assert logged_text(line, "reason") == STRIPPED
        assert logged_number(line, "hello_resends") == link_service.MAX_DEGRADED_HELLOS
        assert _undeliverable(STRIPPED) == before + 1

        link_service.reset()
        _to_the_cap(actor, TRACKED, link_service.DispatchInfo(degraded=STRIPPED, hello_attempt=True))
        assert not link_service.grant_send_allowed(actor, TRACKED, STRIPPED)

        assert len(logged_named(link_logs.dispatch, UNDELIVERABLE)) == 2
        assert _undeliverable(STRIPPED) == before + 2


class TestReports:
    def test_an_applied_report_settles_a_complete_dispatch(self, actor: str, link_logs: LinkLogs) -> None:
        seq = _dispatch(actor, TRACKED, CAPABLE)
        before = _reports("applied", "settled")

        disposition = link_service.apply_grant_report(_report(actor, TRACKED, seq), hosted=True, declared=True)

        assert disposition == link_service.REPORT_SETTLED
        assert TRACKED in link_service._STATE.delivery[actor].sent_skill_ids
        assert _attempts(actor, TRACKED) is None
        (confirmed,) = logged_named(link_logs.dispatch, CONFIRMED)
        assert confirmed.__dict__["via"] == "report"
        assert confirmed.__dict__["watermark"] is None
        assert _reports("applied", "settled") == before + 1

    def test_an_applied_report_on_a_degraded_dispatch_keeps_it_owed(self, actor: str) -> None:
        seq = _dispatch(actor, TRACKED, link_service.DispatchInfo(degraded=UNRESOLVED_REASON, awaiting_report=True))
        before = _reports("applied", "kept_owed")

        disposition = link_service.apply_grant_report(_report(actor, TRACKED, seq), hosted=True, declared=True)

        assert disposition == link_service.REPORT_KEPT_OWED
        assert TRACKED not in link_service._STATE.delivery[actor].sent_skill_ids
        assert _reason(actor, TRACKED) == UNRESOLVED_REASON
        assert _reports("applied", "kept_owed") == before + 1

    def test_a_refused_report_keeps_it_owed_and_warns(self, actor: str, link_logs: LinkLogs) -> None:
        seq = _dispatch(actor, TRACKED, CAPABLE_HELLO)
        before = _reports("refused", "kept_owed")

        disposition = link_service.apply_grant_report(
            _report(actor, TRACKED, seq, "frame_invalid"), hosted=True, declared=True
        )

        assert disposition == link_service.REPORT_KEPT_OWED
        assert link_service._STATE.delivery[actor].pending == {}
        assert _hello_resends(actor, TRACKED) == 1
        (line,) = logged_named(link_logs.dispatch, REFUSED)
        assert line.levelno == logging.WARNING
        assert logged_extra_fields(line) == {"actor", "skill_id", "grant_seq", "reason", "hello_resends"}
        assert set(get_logging_context()) <= set(line.__dict__)
        assert logged_text(line, "reason") == "frame_invalid"
        assert logged_number(line, "grant_seq") == seq
        assert logged_number(line, "hello_resends") == 1
        assert _reports("refused", "kept_owed") == before + 1

    @pytest.mark.parametrize("reason", [None, "apply_failed"], ids=["applied", "refused"])
    def test_a_report_from_a_connection_that_does_not_host_the_actor_changes_nothing(
        self, actor: str, link_logs: LinkLogs, reason: str | None
    ) -> None:
        seq = _dispatch(actor, TRACKED, CAPABLE)
        outcome = "applied" if reason is None else "refused"
        before = _reports(outcome, "wrong_host")

        disposition = link_service.apply_grant_report(
            _report(actor, TRACKED, seq, reason), hosted=False, declared=True
        )

        assert disposition == link_service.REPORT_WRONG_HOST
        assert link_service._STATE.delivery[actor].pending == {seq: TRACKED}
        assert _reason(actor, TRACKED) is None
        assert logged_named(link_logs.dispatch, REFUSED) == []
        (line,) = logged_named(link_logs.dispatch, IGNORED)
        assert line.levelno == logging.INFO
        assert logged_extra_fields(line) == {"actor", "skill_id", "grant_seq", "outcome", "disposition"}
        assert set(get_logging_context()) <= set(line.__dict__)
        assert logged_text(line, "disposition") == "wrong_host"
        assert _reports(outcome, "wrong_host") == before + 1

    def test_a_report_that_matches_nothing_is_unmatched(self, actor: str) -> None:
        old = _dispatch(actor, TRACKED, CAPABLE)
        current = _dispatch(actor, TRACKED, CAPABLE)
        before = _reports("applied", "unmatched")

        wrong_seq = link_service.apply_grant_report(_report(actor, TRACKED, current + 50), hosted=True, declared=True)
        superseded = link_service.apply_grant_report(_report(actor, TRACKED, old), hosted=True, declared=True)
        wrong_skill = link_service.apply_grant_report(_report(actor, OTHER, current), hosted=True, declared=True)
        stranger = link_service.apply_grant_report(
            _report("player:nobody", TRACKED, current), hosted=True, declared=True
        )
        link_service.reset()
        restarted = link_service.apply_grant_report(_report(actor, TRACKED, current), hosted=True, declared=True)

        assert [wrong_seq, superseded, wrong_skill, stranger, restarted] == [link_service.REPORT_UNMATCHED] * 5
        assert _reports("applied", "unmatched") == before + 5
        assert "player:nobody" not in link_service._STATE.delivery

    def test_a_report_on_an_ack_mode_dispatch_is_unmatched(self, actor: str) -> None:
        seq = _dispatch(actor, TRACKED)

        disposition = link_service.apply_grant_report(_report(actor, TRACKED, seq), hosted=True, declared=True)

        assert disposition == link_service.REPORT_UNMATCHED
        assert link_service._STATE.delivery[actor].pending == {seq: TRACKED}

    def test_a_report_from_a_socket_that_never_declared_is_undeclared(self, actor: str) -> None:
        seq = _dispatch(actor, TRACKED, CAPABLE)
        before = _reports("refused", "undeclared")

        disposition = link_service.apply_grant_report(
            _report(actor, TRACKED, seq, "frame_invalid"), hosted=True, declared=False
        )

        assert disposition == link_service.REPORT_UNDECLARED
        assert link_service._STATE.delivery[actor].pending == {seq: TRACKED}
        assert _reason(actor, TRACKED) is None
        assert _reports("refused", "undeclared") == before + 1

    def test_a_replayed_refusal_counts_once(self, actor: str, link_logs: LinkLogs) -> None:
        seq = _dispatch(actor, TRACKED, CAPABLE)
        kept_before = _reports("refused", "kept_owed")
        unmatched_before = _reports("refused", "unmatched")
        report = _report(actor, TRACKED, seq, "motif_refused")

        first = link_service.apply_grant_report(report, hosted=True, declared=True)
        replay = link_service.apply_grant_report(report, hosted=True, declared=True)

        assert (first, replay) == (link_service.REPORT_KEPT_OWED, link_service.REPORT_UNMATCHED)
        assert _reports("refused", "kept_owed") == kept_before + 1
        assert _reports("refused", "unmatched") == unmatched_before + 1
        assert len(logged_named(link_logs.dispatch, REFUSED)) == 1


class TestUnreported:
    def test_a_capable_dispatch_with_no_report_is_flagged_at_the_next_hello_and_capped(self, actor: str) -> None:
        assert link_service.grant_send_allowed(actor, TRACKED, None)
        _dispatch(actor, TRACKED, CAPABLE_HELLO)
        assert _reason(actor, TRACKED) is None

        assert link_service.grant_send_allowed(actor, TRACKED, None)
        assert _reason(actor, TRACKED) == link_service.REASON_UNREPORTED
        _dispatch(actor, TRACKED, CAPABLE_HELLO)
        assert link_service.grant_send_allowed(actor, TRACKED, None)
        _dispatch(actor, TRACKED, CAPABLE_HELLO)

        assert not link_service.grant_send_allowed(actor, TRACKED, None)

    def test_a_degraded_dispatch_keeps_its_own_reason(self, actor: str) -> None:
        _dispatch(
            actor, TRACKED, link_service.DispatchInfo(degraded=STRIPPED, awaiting_report=True, hello_attempt=True)
        )

        assert link_service.grant_send_allowed(actor, TRACKED, STRIPPED)
        assert _reason(actor, TRACKED) == STRIPPED

    def test_an_undeliverable_degraded_items_unreported_retry_is_not_retried_again(self, actor: str) -> None:
        _to_the_cap(actor, TRACKED, link_service.DispatchInfo(degraded=STRIPPED, hello_attempt=True))
        assert not link_service.grant_send_allowed(actor, TRACKED, STRIPPED)

        assert link_service.grant_send_allowed(actor, TRACKED, None), "the document can now go whole"
        _dispatch(actor, TRACKED, CAPABLE_HELLO)

        assert not link_service.grant_send_allowed(actor, TRACKED, None)
        assert _reason(actor, TRACKED) == link_service.REASON_UNREPORTED
        assert not link_service.grant_send_allowed(actor, TRACKED, None)


class TestRetryAfterTheCap:
    def test_an_undeliverable_stripped_item_is_retried_only_when_it_can_go_whole(self, actor: str) -> None:
        _to_the_cap(actor, TRACKED, link_service.DispatchInfo(degraded=STRIPPED, hello_attempt=True))
        assert not link_service.grant_send_allowed(actor, TRACKED, STRIPPED)

        assert not link_service.grant_send_allowed(actor, TRACKED, STRIPPED)
        assert link_service.grant_send_allowed(actor, TRACKED, None)

    def test_an_undeliverable_refused_item_is_never_retried(self, actor: str, link_logs: LinkLogs) -> None:
        for _hello in range(link_service.MAX_DEGRADED_HELLOS):
            assert link_service.grant_send_allowed(actor, TRACKED, None)
            seq = _dispatch(actor, TRACKED, CAPABLE_HELLO)
            link_service.apply_grant_report(_report(actor, TRACKED, seq, "motif_refused"), hosted=True, declared=True)

        assert not link_service.grant_send_allowed(actor, TRACKED, None)
        assert not link_service.grant_send_allowed(actor, TRACKED, None)
        (line,) = logged_named(link_logs.dispatch, UNDELIVERABLE)
        assert logged_text(line, "reason") == link_service.REASON_REFUSED


class TestGrantsMarkAndQuiet:
    async def test_an_unresolved_mined_trigger_is_marked_and_a_resolved_one_is_not(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        bare, whole = actor_factory(), actor_factory()
        await grant_skill(bare, id=TRACKED, motif_id=MINED_MOTIF_ID)
        # Resolved by motif id, not by actor: the bare grant is read before any row exists.
        (unresolved,) = await link_service.undelivered_grants(session, [bare])
        await mined_motif_row(whole, mined_motif_document())
        await grant_skill(whole, id=OTHER, motif_id=MINED_MOTIF_ID)
        await grant_skill(whole, id="skill:shipped", motif_id=CROWD)

        resolved = await link_service.undelivered_grants(session, [whole])

        assert unresolved.degraded == UNRESOLVED_REASON
        assert unresolved.motif is None
        assert [(grant.skill.id, grant.degraded) for grant in resolved] == [(OTHER, None), ("skill:shipped", None)]

    async def test_a_tracked_item_is_left_for_the_hello(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        row = await grant_skill(actor, id=TRACKED, motif_id=CROWD)
        seq = _dispatch(actor, TRACKED, CAPABLE)
        link_service.apply_grant_report(_report(actor, TRACKED, seq, "apply_failed"), hosted=True, declared=True)

        assert await link_service.undispatched_grants(session, [actor]) == []
        (grant,) = await link_service.undelivered_grants(session, [actor])
        assert grant == link_service.OwedGrant(actor, Skill.model_validate(row.skill_json))

    async def test_the_unresolved_warning_stops_at_the_cap_while_resolution_goes_on(
        self,
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        mined_motif_row: MinedMotifRowFactory,
        link_logs: LinkLogs,
    ) -> None:
        """R5: ``link_grant_motif_unresolved`` is logged per send below the cap, and never at or after it."""
        await grant_skill(actor, id=TRACKED, motif_id=MINED_MOTIF_ID)
        unresolved = link_service.DispatchInfo(degraded=UNRESOLVED_REASON, hello_attempt=True)
        for hello in range(link_service.MAX_DEGRADED_HELLOS):
            await link_service.undelivered_grants(session, [actor])
            assert len(logged_named(link_logs.dispatch, UNRESOLVED)) == hello + 1
            assert link_service.grant_send_allowed(actor, TRACKED, UNRESOLVED_REASON)
            _dispatch(actor, TRACKED, unresolved)

        (at_cap,) = await link_service.undelivered_grants(session, [actor])
        assert not link_service.grant_send_allowed(actor, TRACKED, at_cap.degraded)
        await link_service.undelivered_grants(session, [actor])

        assert len(logged_named(link_logs.dispatch, UNRESOLVED)) == link_service.MAX_DEGRADED_HELLOS
        assert len(logged_named(link_logs.dispatch, UNDELIVERABLE)) == 1

        await mined_motif_row(actor, mined_motif_document())
        (whole,) = await link_service.undelivered_grants(session, [actor])

        assert whole.motif is not None
        assert whole.degraded is None
        assert link_service.grant_send_allowed(actor, TRACKED, whole.degraded)
