"""Checks for `aggregate.py` and the runner's log parser on synthetic rows.

usage: python3 -B test_aggregate.py

Manual and stdlib only; not part of CI. The rules here are the ones easy to get silently
wrong: a missing observation is not a zero, and one kind of run, fight or kill is not another.
"""

import copy
import math
import unittest
from typing import Any

import aggregate
import runner

Row = dict[str, Any]

RUNGS = ("rung_turned", "rung_stumble", "rung_chip", "rung_backlash")
COUNTS = ("downings", "openings_spent", "dodges", "blocks")
STRIKES = ("strikes_landed", "strikes_missed", "strikes_softened", "strikes_turned")
COSTS = ("hp_lost", "hp_healed", "heal_wasted", "body_spent", "body_refunded")


def end(**fields: Any) -> Row:
    """One completed fight. Counts default to zero, as the bot always writes them."""
    zeros = dict.fromkeys(
        (*RUNGS, *COUNTS, *STRIKES, *COSTS, "turns", "presses", "hostiles"), 0
    )
    return {**zeros, "plain_strikes": [], **fields}


def result(ends: dict[str, list[Row]], **fields: Any) -> Row:
    pace = {
        floor: {"fights": len(fights), "ends": fights} for floor, fights in ends.items()
    }
    base = {
        "status": "passed",
        "reason": "floors-cleared",
        "floors": len(ends),
        "deaths": 0,
        "path": [f"floor:{floor}" for floor in ends],
        "level_ups": 0,
        "upgrades": [],
        "frames": 100,
        "pace": pace,
    }
    return {**base, **fields}


def row(ends: dict[str, list[Row]] | None = None, **fields: Any) -> Row:
    base = {
        "arm": "head",
        "policy": "plain",
        "unit": "start",
        "floor": 3,
        "seed": 1,
        "observed": True,
        "commit": "abc",
        "exit": 0,
        "error_lines": 0,
        "events": 1,
        "events_sha256": "aa",
        "defeats": [],
        "level_ups": {},
        "panels": {},
        "result": result({"3": [end()]} if ends is None else ends),
        "finish": {"open": False, "hp": 100.0, "f": 3, "in": False},
        "seen": {
            "floor": [{"f": 3, "hp": 100.0}],
            "body": [],
            "strike": [],
            "blow": [],
        },
    }
    return {**base, **fields}


def body(
    actor_id: str,
    rank: str | None = "grunt",
    encounter: str | None = "e:0",
    **fields: Any,
) -> Row:
    out = {
        "id": actor_id,
        "f": 3,
        "hp_max": 10.0,
        "special": False,
        "archetype": "husk",
        **fields,
    }
    if rank is not None:
        points = {"": 0, "grunt": 1, "heavy": 2, "rare": 3, "unique": 3}[rank]
        out = {
            "rank": rank,
            "points": points,
            "encounter": encounter,
            "spends": [],
            **out,
        }
    return out


def strike(actor_id: str, hp: float = 10.0, damage: float = 12.0, **fields: Any) -> Row:
    """A landed strike; fields named in `dealt` go to the blow, the rest to its Event."""
    dealt = {
        "damage": damage,
        "power": 12.0,
        "blocked": False,
        "type": "",
        "target_hp": hp,
        "lethal": damage >= hp,
        "modified": False,
        "player_hp": 100.0,
    }
    dealt.update({name: fields.pop(name) for name in list(fields) if name in dealt})
    return {
        "id": actor_id,
        "f": 3,
        "in": True,
        "outcome": "success",
        "skills": 0,
        "dealt": dealt,
        **fields,
    }


def seen(
    bodies: list[Row], strikes: list[Row] | None = None, blows: list[Row] | None = None
) -> Row:
    return {
        "floor": [{"f": 3, "hp": 100.0}],
        "body": bodies,
        "strike": strikes or [],
        "blow": blows or [],
    }


def defeat(actor_id: str = "a", **fields: Any) -> Row:
    heal = {
        "healed": 10.0,
        "wasted": 5.0,
        "hp": 90.0,
        "hp_max": 100.0,
        "mana": 50.0,
        "mana_max": 100.0,
        "body": 100.0,
        "body_max": 150.0,
        "in": True,
        "f": 3,
    }
    base = {
        "f": 3,
        "id": actor_id,
        "xp": 27,
        "level_ups": 0,
        "heal": heal,
        "body_moved": 12.5,
    }
    return {**base, "body_after": 112.5, "mana_after": 55.0, **fields}


def death(ends: dict[str, list[Row]], **fields: Any) -> Row:
    lost = result(ends, status="failed", reason="game-over:x", deaths=1, floors=0)
    return row(**{"result": lost, "exit": 1, **fields})


OPEN_FIGHT: Row = {
    "floor": 3,
    "turns": 4,
    "presses": 2,
    "strikes": {"strikes_landed": 1},
    "rungs": {"rung_chip": 1},
    "costs": {
        "hp_lost": 7.0,
        "hp_healed": 3.0,
        "heal_wasted": 0.0,
        "body_spent": 1.0,
        "body_refunded": 2.0,
    },
    "counts": {"downings": 1},
    "plain_strikes": [],
    "hostiles": {"a": True, "b": True},
}


