"""One socket's view of what its game can read, and the gate on what is sent to it (RFC 0012 proposal, #739).

``GameCapabilities`` holds the capabilities the game declared on its latest
``hello``. A grant or an offer candidate whose skill carries a ``shape`` is
withheld unless the game declared ``shape_effect``; each withheld one is logged
once per ``(surface, skill_id)`` for the socket's lifetime, and never closes it.

A grant carrying the document of its mined trigger (#781) is held until the
socket's first ``hello``, sent without the document to a game whose hello did
not list ``mined_motif``, and sent whole to one that did.

A refresh's ``skills`` (#784) reaches only a game that listed
``skill_proficiency``; for any other game, before its first ``hello``
included, every entry is withheld and logged once per skill per socket.

A refresh's ``skill_xp`` (RFC 0017 A2) reaches only a game that listed
``skill_xp``; for any other game the report is withheld, and the withhold is
logged once per socket with no skill id.

A grant stripped of its document is marked ``motif_stripped`` so it stays
owed (#786), and ``reports_grants`` says whether the game declared
``grant_report``, the one member the oracle never lists back.
"""

from __future__ import annotations

import logging
from collections.abc import Iterator

import pytest

from isekai_oracle.api import link_capabilities
from isekai_oracle.api.link_capabilities import (
    OFFER_ENTRIES_SURFACE,
    OFFER_UPGRADE_SURFACE,
    ORACLE_ADVERTISES,
    SKILL_PROFICIENCY_SURFACE,
    SKILL_XP_SURFACE,
    FilteredOffer,
    GameCapabilities,
    skill_needs,
)
from isekai_oracle.contract.link_capability import (
    CAPABILITY_GRANT_REPORT,
    CAPABILITY_MINED_MOTIF,
    CAPABILITY_OFFER_ENTRIES,
    CAPABILITY_OFFER_UPGRADE,
    CAPABILITY_SHAPE_EFFECT,
    CAPABILITY_SKILL_PROFICIENCY,
    CAPABILITY_SKILL_XP,
    CAPABILITY_WORLD_SHAPED,
    Capability,
)
from isekai_oracle.contract.link_growth import SkillXp
from isekai_oracle.contract.link_offer import EvolveUpgrade, FuseUpgrade, OfferCandidate
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.motifs.compiler import AnyMotif, compile_motif
from isekai_oracle.services.link_service import DEGRADED_MOTIF_STRIPPED, OwedGrant
from isekai_oracle.tests.helpers.effects import make_aura, make_shape, make_simple, make_skill
from isekai_oracle.tests.helpers.logs import capture_logs, logged_extra_fields, logged_named, logged_text
from isekai_oracle.tests.helpers.mining import MINED_MOTIF_ID, mined_motif_document

WORLD = "world-1"
ACTOR = "player:1"
WITHHELD = "link_capability_withheld"
WITHHELD_FIELDS = {"world", "surface", "actor", "skill_id", "needs"}


def _shape_skill(skill_id: str = "skill:shape") -> Skill:
    return make_skill([make_shape()], id=skill_id)


def _plain_skill(skill_id: str = "skill:plain") -> Skill:
    return make_skill([make_simple()], id=skill_id)


def _mined_skill(skill_id: str = "skill:mined") -> Skill:
    return make_skill([make_simple()], id=skill_id, trigger=MINED_MOTIF_ID)


def _mined_motif() -> AnyMotif:
    return compile_motif(mined_motif_document()).motif


def _mined_grant(skill_id: str = "skill:mined") -> OwedGrant:
    return OwedGrant(ACTOR, _mined_skill(skill_id), _mined_motif())


@pytest.fixture
def records() -> Iterator[list[logging.LogRecord]]:
    with capture_logs(logging.getLogger(link_capabilities.__name__), logging.INFO) as captured:
        yield captured


def test_the_oracle_advertises_that_it_reads_world_shaped() -> None:
    assert ORACLE_ADVERTISES == (CAPABILITY_WORLD_SHAPED,)


def test_skill_needs_names_shape_effect_for_a_skill_carrying_a_shape() -> None:
    assert skill_needs(_shape_skill()) == CAPABILITY_SHAPE_EFFECT
    assert skill_needs(make_skill([make_simple(), make_shape()])) == CAPABILITY_SHAPE_EFFECT
    assert skill_needs(_plain_skill()) is None
    assert skill_needs(make_skill([make_aura()])) is None


