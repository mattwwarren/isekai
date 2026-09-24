# Paying a downed panel option with a sacrifice — 2026-09-24

RFC 0007 B2 (`#321`, PR #349): a downed body picks what pays for a panel
option — its ceiling (`hp_max`, the default), a skill's proficiency, or a
scar. This capture connects the game to a scripted downed episode and shows
the *ceiling* half live, on top of the new payer row the panel now draws.
Skill and scar payment, and an option disabled because no source can pay,
could not be reached on video — a tooling gap, documented below rather than
worked around — and are instead evidenced at the unit level
(`game/tests/test_downed_panel.gd`, 31/31 passing at this commit).

Decisions this is evidence for: D-DOWNED
([ARCHITECTURE.md](../../ARCHITECTURE.md)), and D-SACRIFICE as RFC 0007 states
it ([RFC 0007](../rfcs/0007-the-price-of-standing.md); not yet restated in
ARCHITECTURE.md, which C1 #325 does). This report is evidence, not the
contract.

## Setup

Branch `playtest-b2-sacrifice`, created from `origin/main` at
`91787038b767c32eaf58e13eb221834f5b5aebca` ("feat(#321): pay a downed panel
option with a sacrifice (#349)") — `origin/main`'s tip at task start. No
`game/`, `oracle/`, or `contract/` files were touched; `git diff origin/main`
against every file cited below is empty.

**Ports.** `ss -tlnp`/`ss -ulnp` at task start showed a live `godot` process
already bound to UDP 7777 and a live `uvicorn` already bound to TCP 8000 —
another session's concurrent work, not touched or killed. This capture ran
offline (no `--oracle=`), so only the game's own listen port mattered; it
used `--port=7778` per this task's constraints regardless. Dev Postgres
(`isekai-oracle-postgres`) was not needed and not touched.

## Reaching a scripted spend (no code change)

Reused the ceiling-recovery report's method exactly: `--death-frame=5` downs
the player at spawn, and `play_driver.gd`'s existing `_DOWNED_OPTION_SCHEDULE`
presses aggress, escape, then call out at fixed offsets after the down. A
fresh run's `embers == 1` default makes the scheduled call out land
deterministically (D-EMBER), so aggress and escape always spend and call out
always ends the downed state, with no seed search needed.

**This is also the ceiling of what a no-code-change capture can drive.**
Tracing how the panel picks a payer surfaced the actual gap:

- The panel's payer row is chosen only by clicking one of `_source_buttons`
  (`game/ui/downed_panel.gd:190-207`), each wired with
  `button.pressed.connect(_select_entry.bind(entry))`
  (`game/ui/downed_panel.gd:205`) — a `Button.pressed` GUI signal, not an
  `InputEvent`.
- The panel's *only* raw-input path, `_unhandled_input()`
  (`game/ui/downed_panel.gd:119-129`), reads nothing but an option index off
  `KEY_1..KEY_4` (`key.physical_keycode - KEY_1`, line 125) and calls
  `_choose()` — it never touches `_selected_source` or `_selected_skill_id`.
- `play_driver.gd` only ever synthesizes `InputEventKey` for the downed panel
  (`downed_panel_event_for()`/`downed_panel_key_for()`,
  `game/tools/play/play_driver.gd:203-209`, mapping an *option* to a key
  index), and `_DOWNED_OPTION_SCHEDULE`
  (`game/tools/play/play_driver.gd:96-105`) carries only `[option, pressed]`
  pairs — no source. There is no code path from a key event to
  `DownedPanel._select_entry()`.
- The touch surface (`game/ui/touch_controls.gd:483,613-629`) has the same
  shape: a payer is chosen by a touch position hit-test
  (`_downed_source_button_at`), not a bindable action.
- `full_run_bot.gd`'s downed policy is hard-coded to
  `DownedResolver.STRUGGLE` with no payer argument
  (`actor.request_downed_action(DownedResolver.STRUGGLE)`,
  `game/tools/bot/full_run_bot.gd:155`) — the ceiling only, by omission.

**The missing hook, precisely:** `game/ui/downed_panel.gd:119-129`'s
`_unhandled_input()` has no branch that maps a keyboard (or any
`play_driver.gd`-synthesizable) input to `_select_entry()`
(`game/ui/downed_panel.gd:210-212`). Every existing scripted-play surface —
`play_driver.gd`'s raw key events and `full_run_bot.gd`'s direct call — can
only ever leave `_selected_source` at its default,
`ContractLinkChecks.PAID_WITH_DEFAULT` (`game/ui/downed_panel.gd:44`, held
there every frame while the panel is hidden, at `:68` in `_process()`, so it
is back at the default whenever the panel next shows). No seed, timing, or schedule change
gets around this; it is a structural gap, not a flaky one. Per this task's
constraints, no `game/` file was changed to add it.

## The capture

```bash
godot --rendering-method gl_compatibility --path game \
  res://tools/play/play_main.tscn \
  --write-movie <this-worktree>/docs/playtests/captures/2026-09-24-sacrifice/f.png \
  --fixed-fps 30 --quit-after 180 \
  -- --death-frame=5 --seed=1 --skip-intro --realtime --port=7778 --world=world-1
```

(Absolute `--write-movie` path used throughout, per `#339` — the first attempt
used the repo-root-relative style two prior reports in this series warned
against, resolved silently against `game/`'s own directory, logged
`ERROR: Condition "f_wav.is_null()" is true` on every frame, and still
printed "Done recording movie... 167 frames" with zero files written anywhere
on disk. Reproduced here exactly as `2026-09-23-ceiling-recovery.md`
describes it — still live at this commit, `game/` untouched.)

167 real frames verified on disk after the fix (`ls` count, non-empty files).
4 are committed under `docs/playtests/captures/2026-09-24-sacrifice/`.

The local stdout log, in order:

```
downed: player:1 downed by play:driver
panel_resolved: player:1 aggress fail
panel_resolved: player:1 escape success
panel_resolved: player:1 call_out success
```

## What was observed

**1. The panel now offers a payer row, defaulting to the ceiling, on every
frame it is open.** `docs/playtests/captures/2026-09-24-sacrifice/f00000009.png`
— "DOWNED  •  ceiling 100  •  paying with Ceiling", a row of two toggle
buttons ("Ceiling", selected, and "Scar" — no skill entry, because a fresh
player at frame 5 holds no skill yet, so `sacrificeable_skill_ids()` is empty
and `DownedResolver.source_entries()` returns only the ceiling and the scar),
above the four option buttons (`Struggle [1] −10`, `Aggress [2] −15`,
`Escape [3] −10`, `Call Out [4] −5`), all enabled.

**2. Every option resolved here paid with the ceiling, and the ceiling read
tracks the spend exactly, as it did before B2.**

- `f00000016.png` — one frame after aggress resolves: "ceiling 85" (100 − 15,
  `aggress_cost`), status line still "paying with Ceiling". Aggress's own
  roll failed (`panel_resolved: player:1 aggress fail`) but the cost applied
  anyway, same "spend on every attempt, land or not" rule B1 established.
- `f00000036.png` — one frame after escape resolves: "ceiling 75" (85 − 10,
  `escape_cost`). Escape landed but landing an escape does not end the downed
  state, so the panel is still open, payer row unchanged.
- `f00000055.png` — the panel is gone. Call out landed (ember paid) and
  `ends_downed` was true, so the body stood; same as the ceiling-recovery
  report's finding, now reproduced under B2's build.

This run never reached struggle (call out always ends the episode first with
`embers == 1`), so the ceiling never dropped low enough to show an option
disabled — the same greying `2026-09-23-downed-panel.md`'s frame 15 already
showed for the ceiling-only build is unchanged in shape here, just not
re-triggered by this particular schedule.

**Total spent this episode: 25** (100 → 75), all `paid_with=hp_max` (the
default), confirmed structurally rather than by log line — see the bug below.

## What is not shown, and why

**A skill or a scar actually paying, and an option disabled because no
source can pay, on video.** Blocked by the missing hook above — this needs a
`play_driver.gd` (or `full_run_bot.gd`) change to reach `_select_entry()` or
the RPC's `paid_with`/`skill_id` arguments directly, which this task is not
authorized to make. Evidenced instead at the unit level, same commit:

- `game/tests/test_downed_panel.gd:495`
  `test_a_skill_pays_for_an_option_the_ceiling_cannot_cover` — a skill pays
  what the ceiling cannot; the emitted `panel_resolved` frame carries
  `paid_with="skill"` and `skill_id="skill:tide"`, and the skill's
  proficiency drops by exactly `aggress_skill_cost`.
- `:523` `test_the_named_skill_pays_not_the_most_proficient_one` — the named
  skill drains, not the richer one an auto-pick would reach for.
- `:542` `test_a_scar_pays_for_an_option_and_cuts_the_ceiling_by_the_scar_amount`
  — `run_state.scars` increments by one and the ceiling takes the existing
  scar cut; the frame carries `paid_with="scar"`, no `skill_id`.
- `:566` `test_an_option_no_source_can_pay_is_refused_on_the_authority` — all
  four payer combinations (ceiling, scar, a spent skill, an unnamed skill) at
  the scar floor are refused with no spend and no frame.
- `:591` `test_a_skill_payment_the_body_cannot_make_is_refused` — naming a
  skill the body does not hold, none, or one already at zero is refused.
- `scripts/game-tests.sh -a tests/test_downed_panel.gd`: **31/31 passing, 0
  errors, 0 failures**, at this commit.

Also run at the same commit, both clean, both touched by PR #349:
`scripts/game-tests.sh -a tests/test_touch_controls.gd`: **20/20 passing**;
`scripts/game-tests.sh -a tests/test_death_beat.gd`: **11/11 passing**.
Combined single invocation: 62/62 test cases, 0 errors, 0 failures, exit 0.

**No two-client or Android pass, no fresh full regression suite** — same
scope as every prior report in this series; only the suites above were run,
to confirm the specific behavior this report is about.

## Anything that looked wrong

- **Neither of the two logs this report series has always used to confirm a
  `panel_resolved` frame's contents actually names the payer, even though
  naming the payer is the entire point of this ticket.**
  - The local print, `game/net/event_sink.gd:80`:
    `print("panel_resolved: %s %s %s" % [payload["actor"], payload["option"], payload["outcome"]])`
    — prints actor, option and outcome only. `paid_with`, `skill_id` and
    `cost` are all present on `payload` (`game/scenes/game_over_flow.gd:337-357`
    builds them; `game/net/event_sink.gd:73-79` validates the payload inside
    `submit_panel_resolved`) but
    none of the three appear in this line. Every prior report in this series
    inferred the spend from the on-screen ceiling delta, not from this log
    line, for exactly this reason (unremarked until now, because `cost` and
    `paid_with` did not exist on the wire before this ticket).
  - The oracle's structured log line for the same frame,
    `oracle/isekai_oracle/api/link.py:390-400`
    (`event_name = "link_panel_resolved_reported"` at line 390; its `fields`
    dict, lines 391-400, holds only `actor`, `floor`, `option`, `outcome`,
    `cost` and `hp_max`) — `paid_with` never appears in `fields` at all.
    `message.payload.skill_id` is read once, at line 401
    (`if message.payload.skill_id is not None:`), but only to drive
    `skill_service.apply_panel_sacrifice` (lines 402-427); it is never added
    to `fields` either. `LOGGER.info(event_name, ..., **fields)` at line 428
    logs exactly `fields`, so this line names neither payer nor skill for any
    `panel_resolved` frame, skill-paid or not. The payload carries both
    (`oracle/isekai_oracle/contract/link_message.py:207-208`,
    `PanelResolvedPayload.paid_with` / `.skill_id`) — this is a logging
    omission, not a missing field on the contract. Worth a debt ticket:
    today, nothing short of reading `panel_resolved` off the wire (or the
    unit tests' own `_panel_frames` capture) confirms which payer a
    connected run actually charged, from either process's own visible
    output.
- **The relative-`--write-movie`-path silent-failure bug
  `2026-09-23-ceiling-recovery.md` first reported is still live at this
  commit** (see "The capture" above) — reproduced exactly, `game/`
  untouched, not fixed here.
- The now-familiar `contract: isekai/contract_root is unset` push_warning on
  every launch; pre-existing, unrelated, falls back correctly.

## Regression evidence

`scripts/game-tests.sh -a tests/test_downed_panel.gd -a tests/test_touch_controls.gd -a tests/test_death_beat.gd`:
62/62 test cases, 0 errors, 0 failures, 0 flaky, 0 skipped, exit code 0, at
`91787038b767c32eaf58e13eb221834f5b5aebca`. No other suite was re-run this
session. This is a docs-only branch; no `game/`, `oracle/`, or `contract/`
files were changed.