class RunClasses(unittest.TestCase):
    def test_each_ending_has_its_own_class(self) -> None:
        cases = {
            "cleared": row(),
            "death": death({"3": [end()]}),
            "runner_failure": row(result=None, exit=None),
        }
        for reason in (
            "timeout",
            "stuck-navigating:room:1",
            "no-route:a:b",
            "floor-not-clear",
        ):
            failed = result({"3": [end()]}, status="failed", reason=reason)
            cases[f"incomplete/{reason}"] = row(result=failed, exit=1)
        for name, case in cases.items():
            with self.subTest(name):
                self.assertEqual(aggregate.run_class(case), name.split("/")[0])

    def test_exit_one_with_a_result_is_not_a_runner_failure(self) -> None:
        self.assertEqual(aggregate.run_class(row(exit=1)), "cleared")

    def test_a_floor_a_descent_never_entered_is_not_reached(self) -> None:
        descent = death({"0": [end()], "1": [end()]}, unit="descent", floor=0)
        self.assertEqual(aggregate.floor_state(descent, 1), "reached")
        self.assertEqual(aggregate.floor_state(descent, 2), "not_reached")
        table = aggregate.descent_table([descent])
        self.assertEqual([line["entered"] for line in table[:3]], [1, 1, 0])
        self.assertEqual([line["not_reached"] for line in table[:3]], [0, 0, 1])
        self.assertEqual([line["died"] for line in table[:3]], [0, 1, 0])
        stuck = result({"0": [end()]}, status="failed", reason="timeout")
        table = aggregate.descent_table([row(unit="descent", result=stuck), row()])
        self.assertEqual([line["incomplete"] for line in table[:2]], [1, 0])
        self.assertEqual({line["unit"] for line in table}, {"descent"})
        self.assertNotIn(
            2, [line["floor"] for line in aggregate.fight_table([descent])]
        )

    def test_a_run_with_no_result_has_no_floor_and_no_fight(self) -> None:
        lost = row(unit="descent", floor=0, result=None)
        self.assertEqual(aggregate.floors_entered(lost), [])
        self.assertEqual(aggregate.completed_fights(lost), [])
        self.assertEqual(aggregate.descent_table([lost])[0]["entered"], 0)
        self.assertEqual(aggregate.run_table([lost])[0]["runner_failure"], 1)

    def test_a_start_that_steps_onto_the_next_floor_is_counted_on_its_own(self) -> None:
        stepped = row()
        stepped["result"]["path"].append("floor:4")
        self.assertEqual(
            [line["floor"] for line in aggregate.other_income_table([stepped])], [3]
        )
        walked = row(unit="descent", result=stepped["result"])
        self.assertEqual(
            [line["floor"] for line in aggregate.other_income_table([walked])], [3, 4]
        )

    def test_starts_and_descents_stay_apart(self) -> None:
        rows = [row(), row(unit="descent", floor=0)]
        for table in (aggregate.fight_table(rows), aggregate.run_table(rows)):
            self.assertEqual(
                sorted(line["unit"] for line in table), ["descent", "start"]
            )

    def test_the_run_table_counts_kinds_of_fight(self) -> None:
        rows = [death({"3": [end(), end(downings=1)]}), row(seed=2)]
        line = aggregate.run_table(rows)[0]
        self.assertEqual((line["n"], line["death"], line["cleared"]), (2, 1, 1))
        self.assertEqual((line["fights"], line["fatal"], line["censored"]), (3, 1, 0))
        rows.append(row({"3": [end(downings=1)]}, seed=3))
        line = aggregate.run_table(rows)[0]
        self.assertEqual((line["cleared"], line["cleared_undowned"]), (2, 1))
        self.assertEqual(line["deaths"], 1)

    def test_a_run_never_downed_is_counted_however_it_ended(self) -> None:
        stuck = result({"3": [end()]}, status="failed", reason="timeout")
        rows = [row(), row({"3": [end(downings=1)]}), row(result=stuck)]
        (line,) = aggregate.run_table(rows)
        self.assertEqual((line["undowned"], line["cleared_undowned"]), (2, 1))
        (line,) = aggregate.run_table([row(result=None)])
        self.assertEqual(line["undowned"], 0)

    def test_a_descent_is_downed_on_the_floor_it_happened(self) -> None:
        fights = {"0": [end()], "1": [end(downings=2), end(downings=1)], "2": [end()]}
        table = aggregate.descent_table([death(fights, unit="descent", floor=0)])
        self.assertEqual([line["downed"] for line in table[:4]], [0, 1, 0, 0])

    def test_an_incomplete_run_is_described_with_its_idle_fights(self) -> None:
        fights = [end(turns=7, hp_lost=61.9, rung_backlash=1), end(), end(presses=1)]
        stuck = result({"3": fights}, status="failed", reason="timeout")
        rows = [row(result=stuck, events=17), row(), death({"3": [end()]})]
        (line,) = aggregate.incomplete_table(rows)
        self.assertEqual((line["reason"], line["events"]), ("timeout", 17))
        self.assertEqual((line["fights"], line["idle"]), (3, 1))
        self.assertEqual((line["turns"], line["hp_lost"]), (7, 61.9))
        self.assertEqual(line["backlash"], 1)
        for field in ("turns", "presses", "hp_lost"):
            with self.subTest(field):
                self.assertFalse(aggregate.is_idle(end(**{field: 1})))


class Verbs(unittest.TestCase):
    def test_verbs_are_counted_by_what_was_done_not_by_policy(self) -> None:
        rows = [
            row({"3": [end(rung_backlash=1), end(blocks=2, strikes_landed=3)]}),
            row({"3": [end(blocks=1, rung_backlash=1), end(dodges=1)]}, seed=2),
            row({"3": [end(strikes_missed=1, openings_spent=1)]}, seed=3),
            row({"3": [end(blocks=9)]}, policy="defend"),
        ]
        defend, plain = aggregate.verb_table(rows)
        self.assertEqual((defend["policy"], defend["blocks"]), ("defend", 9))
        self.assertEqual((plain["runs"], plain["blocks"]), (3, 3))
        self.assertEqual((plain["dodges"], plain["runs_blocking"]), (1, 2))
        self.assertEqual((plain["strikes"], plain["openings_spent"]), (4, 1))
        # A backlash in the block's own fight may have come after it.
        self.assertEqual(plain["blocks_after_backlash"], 2)


class Twins(unittest.TestCase):
    def test_only_frames_are_compared_and_the_widest_gap_is_kept(self) -> None:
        def pair(seed: int, seen_frames: int, unseen_frames: int) -> list[Row]:
            one, two = row(seed=seed), row(seed=seed, observed=False)
            one["result"]["frames"] = seen_frames
            two["result"]["frames"] = unseen_frames
            return [one, two]

        alone = row(arm="pre-t1", observed=False)
        rows = [*pair(1, 100, 100), *pair(2, 100, 130), *pair(3, 110, 100), alone]
        (line,) = aggregate.twin_table(rows)
        self.assertEqual((line["pairs"], line["frames_differ"]), (3, 2))
        self.assertEqual(line["frames_gap_max"], 30)
        for lost in (0, 1):
            with self.subTest(lost):
                one = pair(4, 100, 100)
                one[lost]["result"] = None
                self.assertEqual(aggregate.twin_table(one), [])