def test_the_reply_is_absent_until_the_game_sends_the_field() -> None:
    capabilities = GameCapabilities(WORLD)

    assert capabilities.reply() is None
    capabilities.declare(None)
    assert capabilities.reply() is None


def test_the_reply_lists_what_the_oracle_reads_once_the_game_sends_the_field() -> None:
    capabilities = GameCapabilities(WORLD)

    capabilities.declare([CAPABILITY_SHAPE_EFFECT])
    assert capabilities.reply() == [CAPABILITY_WORLD_SHAPED]
    # A game listing only what the oracle reads still sent the field, so it can read the reply.
    capabilities.declare([CAPABILITY_WORLD_SHAPED])
    assert capabilities.reply() == [CAPABILITY_WORLD_SHAPED]


def test_a_shape_skill_is_permitted_only_once_the_game_declares_shape_effect() -> None:
    capabilities = GameCapabilities(WORLD)

    assert not capabilities.permits(_shape_skill())
    assert capabilities.permits(_plain_skill())
    capabilities.declare([CAPABILITY_WORLD_SHAPED])
    assert not capabilities.permits(_shape_skill())
    capabilities.declare([CAPABILITY_SHAPE_EFFECT])
    assert capabilities.permits(_shape_skill())
    assert capabilities.permits(_plain_skill())


def test_a_later_hello_without_the_field_clears_what_was_declared() -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare([CAPABILITY_SHAPE_EFFECT])

    capabilities.declare(None)

    assert not capabilities.permits(_shape_skill())
    assert capabilities.reply() is None


def test_filter_grants_withholds_the_shape_grant_and_keeps_order(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)
    first, shape, last = _plain_skill("skill:first"), _shape_skill(), _plain_skill("skill:last")

    kept = capabilities.filter_grants([OwedGrant(ACTOR, first), OwedGrant(ACTOR, shape), OwedGrant("player:2", last)])

    assert kept == [OwedGrant(ACTOR, first), OwedGrant("player:2", last)]
    withheld = logged_named(records, WITHHELD)
    assert len(withheld) == 1
    assert withheld[0].levelno == logging.INFO
    assert logged_extra_fields(withheld[0]) == WITHHELD_FIELDS
    assert set(get_logging_context()) <= set(withheld[0].__dict__)
    assert logged_text(withheld[0], "world") == WORLD
    assert logged_text(withheld[0], "surface") == "grant"
    assert logged_text(withheld[0], "actor") == ACTOR
    assert logged_text(withheld[0], "skill_id") == shape.id
    assert logged_text(withheld[0], "needs") == CAPABILITY_SHAPE_EFFECT


