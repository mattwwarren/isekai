"""Checks for `aggregate.py` and the runner's log parser on synthetic rows.

usage: python3 -B test_aggregate.py

Manual and stdlib only; not part of CI. The rules here are the ones easy to get silently
wrong: a missing observation is not a zero, and one kind of run, fight or kill is not another.
"""

import copy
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
        "seen": {"floor": [{"f": 3}], "body": [], "strike": [], "blow": []},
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
        "floor": [{"f": 3}],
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
        self.assertEqual(line["body_moved"], 0.0)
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
        for name, value in (("reason", "timeout"), ("deaths", 1), ("path", [])):
            with self.subTest(name):
                changed = copy.deepcopy(older)
                changed["result"][name] = value
                self.assertEqual(len(aggregate.check_t1([legacy, changed])), 1)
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
        breaks: dict[str, Row] = {
            "unpaid": {"seen": seen([], [strike("a", blocked=True)])},
            "plain": {"seen": seen([], [strike("a", 30.0)])},
            "costs": {"defeats": [defeat()]},
            "deaths": {"result": death({"3": [end()]})["result"], "exit": 1},
            "keys": {"seed": 99},
            "paths": {"note": "/home/someone"},
            "twins": {"events_sha256": "bb"},
        }
        index = next(i for i, job in enumerate(rows) if job["observed"])
        for name, change in breaks.items():
            with self.subTest(name):
                broken = [*rows[:index], {**rows[index], **change}, *rows[index + 1 :]]
                self.assertNotEqual(aggregate.verify(broken), [])
        index = next(i for i, job in enumerate(rows) if job["arm"] == "pre-t1")
        broken = [
            *rows[:index],
            {**rows[index], "result": death({"3": [end()]})["result"]},
            *rows[index + 1 :],
        ]
        self.assertNotEqual(aggregate.verify(broken), [])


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
            (line["spend"], line["present"]): line
            for line in aggregate.spend_table([case])
        }
        self.assertEqual(
            (lines["guard", True]["fights"], lines["guard", False]["fights"]), (1, 1)
        )
        self.assertEqual(
            (lines["guard", True]["hp_lost"], lines["guard", True]["points"]), (8.0, 3)
        )
        self.assertEqual(
            (lines["speed", False]["fights"], lines["speed", False]["with_downing"]),
            (2, 1),
        )
        self.assertNotIn(("speed", True), lines)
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
        self.assertAlmostEqual(
            line["reserved_pressure_min"],
            4 / (1 + 2.718281828459045 ** (-8 / 25)),
            places=3,
        )
        self.assertEqual(line["spends"], {"might": 1})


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
