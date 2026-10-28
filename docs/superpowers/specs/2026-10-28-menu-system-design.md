# Menu system: one frame for modals and the combat bar, and a join screen

Design from an `ideate` Survey session, 2026-10-28. Output is this spec; a plan
and tickets follow (Exit 2). No `ARCHITECTURE.md` change.

## Problem

Every screen in `game/ui/` is a bare `extends Control` with its own copy of the
same frame: a backdrop, a panel, a mouse-stop, a fit-to-viewport function, and
`open`/`close`/`is_open`. Sharing is done by hand, one screen aliasing another's
constants. Two needs are coming that this layout will not carry:

- The operator expects a great deal of menu space during combat, to manage
  skills and attack modifiers. The touch surface is already out of room.
- A player on a phone cannot join a host without a command line or a project
  setting override. There is no connection screen.

This design unifies the frame and gives it two presentations, migrates the
existing screens onto it, and adds a join screen as the frame's first new
consumer. It does not design attack modifiers.

## Design

### The frame

`ModalFrame` is a base class, `extends Control`, in `game/ui/`. It owns:

- the full-viewport backdrop and the centred, scaled panel;
- `mouse_filter = MOUSE_FILTER_STOP` for the modal presentation;
- `_fit_viewport`, driven by `UIScale`, with a panel-size hook and a layout hook
  so a screen can change how the panel is sized and placed;
- `open`, `close` and `is_open`;
- a content-builder hook the subclass fills.

The frame holds no modal ordering and no hold logic. Each screen keeps its own
rule for waiting out other modals, and the authority's hold on a body stays
keyed on a menu the authority itself rendered (D-ORDER). A frame that owned
priority would be a modal arbiter by another name; that is deferred.

### Two presentations and a scroll region

- `MODAL`: a backdrop, blocks the world, the presentation every current modal
  uses.
- `DOCKED`: a region at the bottom edge, no backdrop, does not block input to
  the rest of the screen. Other edges are added when a consumer needs one.

Both host a scrollable content region, so a list longer than the panel pages
instead of clipping. The frame has no concept of a skill, a modifier or a verb.
It lays out controls a screen gives it.

`BattleActionMenu` (880×132 docked bar) moves onto `DOCKED` as the proof. Its
public surface stays as it is.

### Migration

The seven screens are two groups, and the groups differ in behavior:

- **Scaling today (four):** account, origin, bottom and level-up fit the panel
  to the viewport through `UIScale`. Moving them onto the base is a pure
  refactor. Level-up keeps its viewport-height clamp (`fit_scale`, #660) by
  overriding the layout hook.
- **Not scaling today (three):** run-event, game-over and conversation each
  hand-roll their own centring and never scale, so on a phone their panels are
  the "postage stamp" `ui_scale.gd` describes. Moving them onto the base scales
  them on a phone. That is a visible change, so it is its own ticket, with
  tests that assert the new scale and a PR body that says so.

Each screen's public surface (`open`, `close`, `is_open`, `PANEL_SIZE`) stays
stable, because 23 test files reference these screens by `class_name`. The
other modal-style surfaces (build, warp, downed, teach, death, intro) are not
migrated here and are a follow-up once the base has proven itself.

### The join screen

A new scene that runs before the arena exists, built on `ModalFrame`:

- One entry, `host[:port]`, remembered for the next launch.
- It produces the same `parsed` dictionary the command line produces and hands
  it to `GameBootstrap` as if those arguments had been passed.
- It appears only on an interactive launch: no arguments, no
  `default_connect_host`, a real display, and not a tool main's scripted
  capture. CI, the bots, `--server`, `--skip-intro`, every headless test and
  every scripted path never see it (D-ASK).
- Its default choice keeps today's behavior: "Play here" hosts a listen server
  with a local client. A plain desktop launch therefore gains one extra click
  that it did not have before. That is a cost of the design, and it is the
  operator's to veto.
- `GameBootstrap._ready()` parses the arguments and builds the whole arena in
  one function. The arena-building body is extracted into `_launch(parsed)` so
  the screen can run before it.
- It replaces none of D-JOIN's bounds. The reconnect backoff, the spawn
  give-up and the client status overlay stay where they are.

## Not in this design

- A central modal arbiter. Revisit when a second screen needs priority logic
  the per-screen rules cannot express.
- Attack modifiers and skill management during combat. What a modifier is
  belongs to the skill-depth session (#775, #768, #725, #870). It collides with
  three standing decisions, each a contract change that needs the operator's
  approval: D-INPUT ("never a new thing that can be asked"), D-SCOPE
  (player-declared skills are excluded), and D-ORDER's 30 s idle bound (opening
  a menu is not an input that acts in the world, so a long menu session would
  idle-protect the body).
- Paging on the touch surface. `touch_keep_layout.gd` records it as a follow-up.
- Hosting with an oracle (`--oracle`, `--world`, `--oracle-token`) from the
  screen, and a mode picker with host discovery.
- The level-up listening window (`LISTENING_DEADLINE_MS`) and the oracle's
  `ORACLE_OFFER_DEADLINE_S`, which nothing mechanical ties together.

## Tickets

Sequence: 1 blocks 2a, 2b and 3; 4 depends only on 1.

1. **Add `ModalFrame`.** The base class, the two presentations, the scroll
   region, and unit tests for fit, scale, open and close. Nothing migrates yet.
2. **2a. Migrate the four scaling screens** (account, origin, bottom, level-up).
   Pure refactor, behavior preserved, existing tests unchanged.
3. **2b. Migrate the three non-scaling screens** (run-event, game-over,
   conversation). They scale on a phone afterward; new tests assert it.
4. **Move `BattleActionMenu` onto `DOCKED`.**
5. **Add the join screen.** Extract `GameBootstrap._launch(parsed)`, add the
   screen and its arming rule, and tests that the CLI, headless and scripted
   paths never show it.

## Handoff Brief

**Authored:** 2026-10-28 at 9fbf03a7
**Exit:** 2 long-term execution

### Decisions

- **D-1 — The frame is a base class.** `ModalFrame extends Control`, with a
  panel-size hook, a layout hook and a content-builder hook. Rationale: every
  screen is already a `class_name` `extends Control`, so 23 referencing test
  files keep working and the one real deviation (level-up's height clamp) is a
  single overridable hook. Reverses at: ticket 1 plan review, if a screen needs
  something a base class cannot give it.
- **D-2 — The frame holds no ordering and no hold logic.** Each screen keeps
  its own wait-out rule. Rationale: a frame that owns priority is a modal
  arbiter, which reopens D-ORDER's hold rule. Reverses at: never, within this
  design; a later design may add an arbiter.
- **D-3 — Two presentations from day one.** `MODAL` and `DOCKED`, plus a scroll
  region. Rationale: the combat menu space the operator expects is a docked
  region during a fight, the presentation switch is cheap now and costly to
  retrofit, and `BattleActionMenu` already exists to prove it. Reverses at:
  ticket 3 plan review.
- **D-4 — The frame is content-blind.** No skill, modifier or verb concept.
  Rationale: what a modifier is belongs to skill depth and touches D-INPUT,
  D-SCOPE and D-ORDER. Reverses at: the skill-depth design, with the operator's
  approval of any contract change.
- **D-5 — The join screen is join-only.** A remembered `host[:port]` that
  produces the CLI's `parsed` dictionary, shown only on an interactive launch
  with no arguments and no default host. Rationale: it closes the phone's
  override gap without persisting a secret or building host discovery, and it
  leaves every scripted path untouched (D-ASK). Reverses at: ticket 4 plan
  review.
- **D-7 — Refactor and behavior change are separate tickets.** The four
  scaling screens migrate as a pure refactor (2a); the three non-scaling ones
  migrate separately (2b) because they will scale on a phone afterward.
  Rationale: a refactor that also changes how three screens look cannot be
  reviewed as "no behavior change". Reverses at: ticket 2b plan review, if the
  operator would rather keep those three unscaled behind an opt-out hook.
- **D-6 — Order of work.** Frame, then modal migration and docked bar, with the
  join screen as the frame's first new consumer. Rationale: the frame has to
  exist before anything consumes it. Reverses at: never.

### Rejected approaches

- **Composition** (a frame child node that screens build into) — changes every
  screen's node tree and moves `_panel` and `_backdrop` out of the screens,
  which breaks the tests that read them.
- **Static helpers only** (extend `UIScale` with a `fit`) — removes the
  identical `_fit_viewport` copies but leaves the backdrop, panel and
  mouse-stop construction duplicated.
- **Frame plus a central modal arbiter** — the only option that reopens
  D-ORDER, whose hold is keyed on a menu the authority rendered; deferred.
- **Modal-only frame now, combat later** — a modal-shaped frame can calcify and
  the docked case would mean a second refactor.
- **A combat surface outside the frame** — splits the menu system in two, the
  opposite of the unification asked for.
- **Join plus host-with-oracle fields** — the token is a secret to persist
  (D-SCOPE excludes save slots) and it builds an operator UI for something only
  the operator does.
- **A mode picker with host discovery** — discovery is a new subsystem.
- **A launcher on every launch** — breaks CI, the bots and `--server`, which
  start with arguments and no human (D-ASK).

### Evidence

- `game/ui/account_screen.gd:221`, `game/ui/origin_screen.gd:176` and
  `game/ui/bottom_screen.gd:258` — `_fit_viewport` is identical in all three:
  position, size, `UIScale.factor_for_viewport`, backdrop size, panel position
  and scale. Level-up is the fourth scaling screen.
- `game/ui/run_event_screen.gd:123`, `game/ui/game_over_screen.gd:113` and
  `game/ui/conversation_screen.gd:179` — these three never call `UIScale` (only
  four files in `game/ui/` do: account, origin, bottom, level-up). Each centres
  its panel by hand; conversation uses `set_anchors_and_offsets_preset`.
- `game/net/game_bootstrap.gd:371-443` — `_ready()` parses the launch
  arguments, builds the arena and starts the run in one function.
- `game/ui/level_up_screen.gd:218` — level-up's `_fit_viewport` routes through
  `_apply_panel_layout` with a viewport-height clamp (`fit_scale`, line 70, #660).
  This is the one deviation the layout hook must carry. The comment at line 69
  says `ui_scale.gd` "is shared by four screens and is left alone".
- `game/ui/account_screen.gd:30-34` — the account screen aliases the run-event
  screen's `PANEL_SIZE`, `BACKDROP` and `PANEL_COLOR` "so the two cannot drift":
  sharing is done by hand today.
- `game/ui/battle_action_menu.gd:13`, `:41`, `:51` — the combat bar is a
  docked 880×132 panel, with the same fit-to-viewport and mouse-stop lines, that
  hides itself from `_process` when a level-up or conversation is up.
- `game/ui/touch_keep_layout.gd:9` and `:36` — "The right-hand grid has no room
  left", and the skill ledger is capped at `CAPACITY` 12 circles; paging a
  longer ledger is a follow-up. The touch surface is already out of room.
- `game/actors/player_local_surfaces.gd:39` — `attach_all` attaches the local
  surfaces and attach order decides what sits on top; each screen waits out the
  others on its own.
- `game/net/game_bootstrap.gd:415-418` — the mode is fixed before the arena is
  built: `_start_client(host, port)` for a joiner, `_start_server(port)`
  otherwise. Nothing runs before that where a player could choose.
- `game/project.godot:29-30` — `default_connect_host` is empty for desktop and
  Android; `README.md:274` documents the Android override a phone needs today.
- `ARCHITECTURE.md:601` (D-ORDER), `:677` (D-INPUT), `:880` (D-ASK), `:1156`
  (D-SCOPE) — the standing decisions this design stays inside and the ones
  attack modifiers will collide with.

### Do not re-adjudicate

- **Cut from scope:** the modal arbiter, attack modifiers, touch paging,
  host-with-oracle fields and host discovery. Each is named under "Not in this
  design" with the reason.
- **Deferred:** what an attack modifier is → resolved by the operator in the
  skill-depth session, through `ideate`, before any ticket for it exists.
  Whether a long combat menu needs a D-ORDER hold → the operator, in that same
  session, because it is a contract change.
- **Exit choice:** Exit 2, because the design adds no `D-*`, the four tickets
  are a small flat set of five with one dependency chain, and an RFC would restate
  decisions the repo does not need. Exit 1 was named and the operator chose
  Exit 2.

### Orchestrator brief

- **Drives:** `writing-plans` for the plan document, then `/graduate-plan` to
  file the five tickets, then `/auto-dev` dispatch through `cw dev-queue`, along
  the dependency chain: 1 first, then 2a, 2b, 3 and the join screen once 1 has
  merged. 2a and 2b touch different screens, so they can run together.
- **Gates:** any change to `ARCHITECTURE.md` (never merged by an agent); any
  ticket that starts to define what an attack modifier is, or changes D-INPUT,
  D-SCOPE or D-ORDER; a PR over 500 lines that does not say so. The join
  screen's extra click on a plain desktop launch, if the operator vetoes it.
  The operator merges every PR.
- **Terminal state:** the five tickets merged by the operator, every screen in
  the list extending `ModalFrame`, `BattleActionMenu` docked, and the join screen
  shown on an interactive launch with no arguments and absent on every scripted
  path. The merge gate is `scripts/ci-local.sh` and `scripts/loop-test.sh`
  green until Actions is back.