def test_filter_grants_passes_everything_once_declared(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare([CAPABILITY_SHAPE_EFFECT])
    grants = [OwedGrant(ACTOR, _plain_skill()), OwedGrant(ACTOR, _shape_skill())]

    assert capabilities.filter_grants(grants) == grants
    assert logged_named(records, WITHHELD) == []


def test_filter_candidates_drops_the_shape_candidate_and_keeps_the_rest(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)
    first, shape, last = _plain_skill("skill:a"), _shape_skill(), _plain_skill("skill:b")

    offer = capabilities.filter_candidates(ACTOR, [first, shape, last])

    assert offer.candidates == [first, last]
    assert offer.exhausted is False
    withheld = logged_named(records, WITHHELD)
    assert len(withheld) == 1
    assert logged_extra_fields(withheld[0]) == WITHHELD_FIELDS
    assert logged_text(withheld[0], "surface") == "offer"
    assert logged_text(withheld[0], "actor") == ACTOR
    assert logged_text(withheld[0], "skill_id") == shape.id


def test_an_offer_whose_every_candidate_is_withheld_is_exhausted() -> None:
    capabilities = GameCapabilities(WORLD)

    assert capabilities.filter_candidates(ACTOR, [_shape_skill()]) == FilteredOffer([], [], [], True)


def test_an_empty_offer_stays_exhausted() -> None:
    assert GameCapabilities(WORLD).filter_candidates(ACTOR, []) == FilteredOffer([], [], [], True)


def test_filter_candidates_passes_everything_once_declared() -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare([CAPABILITY_SHAPE_EFFECT])
    offered = [_plain_skill(), _shape_skill()]

    assert capabilities.filter_candidates(ACTOR, offered) == FilteredOffer(offered, [], [], False)


def test_a_withheld_skill_logs_once_per_surface_for_the_socket(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)
    shape = _shape_skill()

    for _ in range(3):
        capabilities.filter_grants([OwedGrant(ACTOR, shape)])
        capabilities.filter_candidates(ACTOR, [shape])
    # A later hello replaces what was declared, not what was already logged.
    capabilities.declare(None)
    capabilities.filter_grants([OwedGrant(ACTOR, shape)])
    capabilities.filter_grants([OwedGrant(ACTOR, _shape_skill("skill:other"))])

    surfaces = [(logged_text(record, "surface"), logged_text(record, "skill_id")) for record in records]
    assert surfaces == [("grant", shape.id), ("offer", shape.id), ("grant", "skill:other")]


PAIR = ("skill:elder", "skill:younger")


def test_evolve_and_fuse_pass_whole_to_a_game_that_declared_offer_entries(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare([CAPABILITY_OFFER_ENTRIES])
    offered = [_plain_skill()]

    offer = capabilities.filter_candidates(ACTOR, offered, evolve=["skill:a", "skill:b"], fuse=[PAIR])

    assert offer == FilteredOffer(offered, ["skill:a", "skill:b"], [PAIR], False)
    assert logged_named(records, WITHHELD) == []


@pytest.mark.parametrize("declared", [None, [CAPABILITY_SHAPE_EFFECT]])
def test_evolve_and_fuse_are_stripped_for_a_game_that_did_not_declare_offer_entries(
    declared: list[Capability] | None, records: list[logging.LogRecord]
) -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare(declared)
    offered = [_plain_skill()]

    offer = capabilities.filter_candidates(ACTOR, offered, evolve=["skill:a"], fuse=[PAIR])

    assert offer == FilteredOffer(offered, [], [], False)
    withheld = logged_named(records, WITHHELD)
    assert [(logged_text(r, "surface"), logged_text(r, "skill_id")) for r in withheld] == [
        (OFFER_ENTRIES_SURFACE, "skill:a"),
        (OFFER_ENTRIES_SURFACE, "skill:elder+skill:younger"),
    ]
    assert {logged_text(r, "needs") for r in withheld} == {CAPABILITY_OFFER_ENTRIES}
    assert logged_extra_fields(withheld[0]) == WITHHELD_FIELDS


def test_an_entry_only_offer_to_a_game_without_offer_entries_comes_back_exhausted() -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare([CAPABILITY_SHAPE_EFFECT])

    assert capabilities.filter_candidates(ACTOR, [], evolve=["skill:a"], fuse=[PAIR]) == FilteredOffer(
        [], [], [], True
    )


def test_an_entry_only_offer_to_a_game_with_offer_entries_is_not_exhausted() -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare([CAPABILITY_OFFER_ENTRIES])

    assert capabilities.filter_candidates(ACTOR, [], fuse=[PAIR]) == FilteredOffer([], [], [PAIR], False)
    assert capabilities.filter_candidates(ACTOR, [], evolve=["skill:a"]).exhausted is False


def test_a_stripped_entry_logs_once_per_socket_and_a_fuse_key_is_stable(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)

    for _ in range(3):
        capabilities.filter_candidates(ACTOR, [], evolve=["skill:a"], fuse=[PAIR])
    capabilities.filter_candidates(ACTOR, [], fuse=[("skill:younger", "skill:elder")])

    keys = [logged_text(record, "skill_id") for record in records]
    assert keys == ["skill:a", "skill:elder+skill:younger", "skill:younger+skill:elder"]


def test_the_oracle_never_lists_offer_entries_back() -> None:
    assert CAPABILITY_OFFER_ENTRIES not in ORACLE_ADVERTISES


def test_the_oracle_never_lists_offer_upgrade_back() -> None:
    # The oracle never reads an ``offer``, so it lists neither offer member (RFC 0017 S1).
    assert CAPABILITY_OFFER_UPGRADE not in ORACLE_ADVERTISES


def test_the_oracle_never_lists_skill_xp_back() -> None:
    # The oracle never reads a refresh, so it lists no skill_xp member back (RFC 0017 A2).
    assert CAPABILITY_SKILL_XP not in ORACLE_ADVERTISES


def test_two_sockets_keep_their_own_state() -> None:
    declared, silent = GameCapabilities(WORLD), GameCapabilities(WORLD)

    declared.declare([CAPABILITY_SHAPE_EFFECT])

    assert declared.permits(_shape_skill())
    assert not silent.permits(_shape_skill())


def _surfaces(records: list[logging.LogRecord]) -> list[tuple[str, str]]:
    return [(logged_text(record, "surface"), logged_text(record, "skill_id")) for record in records]


def test_a_grant_carrying_a_motif_is_held_until_a_hello(records: list[logging.LogRecord]) -> None:
    """#781: before any hello the game's capabilities are unknown, so the document is neither sent nor stripped."""
    capabilities = GameCapabilities(WORLD)
    plain, mined = OwedGrant(ACTOR, _plain_skill()), _mined_grant()

    kept = capabilities.filter_grants([plain, mined])

    assert kept == [plain]
    withheld = logged_named(records, WITHHELD)
    assert _surfaces(withheld) == [("grant_motif_held", mined.skill.id)]
    assert withheld[0].levelno == logging.INFO
    assert logged_extra_fields(withheld[0]) == WITHHELD_FIELDS
    assert set(get_logging_context()) <= set(withheld[0].__dict__)
    assert logged_text(withheld[0], "world") == WORLD
    assert logged_text(withheld[0], "actor") == ACTOR
    assert logged_text(withheld[0], "needs") == CAPABILITY_MINED_MOTIF


@pytest.mark.parametrize("declared", [None, [CAPABILITY_SHAPE_EFFECT]], ids=["absent", "shape_effect"])
def test_a_game_that_did_not_list_mined_motif_gets_the_grant_without_its_document(
    records: list[logging.LogRecord], declared: list[Capability] | None
) -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare(declared)
    mined = _mined_grant()

    kept = capabilities.filter_grants([mined])

    assert kept == [OwedGrant(ACTOR, mined.skill, None, DEGRADED_MOTIF_STRIPPED)]
    assert kept[0].skill is mined.skill
    withheld = logged_named(records, WITHHELD)
    assert _surfaces(withheld) == [("grant_motif", mined.skill.id)]
    assert logged_extra_fields(withheld[0]) == WITHHELD_FIELDS
    assert logged_text(withheld[0], "needs") == CAPABILITY_MINED_MOTIF


def test_a_game_that_listed_mined_motif_gets_the_document(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare([CAPABILITY_MINED_MOTIF])
    mined = _mined_grant()

    assert capabilities.filter_grants([mined]) == [mined]
    assert logged_named(records, WITHHELD) == []


def test_a_grant_without_a_motif_is_untouched_at_every_stage(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)
    plain = OwedGrant(ACTOR, _plain_skill())

    stages = [capabilities.filter_grants([plain])]
    for declared in (None, [CAPABILITY_SHAPE_EFFECT], [CAPABILITY_MINED_MOTIF]):
        capabilities.declare(declared)
        stages.append(capabilities.filter_grants([plain]))

    assert stages == [[plain]] * 4
    assert logged_named(records, WITHHELD) == []


def test_a_held_or_stripped_document_logs_once_per_surface(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)
    mined = _mined_grant()

    for _ in range(3):
        capabilities.filter_grants([mined])
    capabilities.declare(None)
    for _ in range(3):
        capabilities.filter_grants([mined])
    capabilities.filter_grants([_mined_grant("skill:mined-other")])

    assert _surfaces(logged_named(records, WITHHELD)) == [
        ("grant_motif_held", mined.skill.id),
        ("grant_motif", mined.skill.id),
        ("grant_motif", "skill:mined-other"),
    ]


def test_a_shape_skill_on_a_mined_trigger_is_withheld_whole(records: list[logging.LogRecord]) -> None:
    """The shape gate runs first: a skill the game cannot read at all is not owed a document."""
    capabilities = GameCapabilities(WORLD)
    shaped = OwedGrant(
        ACTOR, make_skill([make_shape()], id="skill:shaped-mined", trigger=MINED_MOTIF_ID), _mined_motif()
    )

    assert capabilities.filter_grants([shaped]) == []
    capabilities.declare([CAPABILITY_MINED_MOTIF])
    assert capabilities.filter_grants([shaped]) == []

    assert _surfaces(logged_named(records, WITHHELD)) == [("grant", "skill:shaped-mined")]


PROFICIENCIES = [("skill:answering-step", 90.9), ("skill:tide-step", 0.0)]


@pytest.mark.parametrize(
    "advertised",
    [[CAPABILITY_SKILL_PROFICIENCY], [CAPABILITY_SHAPE_EFFECT, CAPABILITY_MINED_MOTIF, CAPABILITY_SKILL_PROFICIENCY]],
    ids=["alone", "with-the-others"],
)
def test_filter_proficiencies_passes_every_entry_once_declared(
    advertised: list[Capability], records: list[logging.LogRecord]
) -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare(advertised)

    assert capabilities.filter_proficiencies(ACTOR, PROFICIENCIES) == PROFICIENCIES
    assert logged_named(records, WITHHELD) == []


@pytest.mark.parametrize(
    "advertised",
    ["no-hello", None, [CAPABILITY_SHAPE_EFFECT, CAPABILITY_MINED_MOTIF]],
    ids=["no-hello", "hello-without-capabilities", "other-capabilities-only"],
)
def test_filter_proficiencies_withholds_everything_from_a_game_that_did_not_declare_it(
    advertised: list[Capability] | str | None,
) -> None:
    capabilities = GameCapabilities(WORLD)
    if advertised != "no-hello":
        assert not isinstance(advertised, str)
        capabilities.declare(advertised)

    assert capabilities.filter_proficiencies(ACTOR, PROFICIENCIES) == []


def test_a_later_hello_replaces_the_proficiency_declaration() -> None:
    capabilities = GameCapabilities(WORLD)

    capabilities.declare([CAPABILITY_SKILL_PROFICIENCY])
    assert capabilities.filter_proficiencies(ACTOR, PROFICIENCIES) == PROFICIENCIES
    capabilities.declare([CAPABILITY_SHAPE_EFFECT])
    assert capabilities.filter_proficiencies(ACTOR, PROFICIENCIES) == []
    capabilities.declare([CAPABILITY_SKILL_PROFICIENCY])
    assert capabilities.filter_proficiencies(ACTOR, PROFICIENCIES) == PROFICIENCIES


def test_a_withheld_proficiency_logs_once_per_skill_for_the_socket(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)

    for _ in range(3):
        capabilities.filter_proficiencies(ACTOR, PROFICIENCIES)
    capabilities.declare(None)
    capabilities.filter_proficiencies(ACTOR, [*PROFICIENCIES, ("skill:other", 1.0)])

    withheld = logged_named(records, WITHHELD)
    assert _surfaces(withheld) == [
        (SKILL_PROFICIENCY_SURFACE, "skill:answering-step"),
        (SKILL_PROFICIENCY_SURFACE, "skill:tide-step"),
        (SKILL_PROFICIENCY_SURFACE, "skill:other"),
    ]
    for record in withheld:
        assert logged_extra_fields(record) == WITHHELD_FIELDS
        assert logged_text(record, "world") == WORLD
        assert logged_text(record, "actor") == ACTOR
        assert logged_text(record, "needs") == CAPABILITY_SKILL_PROFICIENCY


def test_two_sockets_withhold_and_log_proficiencies_on_their_own(records: list[logging.LogRecord]) -> None:
    older, newer = GameCapabilities(WORLD), GameCapabilities(WORLD)

    older.filter_proficiencies(ACTOR, PROFICIENCIES[:1])
    newer.filter_proficiencies(ACTOR, PROFICIENCIES[:1])
    newer.declare([CAPABILITY_SKILL_PROFICIENCY])

    assert older.filter_proficiencies(ACTOR, PROFICIENCIES) == []
    assert newer.filter_proficiencies(ACTOR, PROFICIENCIES) == PROFICIENCIES
    assert _surfaces(logged_named(records, WITHHELD)) == [
        (SKILL_PROFICIENCY_SURFACE, "skill:answering-step"),
        (SKILL_PROFICIENCY_SURFACE, "skill:answering-step"),
        (SKILL_PROFICIENCY_SURFACE, "skill:tide-step"),
    ]


def test_the_surface_name_is_pinned_and_the_reply_is_unchanged() -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare([CAPABILITY_SKILL_PROFICIENCY])

    assert SKILL_PROFICIENCY_SURFACE == "skill_proficiency"
    assert capabilities.reply() == [CAPABILITY_WORLD_SHAPED]


def test_a_grant_sent_whole_or_held_carries_no_marker() -> None:
    """Only the strip decides a grant goes out without a document the oracle holds (#786)."""
    capable = GameCapabilities(WORLD)
    capable.declare([CAPABILITY_MINED_MOTIF])
    plain, mined = OwedGrant(ACTOR, _plain_skill()), _mined_grant()
    before_hello = GameCapabilities(WORLD)

    assert [grant.degraded for grant in capable.filter_grants([plain, mined])] == [None, None]
    assert [grant.degraded for grant in before_hello.filter_grants([plain, mined])] == [None]


@pytest.mark.parametrize(
    "declared",
    [None, [CAPABILITY_SHAPE_EFFECT, CAPABILITY_MINED_MOTIF, CAPABILITY_SKILL_PROFICIENCY]],
    ids=["absent", "other_members"],
)
def test_a_game_reports_grants_only_when_it_listed_grant_report(declared: list[Capability] | None) -> None:
    capabilities = GameCapabilities(WORLD)

    assert capabilities.reports_grants() is False, "nothing is declared before a hello"
    capabilities.declare(declared)
    assert capabilities.reports_grants() is False


def test_reporting_follows_the_latest_hello() -> None:
    capabilities = GameCapabilities(WORLD)

    capabilities.declare([CAPABILITY_GRANT_REPORT])
    assert capabilities.reports_grants() is True
    capabilities.declare([CAPABILITY_MINED_MOTIF])
    assert capabilities.reports_grants() is False


def test_grant_report_is_never_advertised_back() -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare([CAPABILITY_SHAPE_EFFECT, CAPABILITY_MINED_MOTIF, CAPABILITY_GRANT_REPORT])

    assert ORACLE_ADVERTISES == (CAPABILITY_WORLD_SHAPED,)
    assert capabilities.reply() == [CAPABILITY_WORLD_SHAPED]


def _upgrade_candidate(skill_id: str = "skill:upgrade", *, fuse: bool = False) -> OfferCandidate:
    """An offer candidate carrying ``upgrade``: an evolution of one held skill, or a fusion of two."""
    document = make_skill([make_simple()], id=skill_id).model_dump(mode="json", by_alias=True)
    upgrade = (
        FuseUpgrade(kind="fuse", parents=list(PAIR))
        if fuse
        else EvolveUpgrade(kind="evolve", parents=["skill:parent"])
    )
    return OfferCandidate.model_validate({**document, "upgrade": upgrade.model_dump(mode="json")})


def _plain_candidate(skill_id: str = "skill:new") -> OfferCandidate:
    """An ``OfferCandidate`` with no ``upgrade``: a new skill, as every candidate was before RFC 0017."""
    document = make_skill([make_simple()], id=skill_id).model_dump(mode="json", by_alias=True)
    return OfferCandidate.model_validate(document)


BOTH_UPGRADE_MEMBERS: list[Capability] = [CAPABILITY_OFFER_UPGRADE, CAPABILITY_OFFER_ENTRIES]


@pytest.mark.parametrize(
    ("declared", "reads"),
    [
        (None, False),
        ([], False),
        ([CAPABILITY_OFFER_ENTRIES], False),
        ([CAPABILITY_OFFER_UPGRADE], False),
        ([CAPABILITY_SHAPE_EFFECT], False),
        (BOTH_UPGRADE_MEMBERS, True),
        ([CAPABILITY_OFFER_ENTRIES, CAPABILITY_OFFER_UPGRADE, CAPABILITY_SHAPE_EFFECT], True),
    ],
)
def test_a_game_reads_upgrades_only_when_it_listed_both_offer_upgrade_and_offer_entries(
    declared: list[Capability] | None, reads: bool
) -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare(declared)

    assert capabilities.reads_upgrades() is reads


def test_reading_upgrades_follows_the_latest_hello() -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare(BOTH_UPGRADE_MEMBERS)
    assert capabilities.reads_upgrades()

    capabilities.declare([CAPABILITY_OFFER_ENTRIES])

    assert not capabilities.reads_upgrades()


def test_a_reader_gets_upgrade_candidates_whole(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare(BOTH_UPGRADE_MEMBERS)
    offered: list[Skill] = [_plain_candidate(), _upgrade_candidate(), _upgrade_candidate("skill:fused", fuse=True)]

    assert capabilities.filter_candidates(ACTOR, offered) == FilteredOffer(offered, [], [], False)
    assert logged_named(records, WITHHELD) == []


def test_a_non_reader_loses_the_upgrade_candidates_and_keeps_the_plain_ones(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare([CAPABILITY_OFFER_ENTRIES])
    first, upgrade, last = _plain_candidate("skill:a"), _upgrade_candidate(), _plain_skill("skill:b")

    offer = capabilities.filter_candidates(ACTOR, [first, upgrade, last])

    assert offer == FilteredOffer([first, last], [], [], False)
    withheld = logged_named(records, WITHHELD)
    assert len(withheld) == 1
    assert logged_extra_fields(withheld[0]) == WITHHELD_FIELDS
    assert logged_text(withheld[0], "surface") == OFFER_UPGRADE_SURFACE == "offer_upgrade"
    assert logged_text(withheld[0], "skill_id") == upgrade.id
    assert logged_text(withheld[0], "actor") == ACTOR


def test_an_offer_whose_every_candidate_is_an_upgrade_is_exhausted_for_a_non_reader() -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare([CAPABILITY_OFFER_ENTRIES])

    offer = capabilities.filter_candidates(ACTOR, [_upgrade_candidate(), _upgrade_candidate("skill:fused", fuse=True)])

    assert offer == FilteredOffer([], [], [], True)


def test_an_offer_left_with_only_entries_after_its_upgrades_drop_is_not_exhausted() -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare([CAPABILITY_OFFER_ENTRIES])

    offer = capabilities.filter_candidates(ACTOR, [_upgrade_candidate()], evolve=["skill:a"])

    assert offer == FilteredOffer([], ["skill:a"], [], False)


@pytest.mark.parametrize("fuse", [False, True], ids=["evolve", "fuse"])
def test_both_upgrade_kinds_are_dropped_for_a_non_reader(fuse: bool) -> None:
    capabilities = GameCapabilities(WORLD)

    assert capabilities.filter_candidates(ACTOR, [_upgrade_candidate(fuse=fuse)]).candidates == []


def test_a_plain_offer_candidate_is_never_taken_for_an_upgrade(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)
    offered: list[Skill] = [_plain_candidate()]

    assert capabilities.filter_candidates(ACTOR, offered) == FilteredOffer(offered, [], [], False)
    assert logged_named(records, WITHHELD) == []


def test_two_dropped_upgrade_candidates_log_twice(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)

    capabilities.filter_candidates("player:7", [_upgrade_candidate("skill:u1"), _upgrade_candidate("skill:u2")])

    withheld = logged_named(records, WITHHELD)
    assert [(logged_text(r, "surface"), logged_text(r, "skill_id")) for r in withheld] == [
        (OFFER_UPGRADE_SURFACE, "skill:u1"),
        (OFFER_UPGRADE_SURFACE, "skill:u2"),
    ]
    assert {logged_text(r, "actor") for r in withheld} == {"player:7"}


def test_the_same_dropped_upgrade_candidate_logs_once_across_filters(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)
    upgrade = _upgrade_candidate()

    for _ in range(3):
        capabilities.filter_candidates(ACTOR, [upgrade])

    assert len(logged_named(records, WITHHELD)) == 1


REPORT = SkillXp(earned=3, required=5)
OTHER_ACTOR = "player:2"


def test_filter_skill_xp_passes_none_through_and_logs_nothing(records: list[logging.LogRecord]) -> None:
    capabilities = GameCapabilities(WORLD)

    assert capabilities.filter_skill_xp(ACTOR, None) is None
    capabilities.declare([CAPABILITY_SKILL_XP])
    assert capabilities.filter_skill_xp(ACTOR, None) is None
    assert logged_named(records, WITHHELD) == []


@pytest.mark.parametrize(
    "advertised",
    [[CAPABILITY_SKILL_XP], [CAPABILITY_SHAPE_EFFECT, CAPABILITY_SKILL_PROFICIENCY, CAPABILITY_SKILL_XP]],
    ids=["alone", "with-the-others"],
)
def test_filter_skill_xp_passes_the_report_whole_once_declared(
    advertised: list[Capability], records: list[logging.LogRecord]
) -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare(advertised)

    assert capabilities.filter_skill_xp(ACTOR, REPORT) == REPORT
    assert logged_named(records, WITHHELD) == []


@pytest.mark.parametrize(
    "advertised",
    ["no-hello", None, [CAPABILITY_SHAPE_EFFECT, CAPABILITY_SKILL_PROFICIENCY]],
    ids=["no-hello", "hello-without-capabilities", "other-capabilities-only"],
)
def test_filter_skill_xp_withholds_from_a_game_that_did_not_declare_it_and_logs_once(
    advertised: list[Capability] | str | None, records: list[logging.LogRecord]
) -> None:
    capabilities = GameCapabilities(WORLD)
    if advertised != "no-hello":
        assert not isinstance(advertised, str)
        capabilities.declare(advertised)

    assert capabilities.filter_skill_xp(ACTOR, REPORT) is None
    assert capabilities.filter_skill_xp(OTHER_ACTOR, REPORT) is None

    [line] = logged_named(records, WITHHELD)
    assert logged_extra_fields(line) == WITHHELD_FIELDS
    assert logged_text(line, "surface") == SKILL_XP_SURFACE == "skill_xp"
    assert logged_text(line, "skill_id") == ""
    assert logged_text(line, "needs") == CAPABILITY_SKILL_XP
    assert logged_text(line, "actor") == ACTOR, "the first actor withheld"
    assert logged_text(line, "world") == WORLD


def test_a_later_hello_replaces_the_skill_xp_declaration_and_the_withhold_is_not_relogged(
    records: list[logging.LogRecord],
) -> None:
    capabilities = GameCapabilities(WORLD)

    assert capabilities.filter_skill_xp(ACTOR, REPORT) is None
    capabilities.declare([CAPABILITY_SKILL_XP])
    assert capabilities.filter_skill_xp(ACTOR, REPORT) == REPORT
    capabilities.declare([CAPABILITY_SHAPE_EFFECT])
    assert capabilities.filter_skill_xp(ACTOR, REPORT) is None
    capabilities.declare(None)
    assert capabilities.filter_skill_xp(OTHER_ACTOR, REPORT) is None

    assert len(logged_named(records, WITHHELD)) == 1


@pytest.mark.parametrize(
    ("declared", "needs"),
    [
        ([CAPABILITY_OFFER_ENTRIES], CAPABILITY_OFFER_UPGRADE),
        ([CAPABILITY_OFFER_UPGRADE], CAPABILITY_OFFER_ENTRIES),
        ([], CAPABILITY_OFFER_UPGRADE),
        (None, CAPABILITY_OFFER_UPGRADE),
        ([CAPABILITY_SHAPE_EFFECT], CAPABILITY_OFFER_UPGRADE),
    ],
    ids=["entries-only", "upgrade-only", "empty-list", "nothing-declared", "other-members"],
)
def test_the_logged_need_is_the_first_missing_member_checking_offer_upgrade_first(
    declared: list[Capability] | None, needs: Capability, records: list[logging.LogRecord]
) -> None:
    capabilities = GameCapabilities(WORLD)
    capabilities.declare(declared)

    capabilities.filter_candidates(ACTOR, [_upgrade_candidate()])

    (withheld,) = logged_named(records, WITHHELD)
    assert logged_text(withheld, "needs") == needs


def test_two_sockets_withhold_and_log_skill_xp_on_their_own(records: list[logging.LogRecord]) -> None:
    older, newer = GameCapabilities(WORLD), GameCapabilities(WORLD)
    newer.declare([CAPABILITY_SKILL_PROFICIENCY])

    assert older.filter_skill_xp(ACTOR, REPORT) is None
    assert newer.filter_skill_xp(ACTOR, REPORT) is None

    assert _surfaces(logged_named(records, WITHHELD)) == [(SKILL_XP_SURFACE, ""), (SKILL_XP_SURFACE, "")]