class Fights(unittest.TestCase):
    def test_a_death_marks_the_fight_the_poll_already_closed(self) -> None:
        dead = death({"2": [end()], "3": [end(), end(downings=2)]})
        fights = aggregate.completed_fights(dead)
        self.assertEqual([fight["fatal"] for fight in fights], [False, False, True])
        self.assertIsNone(aggregate.censored_fight(dead))
        kinds = {
            line["kind"]: line["fights"]
            for line in aggregate.fight_table([dead])
            if line["floor"] == 3
        }
        self.assertEqual(kinds, {"survived": 1, "fatal": 1})

    def test_no_fight_is_fatal_unless_the_run_died_with_it_closed(self) -> None:
        still_open = {"open": True, "f": 3, "in": True, "fight": OPEN_FIGHT}
        cases = {
            "cleared": row(),
            "timeout": row(
                result=result({"3": [end()]}, status="failed", reason="timeout")
            ),
            "died in the open fight": death({"3": [end()]}, finish=still_open),
            "died on a floor with no fight": death({"2": [end()]}),
        }
        cases["died on a floor with no fight"]["result"]["path"].append("floor:3")
        for name, case in cases.items():
            with self.subTest(name):
                self.assertFalse(
                    any(fight["fatal"] for fight in aggregate.completed_fights(case))
                )

    def test_an_open_fight_is_censored_and_in_no_completed_figure(self) -> None:
        timed_out = result({"3": [end(hp_lost=5.0)]}, status="failed", reason="timeout")
        case = row(
            result=timed_out,
            finish={"open": True, "f": 3, "in": True, "fight": OPEN_FIGHT},
        )
        lines = {line["kind"]: line for line in aggregate.fight_table([case])}
        self.assertEqual(set(lines), {"survived", "censored"})
        self.assertEqual(
            (lines["survived"]["fights"], lines["survived"]["hp_lost"]), (1, 5.0)
        )
        self.assertEqual(
            (lines["censored"]["fights"], lines["censored"]["hp_lost"]), (1, 7.0)
        )
        self.assertEqual(lines["censored"]["rung_chip"], 1)
        self.assertEqual(lines["censored"]["hostiles"], 2)

    def test_an_open_fight_is_in_no_met_or_spend_figure(self) -> None:
        built = {"actor": "a", "points": 2, "spends": ["guard"]}
        rungs = {**dict.fromkeys(RUNGS, 0), **OPEN_FIGHT["rungs"]}
        still_open = {**OPEN_FIGHT, "rungs": rungs, "builds": {"a": built}}
        case = row(
            {"3": [end(builds=[built], turns=3, hp_lost=5.0)]},
            seen=seen([body("a", "heavy", spends=["guard"])]),
            finish={"open": True, "f": 3, "in": True, "fight": still_open},
        )
        (met,) = aggregate.met_table([case])
        self.assertEqual((met["fights"], met["hp_lost"]), (1, 5.0))
        lines = aggregate.spend_table([case])
        (guard,) = (line for line in lines if line["spend"] == "guard")
        self.assertEqual((guard["fights"], guard["hp_lost"]), (1, 5.0))

    def test_a_fight_opened_by_stepping_past_a_start_is_its_own_kind(self) -> None:
        onward = {"open": True, "f": 4, "fight": {**OPEN_FIGHT, "floor": 4}}
        kinds = [
            (kind, floor)
            for kind, floor, _end in aggregate.all_fights(row(finish=onward))
        ]
        self.assertEqual(kinds, [("survived", 3), ("censored_next_floor", 4)])
        (line,) = aggregate.run_table([row(finish=onward)])
        self.assertEqual((line["censored"], line["censored_next_floor"]), (0, 1))
        walked = row(unit="descent", finish=onward)
        self.assertEqual(
            [kind for kind, *_rest in aggregate.all_fights(walked)][1], "censored"
        )

    def test_a_start_keeps_only_what_was_seen_on_its_own_floor(self) -> None:
        bodies = [body("a"), body("b", f=4)]
        kept = aggregate.own_floors(row(seen=seen(bodies)))["seen"]["body"]
        self.assertEqual([one["id"] for one in kept], ["a"])
        walked = row(unit="descent", seen=seen(bodies))
        self.assertEqual(len(aggregate.own_floors(walked)["seen"]["body"]), 2)

    def test_a_legacy_censored_fight_has_no_builds_or_counters(self) -> None:
        case = row(arm="legacy", finish={"open": True, "f": 3, "fight": OPEN_FIGHT})
        fight = aggregate.censored_fight(case)
        assert fight is not None
        self.assertNotIn("builds", fight["end"])
        self.assertNotIn("counters", fight["end"])
        built = {
            **OPEN_FIGHT,
            "builds": {"a": {"actor": "a"}},
            "counters": [{"rung": "chip"}],
        }
        ranked = aggregate.censored_fight(
            row(finish={"open": True, "f": 3, "fight": built})
        )
        assert ranked is not None
        self.assertEqual(ranked["end"]["builds"], [{"actor": "a"}])
        self.assertEqual(ranked["end"]["counters"], [{"rung": "chip"}])


