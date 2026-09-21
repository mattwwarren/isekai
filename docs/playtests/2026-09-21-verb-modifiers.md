# Verb modifiers over refresh — 2026-09-21, main at e9c6346 (after #189/PR #268)

RFC 0004 B3, D-VERBMOD: a refresh frame's `verbs` object carries per-verb
parameter offsets the oracle derives from proficiency, and the authority
layers them over the base `VerbParams`. Offline (no `--oracle`) play is
unchanged by design. This capture connects the game to a real oracle and a
real actor with accrued proficiency, and records the exact numbers the
authority applied.

## Setup

The existing local dev Postgres container (`isekai-oracle-postgres`, label
`dev.isekai.db-owner=isekai-oracle`) was already running on `localhost:5432`
with `alembic heads` at `d91c4a70e8b2` — the same head this checkout's
migrations produce. **Correction to the assumed port:** the task briefing
expected 5432 to belong to another project and pointed at 5434 instead; `ss
-tln` and the container's own label showed 5432 is this project's own dev
database, so it was reused rather than starting a second, empty one on 5434.

The oracle ran from this worktree against that database:

```bash
cd oracle
uv run uvicorn isekai_oracle.main:app --host 127.0.0.1 --port 8000
```

`ORACLE_TOKEN` is empty (the oracle's own "check disabled" default), so no
`--oracle-token=` was needed. No LLM call is on this path at all — verb
modifiers are pure math over persisted usage credit (`credit.py`'s logistic
curve and `BASE_CURVES`), so LM Studio's DHCP address was never a factor for
this feature.

## Building real proficiency (not synthetic data)

A fresh listen-server body (`player:1`, the host's fixed peer id) starts at
zero proficiency, and the existing D-pad/full-run scripted capture is only 12
seconds of play — not enough weighted uses to move the logistic curve
visibly. Rather than write a modifier into the database directly, `player:1`
played the floor for real, repeatedly, through the shipped `--bot=dodge`
(RFC 0001 C6) headless loop against the real oracle link, so every
proficiency point is a real, oracle-ingested `Event`:

```bash
godot --headless --fixed-fps 60 --path game \
  -- --server --realtime --bot=dodge --bot-frames=3600 --bot-seed=<N> \
  --oracle=http://127.0.0.1:8000 --world=world-1
```

Run 11 times (seeds 1–11; each run is a fresh floor-0 encounter, ~3600
simulated frames, 8–24s wall time under `--fixed-fps 60`; the bot idles once
the floor's hostiles are dead, so most of the credit comes from the first
~2000 frames of each run). Port 7777 was confirmed free before every run and
confirmed clear after with `ss -tln | grep 7777`; every `godot` process
self-quit at its bot's frame count. `player:1`'s persisted proficiency after
priming: `dodge` 61.86 weighted uses / 21.99% proficiency, `strike` 103.58
weighted uses / 64.81% proficiency (read from `verb_proficiency` in the
running container).

## The capture

```bash
godot --rendering-method gl_compatibility --path game \
  res://tools/play/play_main.tscn --write-movie /tmp/verbmod-capture/f.png \
  --fixed-fps 30 --quit-after 420 \
  -- --oracle=http://127.0.0.1:8000 --world=world-1 --realtime
```

360 frames at 30fps recorded cleanly (8s wall, 150% of real-time). Frames are
not committed: as round 1 already found, a stat-level change like a verb's
window or cooldown produces no visible difference in the recorded pixels at
this zoom — the evidence here is the numbers the client actually received and
applied, not the picture.

A temporary print statement was added to `play_driver.gd`'s `_report()` for
this capture only, to dump `VerbController.verb_modifiers` and the resulting
`modified_spec` for dodge and strike; it was reverted before this commit and
is not part of the diff.

## What the client received and applied

The oracle's refresh carried offsets for every verb `player:1` had used, not
only dodge and strike:

```
verbs={ "intimidate": {"cost": -0.115, "power": 0.161},
        "dodge": {"cost": -1.693, "window_ms": 34.306, "range": 7.697},
        "strike": {"cooldown_ms": -68.056, "power": 3.889},
        "jump": {"cost": -0.066},
        "observe": {"range": 1.893, "cooldown_ms": -7.280},
        "persuade": {"cost": -0.106, "power": 0.117} }
```

`VerbController.modified_spec` composed these onto the authored `VerbParams`
columns:

| Verb | Column | Base | Live (with modifier) |
| --- | --- | --- | --- |
| dodge | window_ms | 260 | 294 |
| dodge | cost | 22.0 | 20.31 |
| dodge | range | 140.0 | 147.70 |
| strike | power | 12.0 | 15.89 |
| strike | cooldown_ms | 420 | 352 |

See the raw dict above for the exact per-column deltas the print statement
showed (dodge/strike are the two D-VERBMOD's own acceptance criteria name).

This is the whole B3 acceptance loop end to end: proficiency accrued from
real `Event`s → the oracle's `get_verb_modifiers` clamps and converts it to
additive deltas → a refresh frame carries `verbs` → `apply_verb_modifiers`
stores it → `modified_spec`/`EffectInterpreter.apply_verb_modifier` compose it
onto the base spec the controller actually uses. Both real-time and turn-based
resolution read `modified_spec` (`VerbController.resolve`), so this is not a
real-time-only effect — this capture used `--realtime` only to get through
enough encounters quickly during priming and did not separately re-verify the
turn-based path beyond what `test_verb_modifiers.gd`'s three turn-based cases
already pin.

## What is not shown

- No enemy-side modifier: `Arena._on_verbs_received` only looks up
  `PlayerActor` by `actor_id` (`scenes/arena.gd:604-608`), so a hostile's own
  accrued proficiency (this same dev database already had
  `enemy:room:1:0:0` at 30.9% strike proficiency from earlier dev sessions)
  is not applied to the hostile's `VerbParams` in this build. That is
  consistent with B3's scope (the player-facing `VerbController`/refresh
  path) and not a bug this capture found — just something this feature does
  not yet reach.
- No visual difference in the recorded frames — see above.
- No test of a modifier large enough to hit a clamp bound (`clamps.py`'s
  `power`/`window_ms` mul ranges are `(0.5, 2.5)`; the observed multipliers
  topped out around 1.3, well inside range).
- No fresh Android/two-client pass; this is a single desktop listen-server
  capture, the same scope as round 1.

## Regression evidence

```bash
scripts/game-tests.sh -a tests/test_verb_modifiers.gd \
  -a tests/test_oracle_link.gd -a tests/test_effect_interpreter.gd
```

Result: **67/67 cases passed** (0 errors, 0 failures, 0 flaky, 0 skipped).

## Anything that looked wrong

- The now-familiar `contract: isekai/contract_root is unset` push_warning
  appears on every launch (fell back to the sibling `contract/` directory
  correctly); pre-existing, unrelated to this feature.
- Nothing else. The refresh arrived, applied, and composed exactly as
  `test_verb_modifiers.gd` and `RFC 0004`/D-VERBMOD describe.
