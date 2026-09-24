# Let go, nothing left, and rebirth — 2026-09-24

RFC 0007 B3 (`#322`, PR #365): a downed body's fifth answer, `let_go`, names one
skill to keep and dies for nothing; a body nothing can pay for dies without a
panel and keeps nothing. Either way the body is reborn holding the named skill
or the origin (D-LOAN), solo runs restart from the top, and a co-op run keeps
going for whoever is still standing. This capture drives two scripted `let_go`
deaths — keeping a held skill, and keeping nothing — through a single-player
run, plus the default schedule for comparison with the odds display #360/#367
added to the panel. "Nothing left" (a body nothing can pay for, so no panel
ever opens) could not be reached by a scripted run — no existing flag lowers a
fresh body's ceiling below every option's cost — and is evidenced at the unit
level instead. Co-op rebirth-in-place, needing two connected clients, is
likewise not on video here; it too is evidenced at the unit level.

Decisions this is evidence for: D-DEATH and D-DOWNED as RFC 0007 B3 restates
them ([RFC 0007](../rfcs/0007-the-price-of-standing.md); not yet restated in
ARCHITECTURE.md, whose current D-DEATH/D-DOWNED text (`ARCHITECTURE.md:358-385`)
still describes the retired decay-debt flow — C1 #325 is what restates them,
including the solo/co-op split the ticket's own comment thread settled. This
report is evidence, not the contract.

## Setup

Branch `docs/322-playtest`, created from `origin/main` at `b4e0fef` ("feat(#366):
schedule a let go, with or without a held skill (#369)") — `origin/main`'s tip
when the capture ran, confirmed with `git log --oneline -3`. No `game/`, `oracle/`, or
`contract/` files were touched; only this report and its captures are new.

**Ports.** A live `godot` process was already bound to UDP 7777 (another
session's concurrent work; not touched or killed). Every capture here ran
offline (no `--oracle=`), so only the game's own listen port mattered; each
used `--port=7778` to stay clear of it. Dev Postgres (`isekai-oracle-postgres`)
was not needed and not touched.

## Reaching a scripted let go (no code change)

`#366`/PR #369 built exactly the hooks this capture needed, so no gap-finding
was required this time — the driver already carries a named `let_go` variant:

- `--downed-options=let_go` selects `_DOWNED_OPTION_SCHEDULE_LET_GO`
  (`game/tools/play/play_driver.gd:130-133`): presses and releases `LET_GO`
  (key `5`) at offsets 10/12 after the forced death, instead of the ordinary
  aggress/escape/call-out/struggle sequence.
- `--hold-skill` grants a fixture skill, `skill:play-driver-fixture`
  ("Borrowed Step"), to the driven player once it exists
  (`play_driver.gd:154-157,353-363`), offline only.
- The same variant's source schedule, `_DOWNED_SOURCE_SCHEDULE_LET_GO`
  (`play_driver.gd:147-149`), cycles the panel's payer row onto a skill entry
  one frame before the `LET_GO` press — a no-op when no skill is held, which is
  what makes one schedule serve both acceptance branches, differing only in
  whether `--hold-skill` also ran (the same reasoning the file's own comment at
  `:141-146` gives).
- The driver's resolution gate (`play_driver.gd:221-223`) only starts polling
  `_death_has_resolved()` once `since >= _DOWNED_OPTION_SCHEDULE_SPAN_FRAMES`
  (72 frames after the forced kill) — shared with the default schedule's own
  later struggle press — so every run below runs well past the `let_go` press
  itself before the driver notices the death has resolved and reports.

## The capture

Three runs, same base command, differing only in the flags after `--world=world-1`:

```bash
godot --rendering-method gl_compatibility --path game \
  res://tools/play/play_main.tscn \
  --write-movie <scratch>/runA/f.png --fixed-fps 30 --quit-after 200 \
  -- --death-frame=5 --seed=1 --skip-intro --realtime --port=7778 --world=world-1 \
  --downed-options=let_go --hold-skill
```

**Run A — let go, keeping the held skill.** 137 frames recorded. Log, in order:

```
grant: player:1 learned Borrowed Step (skill:play-driver-fixture)
downed: player:1 downed by play:driver (downing #1)
panel_resolved: player:1 let_go success paid_with=hp_max cost=0.0
death: player:1 killed by play:driver
PLAY_EVENTS total=0 verbs={  }
```

**Run B — let go, keeping nothing** (same command, `--downed-options=let_go`
only, no `--hold-skill`). 139 frames recorded. Log:

```
downed: player:1 downed by play:driver (downing #1)
panel_resolved: player:1 let_go success paid_with=hp_max cost=0.0
death: player:1 killed by play:driver
PLAY_EVENTS total=0 verbs={  }
```

**Run C — the default schedule** (no `--downed-options`), for comparison. 122
frames recorded. Log:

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

(The default schedule's own source hook, `#352`/`_DOWNED_SOURCE_SCHEDULE`,
targets a scar at offset 9 — `play_driver.gd:124-126` — and the panel's payer
selection persists once made, `downed_panel.gd:66-67`, so aggress, escape and
call out all resolve against the scar here, not the ceiling. This is
pre-existing behavior from `#352`, not new to B3.)

9 stills are committed under
`docs/playtests/captures/2026-09-24-let-go-and-rebirth/`, prefixed `a-`, `b-`,
`c-` by run.

## What was observed

**1. The panel shows all five options, and each of the four paid ones now
carries its resolve chance, exactly as #360/#367 built it — unchanged by
`let_go` sharing the row.**
`docs/playtests/captures/2026-09-24-let-go-and-rebirth/a-let-go-with-skill-f00000009.png`
(run A, frame 9, before any press): "DOWNED  •  ceiling 100  •  paying with
Ceiling", payer row "Ceiling / Scar / Borrowed" (the held skill is already
granted, from the `grant:` log line before this frame), and the option row
"Struggle [1] −10 35%", "Aggress [2] −15 50%", "Escape [3] −10 50%",
"Call Out [4] −5 ember", "Let Go [5]" — `let_go` alone carries no cost or
chance, matching `DownedPanel.refresh()`'s own branch
(`game/ui/downed_panel.gd:130-133`: `let_go`'s button text is just its label
and index, skipping the `_price_label`/`_chance_label` call the other four
get at `:134-138`). `_chance_label` (`downed_panel.gd:280-287`) reads
`DownedResolver.chance_for` directly — the same function the ratchet would
lower — and special-cases call out to print "ember" rather than a percentage,
since call out never rolls (D-EMBER).
`c-default-schedule-f00000009.png` (run C, frame 9) is the same panel, byte-
for-byte the same status line and option text, confirming the odds display is
identical whether or not `let_go` is scheduled.

**2. The payer row's existing skill/scar cycling reinterprets for `let_go`
without any code change to the row itself — parking on a skill names it kept,
same row #352 already built for payment.**
`a-let-go-with-skill-f00000014.png` (run A, frame 14, one frame before the
`LET_GO` press lands): status line reads "DOWNED  •  ceiling 100  •  paying
with Borrowed Step 0" and the "Borrowed" toggle is now pressed — the source
schedule's scripted cycle (`play_driver.gd:147-149`) landed on the held skill
before `LET_GO` fired. `b-let-go-nothing-kept-f00000009.png` (run B, frame 9)
shows the same panel with only two payer entries, "Ceiling" and "Scar" — no
skill row, since run B never held one (`keepable_skill_ids()`,
`game/actors/player_actor.gd`, returns empty for a fresh body with no grant).

**3. Both `let_go` runs end the run at the same terminal screen, with the same
reason, regardless of what was kept.**
`a-let-go-with-skill-f00000136.png` (run A's last frame, 136) and
`b-let-go-nothing-kept-f00000138.png` (run B's last frame, 138) both show:
"Game over / This run has ended. / The last one standing let go. / Floor 0  •
Level 1  •  0 rebirth(s) / Start a new run / Press R or click to return to the
entry room." The reason text is `GameOverFlow.GAME_OVER_LET_GO`
(`game/scenes/game_over_flow.gd:18`), selected by `_terminal_reason_for`
(`:228-229`) reading `player._pending_death_was_let_go`, reached only through
`respawn_after_death`'s `_no_living_player_remains()` branch (`:181-185`) —
in this solo run, the one player dying is the whole party, so `end_game`
(`:139-158`) fires with that reason on the very death that resolved it. Both
runs' `panel_resolved` log line reads
`paid_with=hp_max cost=0.0` for `let_go` (see the bug noted below); the
on-screen panel never showed a cost for `let_go` in either run, matching the
authority's own contract-shaped frame (`_report_persona_panel_resolved`,
`game_over_flow.gd:348-369`, omits `paid_with`/`skill_id` for `let_go` at
`:365-368` — the print line's own default is what disagrees with it, not the
wire payload).

**4. What each run's next life will hold is settled on the authority the
moment death resolves, not deferred to a scene reload — confirmed from source
and the unit suite below, not from a frame, since neither run pressed
restart.**
`GameOverFlow._settle_one_death` (`game_over_flow.gd:203-213`) runs for every
dying body before either the `end_game` or the in-place-respawn branch:
`SkillLedger.keep_only(player.actor_id, kept_id)` leaves the ledger holding
exactly the named skill (or empty), and `arena.run_state._arm_origin_for_rebirth`
fires only when the ledger now holds nothing. This settles before the death is
held its full 1.5s beat and before the terminal screen shows, so it is already
true by the time `a-let-go-with-skill-f00000136.png` and
`b-let-go-nothing-kept-f00000138.png` were recorded — the movies just don't
render `SkillLedger`'s own state as text anywhere on screen. Confirmed at the
unit level instead:
`test_a_scripted_let_go_keeps_the_held_skill_and_the_next_run_starts_holding_it`
and `test_a_scripted_let_go_with_no_held_skill_keeps_nothing`
(`game/tests/test_play_driver_capture.gd:327-368`) drive this exact scripted
shape — `PlayDriver` with `--hold-skill`, a forced downing, and a `let_go`
request — through `TestSupport.finish_death` and assert `SkillLedger.skills_for`
holds exactly the fixture skill in the first case and nothing in the second.
Neither test presses a restart key or reloads the scene either: what "the next
run starts holding" cashes out to is this ledger state, which the ledger
autoload carries across the reload that a real "press R" would trigger
(`GameOverScreen.restart()`, `game/ui/game_over_screen.gd:48-57` — bound only
to `KEY_R`/a button click, which no `play_driver.gd` flag presses, so an actual
reload is not reachable by any existing scripted-play surface, on video or
off).

**5. The default schedule (run C) still shows the odds display and the
"ember" call-out label the ticket's comparison ask was about, with the payer
now a scar throughout (pre-existing `#352` behavior, not new here).**
`c-default-schedule-f00000020.png` (frame 20, one frame after aggress
resolves): "DOWNED  •  ceiling 92  •  paying with Scar", options now read
"Struggle [1] scar 35%", "Aggress [2] scar 50%", "Escape [3] scar 50%",
"Call Out [4] scar ember", "Let Go [5]" — `_price_label` prints the literal
"scar" in place of a ceiling number when a scar is the selected payer
(`downed_panel.gd:270-273`), and call out's chance label stays "ember"
regardless of payer, exactly as design 3 above states.
`c-default-schedule-f00000060.png` (frame 60): the panel is gone — call out
landed and `ends_downed` was true — and the body (still exhaustion-tinted from
the scripted kill) stands in the room. `c-default-schedule-f00000121.png`
(the run's last frame, 121): the body has moved into the adjacent room and is
in ordinary combat against a hostile, matching the sibling reports' same
"body stands, run continues" shape.

## What is not shown, and why

**"Nothing left" — a body nothing can pay for, dying without ever seeing a
panel (acceptance criterion 2's first half).** No existing `play_driver.gd`
flag lowers a fresh body's `hp_max` below every option's cost before the
forced kill — `--death-frame=` only ever calls `take_damage(hp_max * 2.0, ...)`
against whatever ceiling the body already has (`play_driver.gd:462-469`), and a
fresh player always starts at the params' full ceiling. Reaching this on video
would need either a new driver flag to start (or drain) the body below every
cost, or a params override the driver doesn't expose — a `game/` change this
docs-only branch does not make. Evidenced instead at the unit level, same
commit:

- `test_a_body_downed_below_every_cost_dies_with_no_panel`
  (`game/tests/test_downed_panel.gd:258-273`) — a body at `hp_max = 1.0` takes
  the killing blow and is left dead, not downed, with an empty panel-frame
  list and the panel itself never opening (`panel.is_open()` false after a
  forced `_process`).
- `test_spending_down_to_nothing_affordable_dies_right_after_that_spend`
  (`test_downed_panel.gd:279-292`) — the same fallthrough reached mid-episode,
  after a spend exhausts what was left, rather than at the initial downing.
- `test_a_solo_nothing_left_death_ends_the_run_and_rearms_the_origin`
  (`game/tests/test_solo_run.gd:272`) and
  `test_the_last_body_dying_with_nothing_left_ends_the_run`
  (`game/tests/test_game_over.gd:27`) — the solo/whole-party generalization of
  the same fallthrough, through `end_game`.
- `test_the_run_ends_once_when_nothing_left_falls_before_the_let_go`
  (`game/tests/test_let_go_and_rebirth.gd:112`) — two bodies dying in the same
  terminal beat, one by the fallthrough and one by `let_go`, `end_game` firing
  exactly once.

**Co-op rebirth in place — a downed peer's death respawning only that body
while another stays connected and playing (acceptance's implicit "party
keeps going" half, from the ticket's own comment thread).** This needs a
second connected client; a solo scripted capture cannot exercise it. Evidenced
at the unit level:

- `test_one_death_while_another_stands_is_reborn_in_place`
  (`game/tests/test_let_go_and_rebirth.gd:175`) — one body's `let_go` while a
  second stands; the first respawns in place, the second's run state is
  untouched, and no `end_game` fires.
- `test_a_co_op_nothing_left_rebirth_is_offered_the_origin`
  (`test_let_go_and_rebirth.gd:202`) — the same shape for the fallthrough,
  confirming the origin re-offer is per-body, not run-global.
- `test_a_remote_nothing_left_rebirth_offers_that_player_the_origin_again`
  (`game/tests/test_networking_authority.gd:436`) — the same claim through the
  authority-vs-client path, not a direct call.

**No two-client or Android pass, no fresh full regression suite** — same
scope as every prior report in this series; only the suites below were run, to
confirm the specific behavior this report is about.

## Anything that looked wrong

- **`panel_resolved`'s own local print line fabricates a payer for `let_go`
  that the wire payload does not carry.** `EventSink.panel_resolved_log_line`
  (`game/net/event_sink.gd:106-114`) reads
  `payload.get("paid_with", ContractLinkChecks.PAID_WITH_DEFAULT)` — a
  `let_go` frame has no `"paid_with"` key at all
  (`game_over_flow.gd:365-368` deliberately omits it, matching the captured
  fixture), so this line defaults to printing `paid_with=hp_max`, exactly as
  seen in every run above: `panel_resolved: player:1 let_go success
  paid_with=hp_max cost=0.0`. `cost=0.0` is correct; `paid_with=hp_max` reads
  as "the ceiling paid for this," which is false — nothing paid for it. The
  panel's own on-screen frame never shows this line, but any log-reading tool
  (or a person skimming stdout) would misread a free `let_go` as a ceiling
  spend.
- **Neither of the two logs this report series has repeatedly found silent
  about a new field is silent about the same one twice — the downing ordinal
  is now printed (fixed since the downing-ratchet report), but the kept skill
  is not.** `EventSink.submit_downed`'s print
  (`game/net/event_sink.gd:66-71`) now reads `"downed: %s downed by %s
  (downing #%s)"`, printing `downing_ordinal` — the exact gap the
  2026-09-24 downing-ratchet report filed as #358 is closed. `death`'s own
  print (`event_sink.gd:54`, `"death: %s killed by %s"`) still only names
  actor and killer; `kept_skill` is on the payload
  (`game_over_flow.gd:307-308`) but never in this line, in any of the three
  runs above (`death: player:1 killed by play:driver`, identical text whether
  or not a skill was kept).
- **The oracle never logs a `death` frame at all, kept skill or not** — not an
  omitted field this time, but nothing. `oracle/isekai_oracle/api/link.py`'s
  `DeathMessage` branch (`:299-303`) reads, verbatim: "Acked like an event
  and logged nowhere here: what happened to the job this schedules is
  `backfill_service`'s own accounting". Confirmed by reading the branch, not
  by running an oracle (none was needed for this offline capture). The other
  reported frame types (`MeditateMessage`, `DownedMessage`,
  `PanelResolvedMessage`) reach `_dispatch_report` (`link.py:348-350`), which
  does log; `death` is routed around it entirely.
- The now-familiar `contract: isekai/contract_root is unset` push_warning on
  every launch; pre-existing, unrelated, falls back correctly.

The three logging gaps above (the let go payer, the death print's kept skill,
and the oracle's silent death branch) are filed as #371.

## Regression evidence

```
scripts/game-tests.sh -a tests/test_let_go_and_rebirth.gd
scripts/game-tests.sh -a tests/test_downed_let_go.gd
scripts/game-tests.sh -a tests/test_play_driver_capture.gd
```

Run separately, each in the foreground with a timeout, at `b4e0fef`:

- `test_let_go_and_rebirth.gd`: **9/9 test cases, 0 errors, 0 failures, 0
  flaky, 0 skipped, exit code 0.**
- `test_downed_let_go.gd`: **6/6 test cases, 0 errors, 0 failures, 0 flaky, 0
  skipped, exit code 0.**
- `test_play_driver_capture.gd`: **24/24 test cases, 0 errors, 0 failures, 0
  flaky, 0 skipped, exit code 0.**

Combined: 39/39 test cases, 0 errors, 0 failures, across the three suites. No
other suite was re-run this session — this is a docs-only branch; no `game/`,
`oracle/`, or `contract/` files were changed.