class Mixes(unittest.TestCase):
    BODIES = (
        body("a", "heavy"),
        body("b"),
        body("c", "unique", "e:1"),
        body("d", "grunt", "e:2"),
        body("boss", "", ""),
    )

    def group(self, *contributors: str) -> str:
        case = row(seen=seen(list(self.BODIES)))
        return aggregate.group_of(list(contributors), aggregate.roster(case, 3))

    def test_a_group_is_one_mix_or_multiple_or_unknown(self) -> None:
        self.assertEqual(self.group("b"), "heavies")
        self.assertEqual(self.group("a", "b"), "heavies")
        self.assertEqual(self.group("c"), "rare")
        self.assertEqual(self.group("d"), "grunts")
        self.assertEqual(self.group("a", "c"), "multiple")
        self.assertEqual(self.group("a", "boss"), "unknown")
        self.assertEqual(self.group("a", "never-described"), "unknown")
        self.assertEqual(self.group(), "unknown")

    def test_the_same_actor_id_on_two_floors_is_two_bodies(self) -> None:
        case = row(seen=seen([body("a", "heavy"), body("a", "grunt", f=4)]))
        self.assertEqual(aggregate.roster(case, 3)["a"]["rank"], "heavy")
        self.assertEqual(set(aggregate.roster(case, 5)), set())

    def test_counters_are_tabled_by_group(self) -> None:
        counters = [
            {
                "rung": "chip",
                "pressure": 2.1,
                "contributors": ["a", "b"],
                "points_in_reach": 3,
            },
            {"rung": "turned", "pressure": 0.5, "contributors": ["boss"]},
        ]
        case = row({"3": [end(counters=counters)]}, seen=seen(list(self.BODIES)))
        lines = {line["group"]: line for line in aggregate.rung_mix_table([case])}
        self.assertEqual(lines["heavies"]["chip"], 1)
        self.assertEqual(lines["heavies"]["by_points"], {"3": {"chip": 1}})
        self.assertEqual(lines["unknown"]["by_points"], {"none": {"turned": 1}})

    def test_the_body_that_countered_is_not_its_encounters_mix(self) -> None:
        bodies = [body("a", "rare"), body("b"), body("c", "unique", "e:1")]
        counters = [
            {"rung": "chip", "pressure": 2.1, "contributors": ["a", "b"]},
            {"rung": "backlash", "pressure": 2.7, "contributors": ["b", "a"]},
            {"rung": "chip", "pressure": 2.1, "contributors": ["c"]},
        ]
        case = row({"3": [end(counters=counters)]}, seen=seen(bodies))
        (line,) = aggregate.rung_mix_table([case])
        self.assertEqual((line["group"], line["counters"]), ("rare", 3))
        self.assertEqual(
            line["by_attacker"],
            {"rare": {"chip": 1}, "grunt": {"backlash": 1}, "unique": {"chip": 1}},
        )

    def test_fatal_fights_keep_mixed_and_unclassified_apart(self) -> None:
        bodies = [
            *self.BODIES,
            body("e", "grunt", "e:1"),
        ]

        def fatal(*actors: str) -> str:
            built = [{"actor": actor, "points": 1, "spends": []} for actor in actors]
            fields = {"builds": built} if built else {}
            case = death({"3": [end(downings=1, **fields)]}, seen=seen(bodies))
            (line,) = aggregate.fatal_table([case])
            self.assertEqual((line["fights"], line["fatal"]), (1, 1))
            return str(line["group"])

        self.assertEqual(fatal("a"), "heavies")
        self.assertEqual(fatal("c"), "rare")
        self.assertEqual(fatal("a", "d"), "multiple_no_rare")
        self.assertEqual(fatal("a", "c"), "multiple_with_rare")
        # The rare's encounter was there, though only its grunt was met.
        self.assertEqual(fatal("a", "e"), "multiple_with_rare")
        self.assertEqual(fatal(), "unclassified")
        legacy = death({"3": [end(downings=1)]}, arm="legacy")
        self.assertEqual(aggregate.fatal_table([legacy]), [])

    def test_legacy_ranks_and_mixes_are_absent_not_zero(self) -> None:
        legacy = row(arm="legacy", seen=seen([body("a", None)], [strike("a")]))
        self.assertEqual(aggregate.rung_mix_table([legacy]), [])
        self.assertEqual(aggregate.build_table([legacy]), [])
        self.assertEqual(aggregate.blow_table([legacy]), [])
        self.assertEqual(
            [line["rank"] for line in aggregate.fell_table([legacy])], ["unranked"]
        )


class Kills(unittest.TestCase):
    def status(self, *strikes: Row, hp_max: float = 10.0) -> Row:
        case = row(seen=seen([body("a", hp_max=hp_max)], list(strikes)))
        (only,) = aggregate.struck_bodies(case)
        return only

    def test_a_clean_kill_counts_its_landed_strikes(self) -> None:
        missed = {
            "id": "a",
            "f": 3,
            "in": True,
            "outcome": "fail",
            "skills": 0,
            "met_by": "dodge",
        }
        got = self.status(missed, strike("a", 20.0), strike("a", 8.0), hp_max=20.0)
        self.assertEqual((got["status"], got["hits"], got["swings"]), ("clean", 2, 3))

    def test_a_kill_with_any_altered_strike_is_unclean(self) -> None:
        altered: dict[str, Row] = {
            "blocked": {"blocked": True},
            "typed": {"type": "fire"},
            "modified": {"modified": True},
            "skill": {"skills": 1},
        }
        for name, fields in altered.items():
            with self.subTest(name):
                got = self.status(
                    strike("a", 20.0, **fields), strike("a", 8.0), hp_max=20.0
                )
                self.assertEqual(got["status"], "unclean")

    def test_hp_lost_to_something_else_is_unclean(self) -> None:
        self.assertEqual(
            self.status(strike("a", 5.0), hp_max=20.0)["status"], "unclean"
        )

    def test_a_struck_body_left_standing_is_incomplete(self) -> None:
        self.assertEqual(
            self.status(strike("a", 20.0), hp_max=20.0)["status"], "incomplete"
        )

    def test_special_and_undescribed_bodies_are_not_ranked(self) -> None:
        bodies = [body("a", "", special=True)]
        case = row(seen=seen(bodies, [strike("a"), strike("z")]))
        self.assertEqual(
            [got["rank"] for got in aggregate.struck_bodies(case)],
            ["special", "unknown"],
        )


class Blows(unittest.TestCase):
    def test_a_purchase_a_refusal_a_miss_and_a_hit_are_four_things(self) -> None:
        bodies = [
            body("a", spends=["big_blow"]),
            body("b", spends=["big_blow"]),
            body("c", spends=["might"]),
        ]
        base = {"id": "a", "f": 3, "in": True, "outcome": "fail"}
        blows = [
            {**base, "striking": False, "thrown": True, "outcome": "success"},
            {**base, "striking": True, "thrown": False},
            {**base, "striking": True, "thrown": True},
        ]
        met = [
            {"actor": "a", "rank": "grunt", "spends": ["big_blow"]},
            {"actor": "c", "rank": "grunt", "spends": []},
        ]
        case = row(
            {"3": [end(builds=met), end(builds=met)]}, seen=seen(bodies, None, blows)
        )
        (line,) = aggregate.blow_table([case])
        got = tuple(
            line[name] for name in ("bought", "met", "refused", "swung", "landed")
        )
        self.assertEqual(got, (2, 1, 1, 1, 0))
        blows.append({**base, "striking": True, "thrown": True, "outcome": "success"})
        (line,) = aggregate.blow_table([case])
        self.assertEqual((line["swung"], line["landed"]), (2, 1))
        blows.append({**base, "striking": True, "thrown": False, "outcome": "success"})
        blows.append({**base, "striking": True, "thrown": True, "f": 4})
        (line,) = aggregate.blow_table([case])
        self.assertEqual((line["swung"], line["refused"], line["landed"]), (2, 2, 1))


