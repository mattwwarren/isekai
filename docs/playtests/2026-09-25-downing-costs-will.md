# Downing costs will — 2026-09-25

RFC 0007 settle-on-review 6 (`#376`, PR #380): each downing now costs will on
its own, no verb involved, rising with the same downing ordinal the ratchet
(D-RATCHET) uses. Once a downed body's will empties, a chance roll decides
death or hijack: death is the same nothing-left door D-DEATH's unpayable
fallthrough already uses; hijack stands the body up as a D-SOCIAL break
(default `follow`, attention on `downed_by`) at `hijack_stand_hp`. The panel
now shows the death/hijack split beside its other odds. This capture drives
the same scripted downed episode the 2026-09-24 downing-ratchet and
let-go-and-rebirth reports used, to put the new break-odds line on video. The
will drop itself has no on-screen number (there is no will bar), so it is
confirmed from source, not from a frame. The death-or-hijack roll, the
`follow` hijack itself, and `hijack_stand_hp` all need a downing that empties
will in one shot or a body downed twice inside one scripted run — neither is
reachable with the existing `play_driver.gd` surface — so they are evidenced
at the unit level instead.

Decisions this is evidence for: D-RATCHET's second paragraph
(`ARCHITECTURE.md:430-444`), and D-DEATH's will-broken death trigger
(`ARCHITECTURE.md:396-397`). This report is evidence, not the contract.

## Setup

Branch `docs/376-playtest`, created from `origin/main` at `98368c2`
("feat(downed): downing costs will, death or hijack on break (#376) (#380)")
— `origin/main`'s tip
when the capture ran, confirmed with `git rev-parse HEAD`. No `game/`,
`oracle/`, or `contract/` files were touched; `git status` shows only this
report and its captures as new.

**Ports.** A live `godot` process was already bound to UDP 7777, and another
process (`isekai-linux.x8`) already held UDP 7779 — both other concurrent
work, neither touched or killed. This capture ran offline (no `--oracle=` —
the downing-cost will roll is pure local `RunState`/`DownedResolver`/
`GameOverFlow` logic, nothing an oracle observes), so only the game's own
listen port mattered; it used `--port=7778` to stay clear of both. Dev
Postgres (`isekai-oracle-postgres`) was not needed and not touched.

## Reaching a scripted downing (no code change)

PR #380 touches no file under `game/tools/play/`, so `play_driver.gd`'s
surface is exactly what the 2026-09-24 reports already documented — no new
flag exists for this ticket. Reused the same method: `--death-frame=5` downs
the player at spawn, and the default `_DOWNED_OPTION_SCHEDULE`
(`game/tools/play/play_driver.gd:98-107`) presses aggress, escape, then call
out at fixed offsets after the down; the default schedule's own source hook
(`_DOWNED_SOURCE_SCHEDULE`, `play_driver.gd:124-126`) targets a scar at
offset 9, so aggress/escape/call-out all resolve against the scar, not the
ceiling — the same pre-existing `#352` behavior the let-go-and-rebirth report
already noted, not new here.

**This is also the ceiling of what a no-code-change capture can drive for
this ticket specifically, for two independent reasons, both already filed:**

1. **No existing flag can empty a fresh body's will in a single downing.**
   `downing_will_cost_for(1, params)` is `downing_will_cost_base = 20.0`
   (`game/resources/downed_panel_params.gd:73`) against a default
   `will_max = 100.0` (`game/actors/actor.gd:36`) — a first downing costs 20
   of 100 will, leaving 80. No `play_driver.gd` flag lowers `will`/`will_max`
   or raises `downing_will_cost_base` before the forced kill; reaching zero
   would need either a driver flag to start a body with less will, or enough
   repeated downings inside one run to walk the ratchet-scaled cost down to
   zero, and reason 2 below already rules out a second downing on the
   existing surface. This is the same class of gap the 2026-09-24
   downing-ratchet report filed as `#357` for a second downing; this ticket's
   ambiguities scan (issue #376, "Pending Verification Scan") independently
   confirms no `hijack`/`downing_will`/`will_cost` driver hook exists.
2. **A second downing cannot be reached at all**, for the same structural
   reason the downing-ratchet report already recorded: `play_driver.gd` takes
   exactly one `--death-frame=<N>` and its own `_report_frame()`
   (`play_driver.gd:238-254`) ends the run a fixed span after the first
   downing resolves. `#357` (filed 2026-09-24, still open) is exactly this
   gap.

Both gaps are structural, filed under `#357`, and not something a docs-only
capture branch can close.

## The capture

```bash
godot --rendering-method gl_compatibility --path game \
  res://tools/play/play_main.tscn \
  --write-movie <scratch>/f.png --fixed-fps 30 --quit-after 200 \
  -- --death-frame=5 --seed=1 --skip-intro --realtime --port=7778 --world=world-1
```

122 frames recorded. 4 are committed under
`docs/playtests/captures/2026-09-25-downing-costs-will/`.

The local stdout log, in order:

```
downed: player:1 downed by play:driver (downing #1)
panel_resolved: player:1 aggress fail paid_with=scar cost=1.0
panel_resolved: player:1 escape success paid_with=scar cost=1.0
panel_resolved: player:1 call_out success paid_with=scar cost=1.0
event: enemy:room:1:0:0 intimidate success
event: player:1 strike success
event: player:1 strike fail
event: enemy:room:1:0:0 strike success
PLAY_EVENTS total=4 verbs={ "intimidate/success": 1, "strike/success": 2, "strike/fail": 1 }
```

This is byte-for-byte the same log the 2026-09-24 let-go-and-rebirth report's
run C recorded at the same seed and schedule one commit earlier — the
downing-cost will change alters no observable behavior on this particular
run's path (will stays above zero throughout, so `_resolve_broken_will_while_downed`
never fires).

## What was observed

**1. The panel's status line now carries the death/hijack break odds, on
every downed frame, not only once will is already broken.**
`docs/playtests/captures/2026-09-25-downing-costs-will/f00000009.png` (frame
9, the panel just opened, before any press): "DOWNED  •  ceiling 100  •
paying with Ceiling  •  will break: 50% death / 50% hijack" — the fourth
segment `refresh()` now splices in (`game/ui/downed_panel.gd:123-130`),
produced by `_break_odds_label` (`downed_panel.gd:299-301`) reading
`DownedResolver.hijack_chance_for(params)` (`game/combat/downed_resolver.gd:180-181`)
straight off the default `downing_break_hijack_chance = 0.5`
(`game/resources/downed_panel_params.gd:79`): even odds, printed as "50%
death / 50% hijack". This line is unconditional — it shows the *tunable's*
odds, not whether this body's will has actually broken, matching the shipped
unit test `test_the_panel_shows_the_death_and_hijack_break_odds`
(`game/tests/test_downed_break.gd:266-274`), which also downs a player whose
will stays positive and still asserts the string contains both percentages.

**2. The odds line is unaffected by which source is paying.**
`docs/playtests/captures/2026-09-25-downing-costs-will/f00000020.png` (frame
20, one frame after aggress resolves and the payer has cycled to Scar):
"DOWNED  •  ceiling 92  •  paying with Scar  •  will break: 50% death / 50%
hijack" — the break-odds segment is identical text to frame 9's, since
`_break_odds_label` takes only `params`, never the selected payer.

**3. The ordinary downed→spend→stand arc is otherwise unchanged in shape.**
`f00000058.png` (frame 58, one frame after call out lands): the panel is
gone — `ends_downed` was true, so the body stood, still carrying the
exhaustion tint from the scripted kill.
`f00000121.png` (the run's last frame): the body has moved into the adjacent
room and is in ordinary combat against a hostile. Neither frame shows any
will-related change in shape from the 2026-09-24 reports' equivalent frames.

**4. The downing cost itself, and the will value it changes, are not shown
anywhere on screen — confirmed by reading the code path this run took, not
from a frame.** `GameOverFlow.handle_downed` calls
`_apply_downing_will_cost(player, downing_ordinal)`
(`game/scenes/game_over_flow.gd:63-67`), which sets
`player.will = maxf(0.0, player.will - cost)`
(`game_over_flow.gd:112-114`) with
`cost := DownedResolver.downing_will_cost_for(1, params) == 20.0`
(`downed_resolver.gd:171-174`) for this run's single downing — `will` goes
from `100.0` to `80.0`. Nothing in `DownedPanel` prints a will number
(`grep -n "will" game/ui/downed_panel.gd` matches only the new odds label and
its own doc comment), and `will` stays above zero for the whole run, so
`_resolve_broken_will_while_downed` (`game_over_flow.gd:124-133`) is never
reached — nothing to see in the log either.

## What is not shown, and why

**A downing that empties will, the death-vs-hijack roll, the `follow` hijack
standing a body back up, and `hijack_stand_hp` keeping it targetable —
essentially all of this ticket's acceptance criteria beyond the panel's odds
line.** Blocked by the two structural gaps in "Reaching a scripted downing"
above: no existing `play_driver.gd` flag can drop a fresh body's will to zero
in one downing, and none can force a second downing inside one scripted run
to let the ratchet-scaled cost do it cumulatively. Reaching either would need
a `game/tools/play/play_driver.gd` change — a flag to start or drain a body's
will, or a flag to force a second kill — filed as `#357`. Evidenced instead
at the unit level, same commit, `game/tests/test_downed_break.gd` (14/14
passing, see Regression evidence):

- `test_downing_will_cost_is_the_base_on_the_first_downing`,
  `test_downing_will_cost_rises_by_the_step_per_later_downing`,
  `test_downing_will_cost_never_exceeds_the_cap` — the will-cost curve itself
  (base 20.0 / step 15.0 / cap 80.0).
- `test_hijack_chance_reads_the_configured_param`,
  `test_rolls_hijack_is_deterministic_at_the_chance_extremes` — the roll's
  odds and its determinism at the 0.0/1.0 extremes.
- `test_duration_ms_for_covers_all_five_break_states` — `SocialParams.duration_ms_for`
  across `yield`/`flee`/`extract`/`betray`/`follow`, including `extract`
  sharing `flee`'s duration.
- `test_a_downing_lowers_will_by_the_configured_amount`,
  `test_a_bodys_second_downing_costs_more_will_than_its_first` — the ordinal
  scaling, through the authority path (`GameOverFlow.handle_downed`).
- `test_a_downing_that_does_not_empty_will_falls_through_to_the_ordinary_panel`
  — the guard this capture's own run exercised on video (will stays
  positive, panel opens normally).
- `test_a_will_broken_downing_still_reports_the_downed_frame` — the `downed`
  frame still carries `downing_ordinal` even on a will-breaking downing.
- `test_a_downing_that_empties_will_and_always_hijacks_drives_the_body_instead_of_dying`
  — seeded branch 1: `is_downed == false`, `is_dead == false`,
  `will_break_state == params.downing_break_hijack_state` (`follow`),
  `attention_id == player.downed_by`, `will` restored to `will_max`, `hp ==
  hijack_stand_hp`, and the downed panel closed.
- `test_a_hijacked_body_is_an_opponent_during_and_after_the_break` — the
  `hijack_stand_hp` fix: `Actor.is_opponent_of` returns true both during the
  break and once it expires, closing the soft-lock a hijacked body at
  `hp == 0` would otherwise hit.
- `test_a_downing_that_empties_will_and_always_kills_dies_with_nothing_kept`
  — seeded branch 2: dies with nothing kept, same door as D-DEATH's
  unpayable fallthrough.
- `test_the_panel_shows_the_death_and_hijack_break_odds` — the exact line
  this capture put on video, pinned at the unit level with a non-50/50
  chance (30%) to catch a swapped death/hijack percentage.

**No two-client or Android pass, no fresh full regression suite** — same
scope as every prior report in this series; only the two suites below were
run, to confirm the specific behavior this report is about.

## Anything that looked wrong

- **`ARCHITECTURE.md`'s own D-RATCHET text still reads as not-yet-built.**
  `ARCHITECTURE.md:437-438`: "This is decided but not yet built: until #376
  ships, no downing costs will and no such roll runs." `#376` shipped as PR
  #380, already on `main` at this branch's base commit (`98368c2`), with the
  code this report captured. The sentence is now stale — it describes a
  state this very commit has already ended. Not fixed here (no
  `ARCHITECTURE.md` edit is in scope for this report), just flagged.
- The now-familiar `contract: isekai/contract_root is unset` push_warning on
  every launch; pre-existing, unrelated, falls back correctly.
- `play_driver.gd`'s default schedule still schedules struggle last, after
  call-out, so this capture (like every prior one in this series using the
  default schedule) never presses struggle before the panel closes; not new
  to this ticket, already noted in the 2026-09-24 downing-ratchet report.

## Regression evidence

```
scripts/game-tests.sh -a tests/test_downed_break.gd
scripts/game-tests.sh -a tests/test_downed_panel.gd
```

Run separately, each in the foreground with a timeout, at `98368c2`:

- `test_downed_break.gd`: **14/14 test cases, 0 errors, 0 failures, 0 flaky,
  0 skipped, exit code 0.**
- `test_downed_panel.gd`: **38/38 test cases, 0 errors, 0 failures, 0 flaky,
  0 skipped, exit code 0.**

No other suite was re-run this session — this is a docs-only branch; no
`game/`, `oracle/`, or `contract/` files were changed.