class Pay(unittest.TestCase):
    def test_each_income_stays_in_its_own_column(self) -> None:
        paid = [defeat(level_ups=1), defeat("b")]
        case = row(defeats=paid, level_ups={"3": 2}, seen=seen([body("a"), body("b")]))
        (line,) = aggregate.pay_table([case])
        self.assertEqual((line["rank"], line["defeats"], line["xp"]), ("grunt", 2, 54))
        self.assertEqual((line["healed"], line["wasted"]), (20.0, 10.0))
        self.assertEqual((line["body_moved"], line["mana_moved"]), (25.0, 10.0))
        (other,) = aggregate.other_income_table([case])
        self.assertEqual((other["level_ups"], other["floor_clear_xp"]), (2, 55))
        self.assertNotIn("floor_clear_xp", line)

    def test_a_floor_that_was_not_cleared_pays_no_clear_xp(self) -> None:
        (other,) = aggregate.other_income_table([death({"3": [end()]})])
        self.assertEqual(other["floor_clear_xp"], 0)

    def test_a_defeat_that_moved_no_body_is_a_zero_and_a_heal_never_seen_is_a_failure(
        self,
    ) -> None:
        full = defeat()
        del full["body_moved"]
        (line,) = aggregate.pay_table([row(defeats=[full], seen=seen([body("a")]))])
        self.assertEqual((line["body_moved"], line["hp_full"]), (0.0, 0))
        full["heal"]["healed"] = 0.0
        (line,) = aggregate.pay_table([row(defeats=[full], seen=seen([body("a")]))])
        self.assertEqual(line["hp_full"], 1)
        unseen = defeat()
        del unseen["heal"]
        with self.assertRaises(KeyError):
            aggregate.pay_table([row(defeats=[unseen], seen=seen([body("a")]))])


class Reactions(unittest.TestCase):
    def test_a_strike_nothing_was_drawn_for_is_in_no_rate(self) -> None:
        strikes = [
            strike("a", met_by="none"),
            strike("a", met_by="counter", outcome="fail"),
            strike("a"),
            strike("a", met_by="none", opening=True),
        ]
        (line,) = aggregate.reaction_table(
            [row(seen=seen([body("a", "rare")], strikes))]
        )
        self.assertEqual((line["drawn"], line["none"], line["counter"]), (2, 1, 1))
        self.assertEqual(line["lead"], 1)
        self.assertAlmostEqual(line["expected_lead"], 0.28)
        bodies = [body("a"), body("b", "", special=True, archetype="the-bravest")]
        strikes = [strike("a", met_by="none"), strike("b", met_by="none")]
        (line,) = aggregate.reaction_table([row(seen=seen(bodies, strikes))])
        self.assertEqual((line["rank"], line["drawn"]), ("grunt", 1))
        self.assertAlmostEqual(line["expected_lead"], 0.07)


class Verify(unittest.TestCase):
    def test_a_full_plan_passes_and_a_duplicate_or_gap_fails(self) -> None:
        rows = [{**row(), **job} for job in runner.plan()]
        self.assertEqual(len(rows), 2079)
        self.assertEqual(aggregate.check_keys(rows), [])
        self.assertIn("missing", " ".join(aggregate.check_keys(rows[1:])))
        self.assertIn("duplicate", " ".join(aggregate.check_keys([*rows, rows[0]])))
        self.assertIn(
            "unplanned",
            " ".join(aggregate.check_keys([*rows, {**rows[0], "seed": 99}])),
        )

    def test_a_local_path_fails(self) -> None:
        self.assertEqual(aggregate.check_paths([row()]), [])
        for path in ("/home/someone/x", "/tmp/x", "/Users/someone/x", "tmp.8abcDEF123"):
            with self.subTest(path):
                self.assertEqual(len(aggregate.check_paths([row(note=path)])), 1)

    def test_twins_must_agree_on_all_but_frames(self) -> None:
        one, two = row(), row(observed=False)
        two["result"]["frames"] = 999
        self.assertEqual(runner.check_twins([one, two]), [])
        for change in ({"events_sha256": "bb"}, {"exit": 1}, {"result": None}):
            with self.subTest(change):
                self.assertEqual(len(runner.check_twins([one, {**two, **change}])), 1)
        moved = copy.deepcopy(two)
        moved["result"]["pace"]["3"]["ends"][0]["turns"] = 9
        self.assertEqual(len(runner.check_twins([one, moved])), 1)

    def test_t1_must_not_change_what_both_builds_report(self) -> None:
        legacy = row(arm="legacy", observed=False)
        older = row(arm="pre-t1", observed=False)
        del older["result"]["pace"]["3"]["ends"][0]["hp_lost"]
        self.assertEqual(aggregate.check_t1([legacy, older]), [])
        newer = copy.deepcopy(older)
        newer["result"]["pace"]["3"]["ends"][0]["added_later"] = 1
        self.assertEqual(aggregate.check_t1([legacy, newer]), [])
        defends = {**legacy, "policy": "defend", "result": death({})["result"]}
        self.assertEqual(aggregate.check_t1([legacy, defends, older]), [])
        for name, value in (("reason", "timeout"), ("deaths", 1), ("path", [])):
            with self.subTest(name):
                changed = copy.deepcopy(older)
                changed["result"][name] = value
                self.assertEqual(len(aggregate.check_t1([legacy, changed])), 1)
        failed = {**older, "result": None}
        self.assertEqual(len(aggregate.check_t1([legacy, failed])), 1)
        self.assertEqual(aggregate.check_t1([{**legacy, "result": None}, failed]), [])
        turned = copy.deepcopy(older)
        turned["result"]["pace"]["3"]["ends"][0]["turns"] = 7
        self.assertEqual(len(aggregate.check_t1([legacy, turned])), 1)
        shorter = copy.deepcopy(older)
        shorter["result"]["pace"]["3"]["ends"] = []
        self.assertEqual(len(aggregate.check_t1([legacy, shorter])), 1)
        floorless = copy.deepcopy(older)
        floorless["result"]["pace"] = {}
        self.assertEqual(len(aggregate.check_t1([legacy, floorless])), 1)

    def test_every_lethal_strike_must_be_paid(self) -> None:
        paid = row(seen=seen([body("a")], [strike("a")]), defeats=[defeat()])
        self.assertEqual(aggregate.check_lethal_paid(paid), [])
        self.assertEqual(len(aggregate.check_lethal_paid({**paid, "defeats": []})), 1)
        standing = row(seen=seen([body("a")], [strike("a", 20.0)]))
        self.assertEqual(aggregate.check_lethal_paid(standing), [])

    def test_plain_strikes_must_reconcile_including_an_open_fight(self) -> None:
        strikes = [
            strike("a", 30.0),
            strike("a", 18.0, blocked=True),
            strike("a", 9.0, damage=5.0),
            strike("a", 9.0, **{"in": False}),
            {name: value for name, value in strike("a").items() if name != "dealt"},
        ]
        closed = {"3": [end(plain_strikes=[{"damage": 12.0}])]}
        still_open = {
            "open": True,
            "f": 3,
            "fight": {**OPEN_FIGHT, "plain_strikes": [{"damage": 5.0}]},
        }
        case = row(closed, seen=seen([], strikes), finish=still_open)
        self.assertEqual(aggregate.check_plain(case), [])
        self.assertEqual(
            len(aggregate.check_plain(row(closed, seen=seen([], strikes)))), 1
        )

    def test_costs_must_reconcile_including_an_open_fight(self) -> None:
        closed = {"3": [end(hp_healed=10.0, heal_wasted=5.0, body_refunded=12.5)]}
        outside = defeat("c")
        outside["heal"] = {**outside["heal"], "in": False}
        self.assertEqual(
            aggregate.check_costs(row(closed, defeats=[defeat(), outside])), []
        )
        for name in ("hp_healed", "heal_wasted", "body_refunded"):
            with self.subTest(name):
                off = {"3": [{**closed["3"][0], name: 1.0}]}
                self.assertEqual(
                    len(aggregate.check_costs(row(off, defeats=[defeat()]))), 1
                )
        costs = {
            **OPEN_FIGHT["costs"],
            "hp_healed": 10.0,
            "heal_wasted": 5.0,
            "body_refunded": 12.5,
        }
        still_open = {"open": True, "f": 3, "fight": {**OPEN_FIGHT, "costs": costs}}
        case = row(closed, defeats=[defeat(), defeat("b")], finish=still_open)
        self.assertEqual(aggregate.check_costs(case), [])

    def test_a_counters_first_contributor_is_the_body_struck(self) -> None:
        counter = {"rung": "chip", "pressure": 2.1, "contributors": ["a", "b"]}
        met = strike("a", met_by="counter", pressure=2.1)
        case = row({"3": [end(counters=[counter])]}, seen=seen([], [strike("b"), met]))
        self.assertEqual(aggregate.check_attackers(case), [])
        for name, other in {
            "another body": [{**met, "id": "b"}],
            "another pressure": [{**met, "pressure": 1.0}],
            "no such strike": [],
        }.items():
            with self.subTest(name):
                wrong = {**case, "seen": seen([], other)}
                self.assertEqual(len(aggregate.check_attackers(wrong)), 1)
        legacy = row(arm="legacy", seen=seen([], [met]))
        self.assertEqual(aggregate.check_attackers(legacy), [])

    def test_hp_must_come_from_a_fight_or_a_kill(self) -> None:
        def ended(hp: float, **fields: Any) -> Row:
            fights = {"3": [end(hp_lost=30.0, **fields)]}
            return row(
                fights, defeats=[defeat()], finish={"open": False, "hp": hp, "f": 3}
            )

        self.assertEqual(aggregate.check_hp(ended(80.0)), [])
        self.assertEqual(len(aggregate.check_hp(ended(100.0))), 1)
        self.assertEqual(aggregate.check_hp(ended(100.0, downings=1)), [])

    def test_a_death_needs_a_fight_that_downed_the_player(self) -> None:
        self.assertEqual(aggregate.check_deaths(death({"3": [end(downings=1)]})), [])
        self.assertEqual(aggregate.check_deaths(row()), [])
        still_open = {"open": True, "f": 3, "fight": OPEN_FIGHT}
        self.assertEqual(
            aggregate.check_deaths(death({"3": [end()]}, finish=still_open)), []
        )
        self.assertEqual(len(aggregate.check_deaths(death({"3": [end()]}))), 1)

    def test_verify_reads_every_check(self) -> None:
        rows = [{**row(), **job} for job in runner.plan()]
        for job in rows:
            if not job["observed"]:
                del job["seen"], job["finish"]
        self.assertEqual(aggregate.verify(rows), [])
        self.assertEqual(
            aggregate.verify([{**job, "result": None} for job in rows]), []
        )
        lethal = strike("a", blocked=True)
        lost = [{**job, "result": None} for job in rows]
        for job in lost:
            if job["observed"]:
                job["seen"] = seen([], [lethal])
        self.assertEqual(aggregate.verify(lost), [])
        breaks: dict[str, Row] = {
            "paid no XP": {"seen": seen([], [lethal])},
            "plain strikes do not reconcile": {"seen": seen([], [strike("a", 30.0)])},
            "hp_healed is off": {"defeats": [defeat()]},
            "neither a fight nor a kill": {
                "finish": {"open": False, "hp": 50.0, "f": 3}
            },
            "no fight on its last floor": {
                "result": death({"3": [end()]})["result"],
                "exit": 1,
            },
            "is not the body struck": {
                "seen": seen([], [strike("a", 30.0, blocked=True, met_by="counter")])
            },
            "missing run": {"seed": 99},
            "local path": {"note": "/home/someone"},
            "observed twin differs": {"events_sha256": "bb"},
        }
        index = next(i for i, job in enumerate(rows) if job["observed"])
        for problem, change in breaks.items():
            with self.subTest(problem):
                broken = [*rows[:index], {**rows[index], **change}, *rows[index + 1 :]]
                self.assertIn(problem, " ".join(aggregate.verify(broken)))
        index = next(i for i, job in enumerate(rows) if job["arm"] == "pre-t1")
        other = {**rows[index], "result": death({"3": [end()]})["result"]}
        broken = [*rows[:index], other, *rows[index + 1 :]]
        self.assertIn("instrumented baseline", " ".join(aggregate.verify(broken)))


class Builds(unittest.TestCase):
    def test_fights_are_split_by_what_the_bodies_met_had_bought(self) -> None:
        bodies = [body("a", "heavy", spends=["guard", "might"]), body("b")]
        built = [
            {"actor": "a", "points": 2, "spends": ["guard", "might"]},
            {"actor": "b", "points": 1, "spends": []},
        ]
        fights = [
            end(builds=built, hp_lost=8.0, downings=1, rung_chip=1),
            end(builds=built[1:]),
            end(),
        ]
        case = row({"3": fights}, seen=seen(bodies, [strike("a", 20.0), strike("b")]))
        lines = {
            (line["spend"], line["present"], line["points"]): line
            for line in aggregate.spend_table([case])
        }
        fought = {
            key: (line["fights"], line["with_downing"]) for key, line in lines.items()
        }
        self.assertEqual(fought["guard", True, 3], (1, 1))
        self.assertEqual(fought["guard", False, 1], (1, 0))
        self.assertEqual(fought["speed", False, 3], (1, 1))
        self.assertEqual(lines["guard", True, 3]["hp_lost"], 8.0)
        self.assertEqual({key[1] for key in lines if key[0] == "speed"}, {False})
        (met,) = aggregate.met_table([case])
        self.assertEqual(
            (met["group"], met["fights"], met["with_downing"]), ("heavies", 2, 1)
        )
        self.assertEqual((met["chip"], met["fatal"], met["points"]), (1, 0, 4))
        struck = {line["rank"]: line for line in aggregate.build_table([case])}
        self.assertEqual(
            (struck["heavy"]["spends"], struck["heavy"]["incomplete"]),
            ("guard+might", 1),
        )
        self.assertEqual(
            (struck["grunt"]["clean"], struck["grunt"]["clean_hits"]), (1, 1)
        )
        self.assertEqual(struck["heavy"]["clean_hits"], 0)

    def test_a_spend_is_compared_only_at_equal_points_and_band(self) -> None:
        def line(
            points: int, present: bool, fights: int, lost: float, band: str = "3-4"
        ) -> Row:
            return {
                "band": band,
                "points": points,
                "present": present,
                "fights": fights,
                "hp_lost": lost,
            }

        alone = line(9, True, 50, 5000.0)
        lines = [
            line(3, True, 1, 30.0),
            line(3, False, 3, 30.0),
            alone,
            line(9, False, 5, 0.0, "5-9"),
        ]
        self.assertEqual(aggregate.spend_effect(lines, "hp_lost"), (4, 20.0))
        two = [*lines, line(4, True, 2, 20.0), line(4, False, 2, 20.0)]
        fights, effect = aggregate.spend_effect(two, "hp_lost")
        self.assertEqual(fights, 8)
        self.assertAlmostEqual(effect, 20.0 * 0.75 / 1.75)
        self.assertEqual(aggregate.spend_effect([alone], "hp_lost"), (0, 0.0))

    def test_only_a_stalled_runs_idle_fights_are_left_out_of_the_spends(self) -> None:
        built = [{"actor": "a", "points": 2, "spends": ["guard"]}]
        fights = [end(builds=built, turns=3, hp_lost=8.0), end(builds=built)]
        stuck = result({"3": fights}, status="failed", reason="timeout")
        cases = {
            "incomplete": (row(result=stuck), 1),
            "cleared": (row({"3": fights}), 2),
            "death": (death({"3": fights}), 2),
        }
        for name, (case, counted) in cases.items():
            with self.subTest(name):
                lines = aggregate.spend_table([case])
                (guard,) = (line for line in lines if line["spend"] == "guard")
                self.assertEqual((guard["fights"], guard["hp_lost"]), (counted, 8.0))

    def test_the_floor_bands(self) -> None:
        bands = [aggregate.band_of(floor) for floor in (2, 3, 4, 5)]
        self.assertEqual(bands, ["0-2", "3-4", "3-4", "5-9"])

    def test_clean_hits_are_split_by_guard(self) -> None:
        bodies = [
            body("a", "heavy", spends=["guard"]),
            body("b", "heavy"),
            body("c", "heavy"),
        ]
        case = row(seen=seen(bodies, [strike("a"), strike("b"), strike("c", 9.0)]))
        (line,) = aggregate.fell_table([case])
        self.assertEqual((line["struck"], line["clean"], line["unclean"]), (3, 2, 1))
        self.assertEqual(line["clean_hits"], {"1": 2})
        self.assertEqual(line["clean_hits_by_guard"], {"1": {"1": 1}, "0": {"1": 1}})
        legacy = row(arm="legacy", seen=seen([body("a", None)], [strike("a")]))
        self.assertNotIn("clean_hits_by_guard", aggregate.fell_table([legacy])[0])


class Shares(unittest.TestCase):
    def test_pay_is_read_against_the_floors_whole_pay(self) -> None:
        doc = {
            "f": 3,
            "heal_on_kill": 0.5,
            "pool_on_defeat": {"body": 0.25, "mana": 0.15},
        }
        watched = seen([body("a", tier=1)])
        watched["floor"] = [doc]
        case = row(defeats=[defeat(xp=30), defeat("gone")], seen=watched)
        (line,) = aggregate.share_table([case])
        self.assertEqual(line["xp"], {"n": 1, "low": 0.333, "high": 0.333})
        self.assertEqual(line["heal"]["low"], 0.3)
        self.assertEqual((line["body"]["low"], line["mana"]["low"]), (0.333, 0.333))
        full = defeat(xp=30, body_after=150.0, mana_after=100.0)
        (line,) = aggregate.share_table([row(defeats=[full], seen=watched)])
        self.assertNotIn("body", line)
        self.assertNotIn("mana", line)


class Report(unittest.TestCase):
    def test_text_tables_pool_sums_and_histograms(self) -> None:
        lines = [
            {"floor": 3, "n": 1, "hits": {"1": 2}},
            {"floor": 3, "n": 2, "hits": {"1": 1, "2": 1}},
        ]
        self.assertEqual(aggregate.pooled(lines, "floor"), {(3,): {"n": 3}})
        self.assertEqual(aggregate.histogram(lines, "hits"), "1:3 2:1")
        self.assertEqual(aggregate.histogram([], "hits"), "-")
        self.assertEqual(aggregate.text({"a": 1, "b": 0}, "a | b"), "1 | 0")
        self.assertEqual(
            aggregate.per({"fights": 4, "hp": 10}, "fight", "hp"), {"hp/fight": 2.5}
        )

    def test_the_report_keeps_censored_fights_out_of_the_rungs(self) -> None:
        roster = [
            body("a", "heavy", tier=0, attributes={"str": 50.0}),
            body("b", "heavy", tier=0, attributes={"str": 50.0}),
        ]
        counter = {
            "rung": "chip",
            "pressure": 2.1,
            "contributors": ["a"],
            "points_in_reach": 2,
        }
        still_open = {"open": True, "f": 3, "fight": OPEN_FIGHT}
        watched = seen(roster, [strike("a", met_by="none")])
        doc = {
            "f": 3,
            "point_total": 4,
            "heal_on_kill": 1.0,
            "pool_on_defeat": {"body": 0.25, "mana": 0.15},
        }
        watched["floor"] = [doc]
        case = row(
            {"3": [end(counters=[counter], rung_chip=1, strikes_landed=2)]},
            seen=watched,
            finish=still_open,
        )
        twin = {**case, "observed": False}
        tables = aggregate.all_tables([case, twin])
        (fatal,) = tables["fatal_fights"]
        tables["fatal_fights"] = [{**fatal, "floor": 2, "fights": 50}, fatal]
        out = list(aggregate.report(tables))
        self.assertIn("start plain unclassified | 1 0", out)
        self.assertIn("start plain head 3 | 1 2 1 | 0 0 1 0", out)
        self.assertIn("start plain survived heavies | 1 0 0 1 0", out)
        self.assertIn("start plain 2 | 0 0 1 0", out)
        self.assertIn("start head 3 heavy | 1 1 0 0 | 1:1", out)
        self.assertIn("start 3 0 | 1:1", out)
        self.assertIn("start plain heavy | 1 0 0 1 0", out)
        self.assertIn("start plain head | 1 | 3 0 0 0 | 0 0", out)
        self.assertIn("start plain head | 1 0 0", out)


class Census(unittest.TestCase):
    def test_a_floor_is_counted_once_and_bundled_floors_stay_apart(self) -> None:
        attributes = {"str": 58.0}
        bodies = [
            body(
                "a", "heavy", "encounter:3:0", attributes=attributes, spends=["might"]
            ),
            *(
                body(name, "grunt", "encounter:3:0", attributes=attributes)
                for name in "bc"
            ),
            body("d", "unique", "encounter:3:1", attributes=attributes),
            body("e", "", None, attributes=attributes),
        ]
        roster = seen(bodies)
        roster["floor"] = [{"f": 3, "point_total": 7, "bias": "rare", "seed": 1}]
        rows = [
            row(seen=roster),
            row(seen=roster, policy="defend"),
            row(seen=roster, unit="descent"),
        ]
        (line,) = aggregate.census_table(rows)
        self.assertEqual((line["floor"], line["floors"], line["pool"]), (3, 1, 26))
        self.assertEqual(
            (line["placed_min"], line["largest"], line["encounters"]), (7, 4, 2)
        )
        self.assertEqual((line["heavies"], line["rare"], line["grunts"]), (1, 1, 0))
        self.assertEqual((line["biased"], line["uniques"], line["rares"]), (1, 1, 1))
        self.assertEqual((line["chip_floors"], line["source"]), (1, "generated"))
        self.assertEqual(aggregate.census_table([row(arm="legacy")]), [])
        pressure = 4 / (1 + math.exp(-8 / 25))
        self.assertAlmostEqual(line["chip_pressure_min"], pressure, places=3)
        self.assertEqual(line["spends"], {"might": 1})

    def test_only_a_big_enough_heavy_or_rare_encounter_can_hold_the_chip(self) -> None:
        def held(*ranks: str) -> list[Row]:
            return [body(rank, rank, attributes={"str": 50.0}) for rank in ranks]

        self.assertEqual(aggregate.chip_pressure(held("heavy", "heavy")), 2.0)
        self.assertEqual(aggregate.chip_pressure(held("rare")), 0.0)
        self.assertEqual(aggregate.chip_pressure(held(*["grunt"] * 4)), 0.0)


class Parser(unittest.TestCase):
    LOG = """\
E1 {"k":"floor","f":3,"in":false}
E1 {"k":"body","f":3,"in":false,"id":"a"}
FULL_RUN_FLOOR floor=3 rooms=2 stairs=x
E1 {"k":"dealt","f":3,"in":true,"id":"a","damage":12.0,"lethal":true}
progress: player:1 level-up 1 awards 3 attribute point(s), 3 unspent
progress: gained 27 XP for defeating a
E1 {"k":"heal","f":3,"in":true,"healed":1.0,"mana":50.0}
E1 {"k":"refund","f":3,"in":true,"body":12.5}
progress: defeat refund victor=player:1 body=112.5 mana=55.0
event: player:1 strike success
E1 {"k":"strike","f":3,"in":true,"id":"a","outcome":"success"}
E1 {"k":"strike","f":3,"in":true,"id":"b","outcome":"fail"}
progress: player:1 level-up 2 awards 3 attribute point(s), 6 unspent
FULL_RUN_CLEAR floor=3 count=1
progress: gained 9 XP for defeating b
panel_resolved: player:1 struggle fail paid_with=hp_max cost=10.0
SCRIPT ERROR: x
E1 {"k":"finish","f":3,"in":false,"open":false}
FULL_RUN_RESULT {"status":"passed"}
"""

    def test_a_log_becomes_one_row(self) -> None:
        got = runner.parse(self.LOG, 3)
        first, second = got["defeats"]
        self.assertEqual(
            (first["xp"], first["level_ups"], first["body_moved"]), (27, 1, 12.5)
        )
        self.assertEqual((first["mana_after"], first["heal"]["mana"]), (55.0, 50.0))
        self.assertEqual(second, {"f": 3, "id": "b", "xp": 9, "level_ups": 0})
        self.assertEqual(got["level_ups"], {"3": 2})
        self.assertEqual(got["panels"], {"3": {"struggle_fail": 1}})
        self.assertEqual((got["error_lines"], got["events"]), (1, 1))
        landed, missed = got["seen"]["strike"]
        self.assertTrue(landed["dealt"]["lethal"])
        self.assertNotIn("dealt", missed)
        self.assertFalse(got["finish"]["open"])

    def test_a_log_with_no_result_or_observer_says_so_by_absence(self) -> None:
        got = runner.parse("event: a strike success", 3)
        self.assertIsNone(got["result"])
        self.assertNotIn("seen", got)
        self.assertNotIn("finish", got)

    def test_compaction_refuses_a_floor_list_that_is_not_its_fights(self) -> None:
        fights = {
            "3": [
                end(plain_strikes=[{"damage": 1.0}]),
                end(plain_strikes=[{"damage": 2.0}]),
            ]
        }
        good = result(fights)
        good["pace"]["3"]["plain_strikes"] = [{"damage": 1.0}, {"damage": 2.0}]
        self.assertNotIn("plain_strikes", runner.compact(good)["pace"]["3"])
        bad = result(fights)
        bad["pace"]["3"]["plain_strikes"] = [{"damage": 1.0}]
        with self.assertRaises(ValueError):
            runner.compact(bad)


if __name__ == "__main__":
    unittest.main()
