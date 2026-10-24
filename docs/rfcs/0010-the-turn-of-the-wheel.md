# RFC 0010 — The turn of the wheel

**Date:** 2026-09-25
**Status:** shipped — settled on review 2026-10-05; [v0.7.0](https://github.com/mattwwarren/isekai/milestone/8), issues #522–#538; C1 #538 merged (#603); open remainder: epics #522, #523, #524, #525 (milestone still open)
**Project:** isekai (異世界)
**Milestone:** [v0.7.0 — The turn of the wheel](https://github.com/mattwwarren/isekai/milestone/8)
**Issues:** Epics #522–#525 (I–IV), tickets #526–#538; #283 pulled in

## Summary

[Lore 0003](../lore/0003-the-account-from-above.md) reserved a mechanism it
called *the world writing itself back*: a run's Rites, deaths, and rumors
changing what the next prompt is told about the world, or what the surface
says. This RFC is that mechanism, cut to what the existing map and floor
structure can carry. **The world turns when a run ends.** The oracle learns
what a run is, keeps a bounded record of it as it happens, and when the run
ends in a full team wipe — every body dead, nobody walked out — it turns the
stair: the floors it will serve the next run are a new rotation, generated
from the same world seed turned once, and told what happened on the last one.
A run that ends by a return (RFC 0008) closes and turns nothing.

**Memory reaches the floor three ways, all of them already the floor's.** The
rumor pool reads the record, so the standing on floor two can say how far the
last one got and what the ones below named them. Persona text is written by a
live source conditioned on that same record, so a floor's people talk about
that floor's events across runs and not only within one — which is the rule
D-NPC already states for a backfill, applied to generation. And a floor is
named: Lore 0001 has said since the first card that floors are named by what
happened on them, and no floor has ever had a name. After a run, every floor
that run touched gets one, from what happened there.

**The account above is rewritten, and the world grows inside a grammar.** The
surface's belief — nobody makes it past five, the monsters always come back —
becomes text the world writes after each turn, in the surface's voice, shown
on a screen in the plain register as something people say. And the turn may
change the floor's shape, but only inside a rotation grammar with the same
discipline D-GEN gives skills: a fixed set of world moves, clamped, validated,
and applied by the pipeline. This RFC ships two moves and the validator; the
model never edits the world outside them. Nothing new is drawn (D-SCOPE). The
tale is told with the pieces on the board.

**The remembering stair is the full version, and offline ends at ten.** D-BOTTOM
said a later version might reserve the full descent for online play. This is
that version. Offline, when floor ten's boss falls, the world says on a card
that the depths know no bounds, and the bottom screen offers only the way back
up: the endless descent, generated and remembered, is the oracle's. A return
is still a return (D-RETURN), so nothing new ends a run.

## Motivation

The engine's own text promises a world that remembers, and the engine does not.

- **A connected world serves the same floors forever.** `floors/service.py`
  keys a floor document on `(world, floor)` and returns the stored row on every
  read; the world seed is a hash of the world id (`seed_for_world`). The second
  run on an oracle walks the identical floor zero, one, and two the first run
  walked, down to the room graph and the persona names. Offline, `start_run`
  draws a fresh seed each run, so the sandbox rotates its geometry and the
  connected game — the full experience per RFC 0008 — never does. That is
  backwards.
- **The only thing that changes between runs is a killed persona.** D-NPC's
  backfill retires the dead and appends a replacement told the dead one's name,
  archetype, room kind, and killer id (`build_backfill_prompt`). That is the
  operator's *very basic* example, and it is the whole of the world's memory
  today. The replacement holds no rumors; the pool is immutable after
  generation (`apply_backfill`'s docstring says so on purpose). A floor cannot
  learn anything a death did not teach it.
- **Floors are named by what happened on them, and have no name.** Lore 0001's
  *Places and register* says so twice. `contract/schema/floor.json` has a
  `name` on personas and on the boss and none on the floor. Every screen that
  says where the player is says `Floor %d`.
- **The surface's record is one sentence nobody wrote down.** RFC 0008 makes
  *no one makes it past five* a per-body record the rumor pool reads. Nothing
  is written back to the account above; Lore 0003 says outright that the
  account *was written to be rewritten* and that the mechanism *would be a
  `D-*` entry with its own RFC*. This is it.
- **The oracle already keeps most of what a turn would read.** Every model
  call with its event window (`model_call`), every skill with its provenance
  and floor, every backfill job with who died and who killed them, every
  taught break, every mined motif, and the bounded event window per actor.
  What it does not keep is the one fact that makes those a record: which run
  they belonged to. RFC 0008's audit found *there is no run on the oracle*
  and worked around it per body (D-TAUNT re-arms on death or return). A turn
  of the wheel cannot be per body; the run has to exist.
- **The operator's ask** (2026-09-25): on every game over of a connected
  server the world rotates — regenerates or expands — drawing on the prior
  run's data; the basic example scaled up to lore, map, and *what grand
  features does the game need in order to satisfy how the players are
  playing*; no new tangible component outside the existing map and floor
  structure, and no art; *but we can tell the tale*. Answered on review
  (2026-09-26, below): only a full team wipe turns the wheel, the persona
  source is worth building on its own, and the rotation grammar is built even
  where nothing reaches it yet.

## Design

### What the engine does today, and what has to move

Read against the tree at `dd2bce6` on 2026-09-25, before filing. Each item is
a mechanic this RFC leans on, what the code does now, and the change a ticket
below carries. The first four are the ones that would have failed silently.

1. **There is no run on the oracle.** Nothing carries a run id or seed; the
   oracle knows a world, actors, and each event's `ctx.floor`. `RunState`
   lives for one game process, mints `run_seed` at `start_run`, and
   `end_run` is called from `game_over_flow.gd` when no living player remains
   (D-DEATH) and, once RFC 0008 B3 lands, when every body has returned. S1
   and S2 give the oracle a run: `hello` names the run the connection serves,
   and a new `run_ended` frame closes it. A run that is never closed — the
   game process died — is closed by the next `hello` naming a different run
   for the same actors, so a crash never wedges the wheel. Only a run
   closed by a wipe turns it; a return, an abandonment, and a server reset
   during testing all leave the rotation where it was.
2. **Raw events are not archived.** `ingested_event` stores only ids (an
   idempotency ledger), `actor_event_window` a bounded superset window per
   actor. There is nothing to replay a run from, and this RFC does not add an
   archive: a turn reads a *record* — counts and named facts folded at ingest
   the way `motifs/summary.py` folds a mining window — never a transcript.
   D-MEMORY says why: what a turn reads must be small enough to sit in a
   local model's context beside `world_flavor`, deterministic enough to key
   a fixture (D-LLM), and never rich enough to hand the next body a build
   (Lore 0001's fourth line).
3. **Floor documents are immutable except for backfill.** `apply_backfill`
   enforces that rooms, edges, seed, boss, checkpoint, stairs, heal, and
   rumors never change once stored, because a player may be standing in
   them. A turn respects that exactly: it never edits a stored floor. It
   bumps the world's rotation, and the next rotation's floors do not exist
   until the next run asks for them, generated one ahead as D-FLOOR already
   does. So the model work of a turn is spread over the next run's ordinary
   generation, not done in a burst at game over — except the account (Epic
   III), which is one call.
4. **Persona text at generation is a recorded capture, not a model call.**
   `persona_source.py` ships exactly one source, `RecordedPersonaSource`,
   shuffled by seed; the live counterpart was deferred to A5/C2 of RFC 0001
   and never written. Backfill *is* live (`backfill_service`). So "a persona
   told what happened here" needs a live persona source first (S3, which
   depends on nothing else here and can ship on its own), with the recorded
   one as its offline and transport-failure fallback, and the floor document
   saying which one wrote each persona.
5. **Rumors are templates and are minted at generation only.** `rumors.py`
   has two templates, alternates two categories, and reserves `about:
   player` for C4 (D-SCOPE). A2 mints the third category from the record,
   still as templates, still at generation: no model call, and the pool
   stays the floor's own record once written.
6. **`world_flavor` is the only description of the world a prompt carries**
   (Lore 0002, rule 1), and D-LORE says lore extends it and never replaces
   it. So the record never rewrites `world_flavor`. It is a second section —
   "What has happened on this stair" — appended to the persona, backfill,
   conversation, and account prompts by A3 and A4, structured, sorted, and
   bounded, so the recorded fixtures stay findable. The invention prompt is
   untouched: a Rite is named for what *this* body did, not for what the last
   one did.
7. **The floor id is `floor:{world}:{floor}`.** The game keys nothing on it
   across runs, but the corpse ledger and the floor state are per process
   and reload with the scene. A1 keys the stored record on `(world,
   rotation, floor)`, adds `rotation` to the document, and leaves the id
   alone: two documents with one id never exist in one run. Whether the id
   should carry the rotation is a settle item.
8. **A returning body's floor fetch can race the turn.** The game fetches
   floor zero on `start_run`; a player who restarts the instant the game-over
   screen clears would fetch before the turn's world-row bump commits. Per
   D-AUTH every wait has a bound and a fallback: A1 makes the floor read wait
   on the world row's turn-in-progress flag for a bounded time and, on
   timeout, serve the previous rotation's floor with a logged line, never a
   half-turned world.
9. **Model-call kinds.** `ModelCallKind` has invention, teaching, evolution,
   offer, backfill, mining, conversation, and (RFC 0008 A4) taunt. S3 adds
   `persona`, A3 `floor_name`, A4 `account`, and A5 `rotation`. Each rides
   the backfill job's shape: a job row, claim-and-swap, one `model_call` row.
10. **The offline mirror already turns without memory.** `start_run`'s fresh
    seed gives the local generator new geometry every run. B3 gives it a
    memory small enough to keep in `user://`: deepest floor, deaths per
    floor, and the names of kept skills, feeding the same rumor templates A2
    ships. No model, no account text: offline, the tale is the rumors.
11. **Rotation grammar has no home yet.** D-GEN says the model invents only
    inside the Effect grammar and D-BACKLASH extends that to backlashes.
    A5 adds a third grammar, `contract/schema/rotation.json`, with the same
    validator discipline (`skills/validator.py` is the model): an enumerated
    op set, clamps, a budget, `additionalProperties: false`. The two ops it
    ships act on things the floor generator already parameterises — the
    hostile-to-standing mix of a roster, and one extra named standing whose
    persona carries a `lineage` naming a persona who died in the last
    rotation (the seam #240 recorded). Every other candidate move is listed
    and refused until a later RFC.
12. **Persona ids repeat across rotations.** Found on review, 2026-10-05,
    against `ff1528b`. A persona's id is `persona:{floor}:{index}`
    (minted at generation, `floors/personas.py:152`, and by backfill,
    `:68`), the same in every rotation, and oracle state
    is keyed on it: conversation turns on `(world, actor, persona_id)`
    (`models/conversation_turn.py:55`), backfill jobs on `dead_persona_id`,
    and an NPC's own progress, window, and skills on its actor id
    `npc:<persona_id>` (D-NPC). Without a change, the next rotation's new
    persona on floor three would inherit the last rotation's conversation
    with a stranger and the dead one's skills. The floor id, by contrast, is
    minted (`floors/document.py:40`) and never read back. S1 and A1 give a
    persona id the rotation from rotation one on —
    `persona:r{rotation}:{floor}:{index}` — and leave rotation zero's ids,
    the floor id, and every event id as they are. Ids are parsed by prefix
    only (`domain/social.py:91`), so nothing that reads one changes. Event
    ids keep no rotation on purpose: the bravest's claim
    (`teaching_service.py:179`) is keyed on one, and the bravest's reward is
    once per body however many times the wheel turns (D-BRAVEST, as #483
    settles it).
13. **The offline mirror is unbounded.** D-BOTTOM says nothing cuts the
    mirror off at ten, and `run_bottom.gd` offers `go_back` and `go_on`
    whether or not an oracle is configured. B4 ends the offline descent at
    ten. Offline means no `--oracle`, so a listen server with no oracle is
    offline too, and B3's local record therefore never holds a floor deeper
    than ten.

What already works and needs no ticket: backfill (the first turn of the wheel,
per body per floor); the one-ahead generation job and its retry bound;
`taunt` and `returned` on the contract (#401); the keyed RNG that makes any
`(seed, floor)` derivation reproducible; and the full-run bot, which never
reads a floor name or a rumor and so needs no change.

### How this RFC is cut, from the last three sprints

The tickets below are shaped by what it took to land RFC 0006, 0007, and
0008, read off `git log` and the milestones:

- **Wave 0 is contract, and it ships the same day.** In each of the three,
  the S tickets merged within a day of buildout (0007: #316, #317 on
  2026-09-23; 0008: #388 on 2026-09-25), and every later ticket that failed
  did so where a fact it assumed was on the wire was not (#352, #353, #358,
  #371 — four "log it honestly" fixes in one sprint). Every new fact this RFC
  puts on the wire has a fixture for present and absent, a logged line, and
  a test that the oracle saw it, in S1 and S2, before anything reads it.
- **Ten tickets close in two days; eighteen leave a tail.** 0007's ten
  merged 2026-09-23 to 09-24, and drew thirteen follow-up PRs. 0004's
  eighteen still have two open (#193, #194), 0006's thirteen have one (#256).
  The open ones are the tickets with no game-visible surface. This RFC has
  thirteen tickets, and every A ticket has a B or a playtest capture that reads
  its output.
- **An audit against a SHA is what stopped the silent failures.** 0008 was
  the first RFC with a *what the engine does today* section; its first three
  findings were bugs any ticket would have hit. This RFC keeps the section.
- **A draft that rewords many standing decisions does not move.** RFC 0005
  has been awaiting the operator since 2026-09-20; it reverses D-ATTR and
  re-times D-TURN. RFC 0007 and 0008 each add mechanics on existing seams and
  reword at most a clause, and each went to buildout within a day. This RFC adds
  five decisions, rewords one clause each of D-SCOPE and D-BOTTOM (the
  offline descent, settled on review 2026-10-05), closes one open clause in
  D-BRAVEST, and corrects a parenthetical in D-TAUNT that D-RUN makes false. Of RFC 0008's record it rewords
  nothing: the per-body record D-RETURN proposes stays the body's, and the
  account this RFC adds reads the run instead.
- **Settle-on-review items answered on the ticket thread became contract**
  (#325's comment became D-RATCHET's second paragraph, recorded directly).
  So the settle list below is numbered, and each item names the ticket that
  would change if the reading is wrong.

### Epic I — The stair remembers

The oracle gains a run. The game names it on `hello` — the run id it minted at
`start_run`, keyed to the link epoch so a restarted process is a new run and a
reconnect is not — and closes it with `run_ended`, sent once by the authority
when `end_run` fires, carrying the reason (`death` or `returned`), the deepest
floor, and the bodies. The oracle keeps one row per run with what it already
learns at ingest, folded as it lands: verbs by kind, the split between strikes
and social verbs, floors entered, floors cleared, personas killed and who
killed them, standings broken and into what, Rites granted with their names
and motifs, the bravest bested and by which path, the deepest floor, and how
the run ended. Nothing raw is stored. The row is the record, and it is
complete the moment the run ends.

The record is bounded the way a mining summary is: sorted, counted, and cut at
a character limit, so it renders to one deterministic prompt section. It is
never shown to the invention prompt. It carries no effect, no proficiency, and
no skill document — a Rite's *name* is in it, because a name is what the world
remembers; its effects are not, because handing the next body a build is the
line the lore refuses (Lore 0001, *What a shared world must not be allowed to
break*).

### Epic II — The wheel

When a run ends in a wipe — `run_ended` with reason `death` — the world's
rotation ordinal goes up by one, and the world's seed is turned: the next
rotation's floor seed is the keyed RNG of the world seed and the ordinal, so a
rotation is reproducible from `(world, rotation)` and no two rotations share a
room graph. No stored floor is edited; the next run's floors are generated on
demand, one ahead, as today, and each carries its rotation. A run that ends by
a return, or is abandoned by a dead game process, closes its row and turns
nothing: a party that walks out leaves the stair as it found it, and a server
reset during testing never turns the wheel. For testing, a management command
turns the wheel or resets a world to rotation zero without a run.

Three of the floor's own parts read the record at generation:

- **The rumor pool** gains the reserved third category. A rumor `about:
  player` names what the last run did in the world's terms: how far they got,
  what the ones below named them (a Rite's name, because a descender has no
  name of their own and *the only descenders who ever mattered are the ones
  who did something worth a name*), who died on this floor and who was
  blamed, whether the bravest fell. Templates, as today; the subject is the
  actor id; the pool is still written once.
- **Persona text** comes from a live source told the record's section for
  this floor: who died here, who was talked round, what the last one down
  was named. The recorded source stays as the fallback when no model answers
  in the generation job's bound, and the document says which wrote each
  persona. A floor nothing happened on gets personas that know nothing, as
  today.
- **The floor is named.** After a run, every floor it touched is named from
  what happened there, by one model call at the next rotation's generation of
  that floor, at most forty characters, in the persona register, from the
  record's section for that floor. A floor the last run never reached has no
  name. The name is shown wherever the floor index is shown today.

The first rotation of a fresh world is rotation zero: no record, no names, the
floors exactly as they are generated today. A stair is the oracle's one world
(`settings.world_id`, one per instance), so a rotation belongs to the server's
database and every party that plays on it walks the same rotation; a party
system with progression of its own on one server is a later RFC's.

Offline, the stair ends at ten. When floor ten's boss dies on a run with no
oracle, each living body is first shown one card in the world's voice (D-CARD:
the depths know no bounds), then the bottom screen with only the way back up,
saying in the plain register that the full descent is played online. The
climb home is D-RETURN unchanged. The mirror generates nothing past ten. A run
under `--oracle` is asked as D-BOTTOM asks today.

### Epic III — The account rewritten

The surface's account (Lore 0003) becomes text the world writes. At each
turn, one model call writes one paragraph in the surface's voice — *we*
meaning the living above, the surface's nouns, the account's register — from
the record and the previous paragraph: what the village now says about the
stair after this run. Where the last run went past five, the account says so
in the surface's way, wrong about what it cannot know. The paragraph is stored
on the world row against its rotation, is served to the game on `hello`, and
is shown on a screen in the hub, in the plain register, as something people
say (D-CARD: the account is never a card). Offline, the screen shows the
shipped paragraph. A recorded fixture serves it in tests.

The account reads the run record, so every run on the stair moves it. RFC
0008's per-body record — the deepest floor *this body* has returned from,
which that body's rumors read — is untouched; the two answer different
questions. A body's rumors say what the stair knows about you. The account
says what the village believes about the stair.

### Epic IV — What the floor grows

The operator's question — *what grand features does the game need in order to
satisfy how the players are playing* — is answered the only way this project
answers such questions: with a grammar. A turn may ask the model what the
stair should grow, and the model answers inside `rotation.json`: a list of
moves, each an enumerated op with clamped parameters, validated by the
pipeline, budgeted per rotation, applied by the floor generator when the
rotation's floors are built, and refused entirely when anything is outside
the grammar. This is D-GEN's line drawn a third time: verbs are fixed, effects
are a grammar, backlashes are a grammar, and now world moves are a grammar.

Two moves ship, chosen because the generator already parameterises them:

- **`roster_mix`** — shift one floor's hostile-to-standing ratio within a
  clamp, so a run that talked its way down meets a floor with more standing
  and a run that cut its way down meets more hollows. The world answers the
  play; it does not reward it. The Rote wants one shape (D-ROTE), and a floor
  that grows more of what the last body did is the Rote's own pressure made
  visible.
- **`add_standing`** — one extra persona on one floor whose document carries
  a `lineage` naming a persona who died there in the previous rotation, in
  the shared name pool, with the same seeded stats as any persona. This is
  the seam #240 recorded, built narrowly. The replacement in a backfill knows
  who died; the kin in the next rotation knows who died *last time*.

Every other candidate — extra rooms, a changed respawn timer, a new floor
event, a second stair, a named boss lineage — is listed in the schema's
description as refused, so the next RFC adds to a list rather than to a
blank.

The grammar, its validator, its fixtures, and the generator's application of
a stored move ship whether or not a live turn ever asks for one. The ask
itself sits behind a setting that defaults off, so the operator's frequent
server resets during testing exercise the wheel without a rotation call, and
a recorded fixture exercises the grammar without a turn.

## Phasing

| Wave | Track A (oracle) | Track B (game) | Seams / docs |
|------|------------------|----------------|--------------|
| 0 (seams, blocking) | S2 — the run and the record · S3 — a live persona source (standalone) | | S1 — contract: the run, the rotation, the name, the account, the grammar |
| 1 | A1 — the wheel turns · A2 — the rumor pool reads the record | B1 — name the run, close the run, fetch the rotation · B4 — the offline mirror ends at ten | |
| 2 | A3 — the floor's name and the record in the prompts · A4 — the account · A5 — the rotation grammar | B3 — the offline mirror remembers | |
| 3 | | B2 — the account screen and the named floor | |
| 4 | | | C1 — docs: carry these decisions into ARCHITECTURE.md |

## Resolved decisions

Every `D-*` below is a **proposal**. None is the contract until a pull request
touching `ARCHITECTURE.md` carries it and the operator merges that pull request.
Rewords of standing entries are marked as such.

- **D-RUN — The oracle knows a run.** A run is a row on the oracle keyed by the id the game mints at `start_run` from its link epoch and run seed; `hello` names it and `run_ended` closes it with a reason (`death` or `returned`), the deepest floor, and the bodies. A run is closed at most once, and a `hello` naming a new run for an actor whose run is still open closes the old one as abandoned, so a dead game process never wedges the wheel. The row keeps the record (D-MEMORY) folded at ingest; nothing else on the oracle is keyed by run.
- **D-WHEEL — The world turns when a run ends in a wipe.** Closing a run with reason `death` — every body dead, none returned — raises the world's rotation ordinal by one and turns its seed by keyed RNG of `(world seed, rotation)`; a run closed by `returned` or as abandoned turns nothing, and neither does a server reset. A management command turns or resets a world for testing. A world is the oracle instance's one world, so a rotation is the server's. From rotation one on a persona's id carries its rotation (`persona:r{rotation}:{floor}:{index}`), so nothing the oracle keys on a persona crosses a turn; rotation zero's ids, the floor id, and event ids are unchanged. No stored floor document is ever edited by a turn; the next rotation's floors are generated on demand, one ahead (D-FLOOR unchanged), each carrying its `rotation`, from that rotation's seed and the previous run's record. A floor read during a turn waits a bounded time and then serves the previous rotation with a logged line (D-AUTH). Rotation zero has no record and is generated exactly as today. Backfill (D-NPC) is unchanged and is the same principle applied within a rotation.
- **D-MEMORY — A turn reads a bounded record, never a transcript, and never a build.** The record is counts and named facts folded at ingest and cut at a character limit, rendered as one sorted, deterministic prompt section appended after `world_flavor` (D-LORE: extends, never replaces). It names Rites and personas; it carries no effect, proficiency, or skill document, and it is never shown to the invention prompt. Rumors read it as templates; persona text, floor names, the account, and the rotation grammar read it through model calls that ride the backfill job's shape and are served offline from recorded fixtures (D-LLM).
- **D-ACCOUNT — The account above is written by the world and shown on a screen.** At each turn one model call writes one paragraph in the surface's voice from the record and the previous paragraph, stored on the world row against its rotation, served on `hello`, and shown in the hub on a screen in the plain register as something people say. It is never a card (D-CARD unchanged) and gates nothing (D-LORE unchanged). It reads the run record, so every run on the stair moves it; RFC 0008's per-body record is untouched and is what a body's own rumors read.
- **D-GROW — The world grows only inside the rotation grammar.** A turn may ask the model what the stair should grow, and the answer is validated against `contract/schema/rotation.json` with the discipline D-GEN gives effects: enumerated ops, clamped parameters, a per-rotation budget, and a whole-reply refusal for anything outside it. Two ops ship — `roster_mix` and `add_standing` with a `lineage` — and every other candidate is listed as refused. The generator applies validated moves when it builds the rotation's floors; nothing is applied to a stored floor. This extends D-GEN and D-BACKLASH and mints no verb.
- **D-SCOPE — Out of scope for v0.1.0.** *Rewords one clause of the standing D-SCOPE.* "Shared world between players" stays excluded and RFC 0002 stays reserved for it. Added: the memory of a run travels to the next run on the same stair through the record (D-MEMORY), whoever plays it, and that is the first thing to travel; a rumor `about: player` is now minted, naming what the last run did and never who. What a living descender may hand another — a Rite, a loan stamped with a real player's name — is still RFC 0002's.
- **D-BOTTOM — The first boss floor is the false bottom.** *Rewords the standing D-BOTTOM's offline clause.* Online, unchanged: when floor ten's boss dies each living body is asked once per run whether to go back up or go on, and going on is the oracle's endless descent. Offline (no `--oracle`), the descent ends at ten: the body is shown one card in the world's voice (D-CARD), then the bottom screen with only "go back", saying in the plain register that the full descent is online, and the local mirror generates no floor past ten. Offline, a scripted or `--skip-intro` body is answered "go back" for it, and a bot answers "go back" through the real screen and stops; online, both are answered as today ("go on" for a scripted or `--skip-intro` body). "Nothing cuts the mirror off at ten", "the local mirror's otherwise" (going on now means only the oracle's descent), "a scripted or `--skip-intro` body is answered 'go on' for it" (now online only), and "a later version may reserve the full descent for online play; this one does not" are replaced. The climb home and the run's end are D-RETURN's, unchanged; no new end reason exists.
- **D-BRAVEST — The miniboss on the fives.** *Closes one open clause.* The `also open` clause on the online reveal, and the sentence that D-BOTTOM's "later version" line stands as written, are deleted: D-BOTTOM's reword above settles both. The open clauses on skill slots and the claim's re-arm are RFC 0011's.
- **D-TAUNT — A boss floor's boss is a pure function of the seed.** *Corrects one parenthetical.* "The oracle has no run" stops being true under D-RUN; the taunt still re-arms when a body's run ends by a `death` or `returned` frame, and stays stored against the actor. Nothing else changes.
- **D-NPC — NPCs run the player's engine.** Unchanged. A killed NPC is still backfilled with a persona derived from what happened on that floor; D-WHEEL applies the same rule to generation across rotations.
- **D-FLOOR — Oracle generates one floor ahead.** Unchanged. A rotation's floors are still generated one ahead; a turn only decides which rotation they belong to.
- **D-LORE — Lore is imitable, never obeyable.** Unchanged. The record and the account extend `world_flavor` in their own sections and gate nothing.
- **D-GEN — Fully generative above a fixed verb set.** Unchanged. D-GROW is a third grammar under it, not a widening of it.
- **D-LLM — One model, recorded in tests.** Unchanged. Every model call this RFC adds (the floor name, the account, the rotation grammar, the persona source) rides the authority-owned client and audit path, and no test hits a model: each is served from a recorded fixture.
- **D-CARD — The world speaks on the card; the game speaks on the screen.** Unchanged. The account is a screen, never a card; the one card this RFC adds is the offline cap's intertitle at floor ten (D-BOTTOM above).
- **D-RETURN — A body that walks back up out of the Descent ends its run alive and keeps what it holds.** Unchanged. The offline "go back" at floor ten takes this path and ends the run `returned`; no new end reason exists.

### Settled on review — 2026-09-26

Readings of the operator's 2026-09-25 message, with the operator's answers of
2026-09-26:

1. **Only a full team wipe turns the wheel.** Settled. A run ending by a
   return (RFC 0008) closes its row and turns nothing; so does an abandoned
   run and a server reset. `run_ended` keeps `returned` as a reason because
   the run still has to close. Regenerating the stair on a wipe, rather than
   expanding it in place, is the operator's stated preference.
2. **The record is the stair's or the body's — dissolved.** The question
   was whether the number RFC 0008 tracks per body (the deepest floor this
   body has returned from, which its rumors read) should instead become one
   number for the whole server. It need not: the account reads the run
   record and the body keeps its own record. Nothing in RFC 0008 is
   reworded.
3. **The persona source is worth building standalone.** Settled. It is a
   sibling of the backfill service, which is already live: a job table, a
   prompt, a recorded fixture, a fallback, and a `source` field on the
   persona. It is S3 below, with no dependency on anything else in this RFC,
   so it can ship first or on its own; A3 conditions whichever source exists
   on the record.
4. **The rotation grammar is built even if nothing reaches it.** Settled.
   The schema, validator, fixtures, and the generator's application of a
   stored move ship; the live ask sits behind a setting that defaults off.

### Settled on review — 2026-10-05

Items 5 to 9 were open after the code audit. The operator answered them on
2026-10-05 in the design session that also settled the offline descent; items
10 and 11 are new from that session. Each item was put to the operator as named
options with a recommendation, and the operator chose. Items 8 and 11 are the
recommendations the operator accepted, not the operator's own wording; item 10
quotes the operator. Each names the ticket that changes if the
reading is wrong.

5. **A turn is per stair, and every run on the stair feeds it.** Settled. A
   stair is the oracle instance's one world, which is to say the server's
   database. On a listen server the party is one run; on a shared oracle the
   next run is whoever connects next, which is why D-SCOPE gains a clause.
   Per body was refused: rotation and floors are keyed by world, so a per-body
   record would name floors other bodies walk. A party system with
   independent progression on one server (the operator's model is Diablo II's)
   is a later RFC's. (S2, A2, A4)
6. **"Regenerate or expand" is regenerate now and expand inside a grammar.**
   Settled. New rooms, realms, villages, and stairs are all reserved ground (Lore
   0003). D-GROW's two ops are the expansion this RFC ships; the refused list
   is the door. (A5)
7. **A model's mistakes become lore.** Settled. A floor name or an account paragraph
   that is wrong about the run is kept, as a Rite's name is kept; the record
   is the truth and the text is what people say. Nothing validates the prose
   against the record beyond length and the reserved words. (A3, A4)
8. **The floor id stays `floor:{world}:{floor}`; persona ids carry the
   rotation.** Settled, and the question moved. Nothing reads a floor
   document back by its id. Persona ids are what would cross a turn (finding
   12), so from rotation one they are `persona:r{rotation}:{floor}:{index}`;
   rotation zero and every event id are unchanged, so every fixture holds and
   the bravest's claim stays once per body across turns. (S1, A1)
9. **Offline, the tale is the rumors.** Settled. The mirror keeps a small
   local record and feeds the same templates; it writes no account and names
   no floor, because it has no model and the recorded fixtures are one
   world's captures. Under item 10 the record never goes deeper than ten.
   (B3)
10. **Offline ends at ten, and the reveal is at the bottom.** Settled. The
    operator's words: when you beat the boss, *play online with your friends
    and your favorite AI to get the full version*. When floor ten's boss
    falls on a run with no oracle, a card in the world's voice, then the
    bottom screen with "go back" only and the plain-register line that the
    full descent is online. The run ends `returned` by D-RETURN's climb; a
    third end reason (`cleared`, ending the run on the spot) was refused as a
    new end path for no gain, and a soft reveal that left the offline descent
    endless was refused because the operator wants the procedural depths to
    be online only. Floor five's taunt (D-TAUNT) stays the lure. (B4, C1)
11. **Run rows are kept.** Settled. A run row is one record cut at a character
    limit, so it grows linearly and small in runs; no retention rule is added,
    and #210 stays about `VitalCredit`. (S2)

## Tickets

### S1 — Contract: the run, the rotation, the name, the account, and the grammar

- **Epic:** none
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** D-RUN needs the game to name and close a run, D-WHEEL needs a floor to carry its rotation, D-MEMORY needs a floor name and a lineage on a persona, D-ACCOUNT needs the account on `hello`, and D-GROW needs a grammar. Add `run` to `hello`; a `run_ended` link message (`run`, `reason` in `death`/`returned`, `deepest_floor`, `actors`, `epoch`); `rotation` (integer, default 0) and optional `name` (max 40) to the floor document; optional `lineage` and `source` (`recorded`/`model`) to a persona; an `account` object (`rotation`, `text` max 600) on `hello`; and `contract/schema/rotation.json` with ops `roster_mix` (`floor`, `shift` clamped to ±0.25) and `add_standing` (`floor`, `lineage`), `additionalProperties: false`, a refused-ops list in its description, and fixtures valid and invalid. Every new field has a fixture present and absent; the floor id format is unchanged, and a persona id from rotation one on is `persona:r{rotation}:{floor}:{index}` with rotation zero's `persona:{floor}:{index}` unchanged, stated in the floor schema's persona `id` description (settle item 8, finding 12); `run_ended` keeps every reason because a run must close however it ends, and only `death` turns the wheel (D-WHEEL).
- **Scope:** D-RUN, D-WHEEL, D-MEMORY, D-ACCOUNT, D-GROW
- **Acceptance:**
  - A `hello` with and without `run` and `account`, and a `run_ended` for each reason, validate and round-trip on both sides in CI; a `run_ended` with an unknown reason is rejected.
  - A floor document with `rotation` and `name`, and one with neither, both validate; a name over forty characters is rejected; a persona with `lineage` and `source` round-trips.
  - A rotation-one floor fixture whose persona ids are `persona:r1:{floor}:{index}` validates and round-trips on both sides, and every existing rotation-zero fixture is unchanged.
  - `rotation.json` accepts a reply with one `roster_mix` and one `add_standing` inside clamp, rejects a shift outside ±0.25, rejects an op not in the enum, and rejects any extra property; the description lists the refused ops.
  - The drift test between the schema and both implementations passes and `game/contract/` is re-synced.

### S2 — Oracle: the run and the record

- **Epic:** I
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** S1
- **Context:** The oracle has no run (RFC 0008 finding 4). Add a `run` table keyed by the game's run id with world, actors, started and ended timestamps, reason, deepest floor, and a JSONB record; bind each link connection to the run its `hello` names; fold the record at ingest — verbs by kind, strike versus social split, floors entered and cleared, personas killed and killers, breaks by state, Rites granted with name and motif, bravest bested and by which path — and close the run on `run_ended`, at most once, logging `link_run_ended`. A `hello` naming a new run for an actor with an open run closes the old one as `abandoned`. Render the record as one sorted, character-bounded prompt section the way `motifs/summary.py` renders a window, with a per-floor slice.
- **Scope:** D-RUN, D-MEMORY
- **Acceptance:**
  - A `hello` naming a run creates the row once; a second `hello` with the same run on a reconnect creates nothing; a `hello` naming a different run for the same actor closes the first as `abandoned`.
  - Events, deaths, taught breaks, grants, and a bravest's fall ingested on a bound connection appear in that run's record with the counts and names the frames carried, and the same frames replayed change nothing.
  - `run_ended` closes the run with its reason and deepest floor exactly once; a second `run_ended` for the same run is acknowledged and changes nothing; the closing is logged.
  - The rendered record section is byte-identical for the same row regardless of ingest order, is cut at its limit, and contains no effect, proficiency, or skill document.
  - The `run` table's revision is one head and upgrades an empty and a populated database without an allowlist; `uv run ruff format --check .` passes from `oracle/`.

### S3 — Oracle: a live persona source

- **Epic:** none
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** Persona text at generation is a recorded capture (`RecordedPersonaSource`, the only source since RFC 0001 A7); backfill is live and personas are not. Add a live source on the backfill job's shape — job row, claim-and-swap, `RecordingModelClient`, `ModelCallKind.persona` — whose prompt is `NPC_VOICE`, "The world" (`world_flavor`), and the persona's fixed identity as the backfill prompt already gives it; the recorded source is the fallback when the generation job's bound passes, and each persona's `source` (S1) says which wrote it. Standalone by design: it depends on nothing else in this RFC and changes no document a recorded run already produced, since a world with no reachable model generates exactly as today. The prompt is checked against Lore 0002 before the fixture is recorded.
- **Scope:** D-MEMORY, D-LLM
- **Acceptance:**
  - A floor generated with a reachable recorded fixture carries personas with `source: model`, one `model_call` row of kind `persona` per persona, and prompts that carry `world_flavor` under "The world" and no second description of the world.
  - With the model unreachable within the bound, the same floor carries `source: recorded` personas identical to today's and a logged fallback; the generation job never fails on a model failure.
  - A restart mid-job re-drives it and appends no second persona.
  - A recorded fixture serves the call; no test reaches a model; Lore 0002's reserved words and voice rules are honoured.

### A1 — Oracle: the wheel turns

- **Epic:** II
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S2
- **Context:** Floors are keyed on `(world, floor)` and the world seed is fixed, so a connected world serves the same floors every run. Add a `world_record` row (world, rotation, turning flag, account); key `floor_record` on `(world, rotation, floor)` and derive the rotation's seed by keyed RNG of `(seed_for_world, rotation)`; on a run closing with reason `death`, raise the rotation by one inside the turn and clear the flag when the turn's own work (A4's account job enqueued) is committed; a run closing by `returned` or as abandoned turns nothing. Add a management command (`python -m isekai_oracle.floors.turn <world> [--reset]`) that turns the wheel or resets a world to rotation zero without a run, for testing. `read_floor` and `generate_floor` serve the world's current rotation, stamp `rotation` on the document, and, while the turning flag is set, wait a bounded time before serving the previous rotation with a logged line (D-AUTH). No stored document is edited by a turn. From rotation one, mint persona ids as `persona:r{rotation}:{floor}:{index}` everywhere a persona id is minted (generation, `floors/personas.py:152`; backfill's `next_persona_id`, `:57`), so conversation turns, backfill jobs, and an NPC actor's progress never cross a turn (finding 12); event ids keep no rotation. The rotation in a minted id is always the rotation of the floor document being generated or backfilled, never the world's current rotation, so a backfill against a document served from the previous rotation mints that rotation's id. A backfill job carries no rotation column: it reads its rotation from the dead persona's id (no `r` segment is rotation zero) and resolves that rotation's document, so a job queued by a wiping run's last deaths completes against the floor it was queued for. Rotation zero generates exactly as today, byte for byte, so every existing floor fixture still holds.
- **Scope:** D-WHEEL
- **Acceptance:**
  - A world's rotation-zero floor N is byte-identical to the floor N generated before this ticket for the same world and seed.
  - Closing a run with reason `death` raises the rotation by one; floors read after it carry the new rotation and a different room graph from the same floor in the previous rotation; the previous rotation's rows are kept.
  - Closing a run with reason `returned`, or by a `hello` that abandons it, raises the rotation by none; the management command turns it by one and `--reset` returns it to zero, each logged.
  - A floor read during a turn returns within the stated bound; on timeout it serves the previous rotation's document and logs it.
  - Two runs closing concurrently on one world raise the rotation by exactly two, and a `run_ended` replay raises it by none.
  - A rotation-one floor's persona ids carry `r1`, a backfill on it mints an `r1` id, and a conversation with a rotation-one persona on floor N reads no turn from rotation zero's persona of the same floor and index; event ids are identical across rotations.
  - A backfill job queued on rotation zero that runs after the turn completes against rotation zero's document and mints a rotation-zero id, and the rotation-one document is untouched.
  - The revision is one head (`uv run alembic heads`); upgrading a populated database lands every existing `floor_record` row at rotation zero through the column default with no data pass and no allowlist; a world with no `world_record` row reads as rotation zero and gets its row lazily; `uv run ruff format --check .` passes from `oracle/`.

### A2 — Oracle: the rumor pool reads the record

- **Epic:** II
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** A1
- **Context:** `rumors.py` alternates two template categories and reserves `about: player`. Mint the third from the previous rotation's record at generation, as templates: how far the last run got, what the ones below named them (a granted Rite's name), who died on this floor and who was blamed, whether the bravest fell. The subject is the actor id; the text never contains an actor id, an effect, or a number the effect owns. The alternation becomes a three-way split when a record exists and stays two-way on rotation zero, so every existing rumor fixture holds.
- **Scope:** D-MEMORY, D-SCOPE
- **Acceptance:**
  - A rotation-zero floor's rumor pool is unchanged from today.
  - A floor generated after a run that reached floor four and was granted a Rite carries at least one `about: player` rumor naming the Rite and one naming the depth, with no actor id in any text.
  - A floor on which a persona died in the previous rotation carries a rumor naming them and the killer's name where the killer was a persona, and "nobody has said who" where it was a player.
  - The pool for the same `(world, rotation, floor)` is byte-identical across generations.

### A3 — Oracle: the floor's name and the record in the prompts

- **Epic:** II
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** A1, S2, S3
- **Context:** No prompt is told what happened on the stair, and no floor has a name. Append one section, "What has happened on this stair", to the persona (S3), backfill, and conversation prompts, from the record's slice for that floor, rendered by S2 and appended after "The world" so `world_flavor` stays the only description of the world (Lore 0002 rule 1); the invention prompt is untouched. Add `ModelCallKind.floor_name` on the backfill job's shape, enqueued when a rotation's floor is generated and the previous run touched that floor: one name of at most forty characters in the persona register, stored as the document's `name`; a floor never reached gets none. Every prompt whose text changes re-records its fixtures (D-LLM), and both prompts are checked against Lore 0002 first.
- **Scope:** D-MEMORY, D-WHEEL
- **Acceptance:**
  - A persona, backfill, or conversation prompt built for a floor with a record carries the floor's slice under "What has happened on this stair" after "The world", and one built on rotation zero carries no such section and is byte-identical to today's.
  - A floor the previous run touched carries a `name` of at most forty characters and a `model_call` row of kind `floor_name`; a floor it never reached carries no name and enqueues no call; a model failure leaves the floor unnamed with a logged line.
  - Rotation zero enqueues no floor-name call and generates as today.
  - Recorded fixtures serve every re-keyed prompt and the floor name; no test reaches a model; Lore 0002's reserved words and voice rules are honoured.

### A4 — Oracle: the account

- **Epic:** III
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** A1, S2
- **Context:** Nothing writes the surface's account back. On a turn (A1), enqueue one `ModelCallKind.account` job on the backfill shape whose prompt carries `world_flavor`, the previous account paragraph, and the run's rendered record, and asks for one paragraph of at most 600 characters in the voice of the living above — the surface's nouns, *we* meaning the ones who have not been down — saying what the village now says about the stair. Store it on the world row against the new rotation and serve it on `hello`. The shipped paragraph for rotation zero is Lore 0003's last three sentences. The prompt is checked against Lore 0002 and Lore 0003's writing rules 6 and 7 before the fixture is recorded.
- **Scope:** D-ACCOUNT
- **Acceptance:**
  - A turn enqueues exactly one account job whose prompt carries the previous paragraph and the record; a `run_ended` replay, a return, and an abandonment enqueue none.
  - The stored paragraph is at most 600 characters, is keyed to the rotation, and is returned on `hello`; rotation zero returns the shipped paragraph.
  - A model failure leaves the previous paragraph in place with a logged line and never blocks the turn.
  - A recorded fixture serves the line; the model-call row carries kind `account`.

### A5 — Oracle: the rotation grammar

- **Epic:** IV
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** S1, A1
- **Context:** No grammar bounds what a turn may change. Add `ModelCallKind.rotation` on the backfill shape: on a turn, and only when the setting `ISEKAI_ROTATION_MOVES` is on (default off), one call asks the model, from the record, for a list of moves in `rotation.json`'s grammar; the validator (on `skills/validator.py`'s pattern) rejects the whole reply for any op outside the enum, any parameter outside its clamp, any extra property, or more moves than the per-rotation budget (two), with a distinct code per refusal, keeps the raw reply as provenance, and never retries a refusal. Validated moves are stored on the world row for the rotation; the floor generator applies `roster_mix` when it builds that floor's roster and `add_standing` by adding one persona with the named `lineage` through the ordinary persona path (S3 when it exists, the recorded source otherwise). The validator, the schema fixtures, the storage, and the generator's application of a stored move are tested with the setting off, through a stored move and a recorded fixture, so the grammar ships whole whether or not a live turn ever asks. The prompt is never told it is designing (Lore 0002 rule 5): it is asked what the stair grew after what happened.
- **Scope:** D-GROW
- **Acceptance:**
  - A reply with one in-clamp `roster_mix` and one `add_standing` naming a persona who died in the previous rotation is applied: that floor's generated roster ratio shifts by the amount and one extra persona carries the lineage and a shared-pool name.
  - A reply with an op outside the enum, a shift outside ±0.25, a third move, an extra property, or a lineage naming nobody in the record is refused whole with its distinct code, stored raw, and the rotation's floors generate as if no moves were made.
  - A model failure or timeout applies no moves and never blocks the turn; with the setting off, a turn enqueues no rotation call and a move stored on the world row is still applied at generation.
  - Recorded fixtures cover an accepted and a refused reply; no test reaches a model.

### B1 — Game: name the run, close the run, fetch the rotation

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** `RunState.start_run` mints a seed and `end_run` is called from `game_over_flow.gd` with no word to the oracle. Mint a run id from the link epoch (#335) and the run seed at `start_run`, send it in `hello`, and send `run_ended` once from the authority when `end_run` fires, with the reason (`death` when no living player remains, or `returned` once RFC 0008 B3 lands), the deepest floor, and the bodies; a resend on reconnect carries the identical frame. Read `rotation` and `name` off every floor document and expose them on the floor state; the offline sandbox sends nothing and reads rotation zero. Log the run id on `link_hello` and `link_run_ended` the way #371 logs a death.
- **Scope:** D-RUN, D-WHEEL
- **Acceptance:**
  - A connected run's `hello` carries a run id that differs between two launches of the same process and is identical across a reconnect within one run.
  - `end_run` on the authority sends exactly one `run_ended` with the run's reason and deepest floor; a client never sends one; a scripted death run's frame is captured in the link log.
  - A floor document's `rotation` and `name` are readable from the floor state and default to zero and empty when absent.
  - gdUnit4 covers the frame and the reads; `TestSupport.assert_input_flag_clear` passes after each test.

### B2 — Game: the account screen and the named floor

- **Epic:** III
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** B1, A4
- **Context:** Nothing shows the surface's account, and every floor label says `Floor %d`. Show the `account` received on `hello` in the hub on a screen in the plain register, styled as the run-event screen is, labelled as what people above say, dismissable by any input from its first frame, shown once per rotation per body; offline, show the shipped paragraph. Where a floor has a `name`, show it beside the index on the death overlay, the game-over screen, the build screen, and the run-event screen. The full-run bot dismisses the screen through the same choose call it uses for every other screen.
- **Scope:** D-ACCOUNT, D-MEMORY, D-CARD
- **Acceptance:**
  - A connected run whose `hello` carried an account shows it once in the hub and not again until the rotation changes; an offline run shows the shipped paragraph.
  - Any input on the screen's first frame dismisses it and the input-handled flag is clear afterward; a joining peer sees the screen state the authority holds.
  - A floor with a name shows it on all four surfaces; a floor without one shows the index alone, unchanged from today.
  - The full-run bot's offline run passes the screen; a playtest capture of the screen and a named floor is filed under `docs/playtests/`.

### B3 — Game: the offline mirror remembers

- **Epic:** II
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** A2, B4
- **Context:** `start_run` already draws a fresh seed per offline run, so the local generator turns without memory. Keep a small local record in `user://` — rotation count, deepest floor, deaths per floor with the killer's kind, kept skill names — written when `end_run` fires with no oracle configured, and feed it to `LocalFloorGenerator` so its rumor pool mints the same `about: player` templates A2 ships, keyed by the same salts, and its floors carry the local rotation. No account, no floor name, no model: the local record never leaves the machine and is cleared by a launch flag for tests.
- **Scope:** D-WHEEL, D-MEMORY
- **Acceptance:**
  - An offline run that ends on floor three and is followed by a second launch produces a floor zero whose rumor pool names the depth and, where a persona died, the death, and whose `rotation` is one.
  - With the clear flag, the second launch generates rotation zero exactly as today, so every existing offline fixture and bot run holds.
  - A run under `--oracle` writes no local record.
  - The local record's deepest floor never exceeds ten, the offline cap B4 sets.
  - gdUnit4 covers the record's round-trip and the pool; the full-run bot passes both launches.

### B4 — Game: the offline mirror ends at ten

- **Epic:** II
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** none
- **Context:** D-BOTTOM lets the offline mirror descend forever, and `run_bottom.gd` offers `go_back` and `go_on` whether or not an oracle is configured (finding 13). With no `--oracle`, when floor ten's boss falls and the floor clears, show each living body one skippable card in the world's voice (D-CARD, shipped text, no model) saying the depths know no bounds, then the bottom screen with `go_back` only and one plain-register line saying the full descent is played online; floor ten's stairs down stay shut offline, and `FloorLoader._load_local` refuses a floor past ten by lowering its range check from `LOCAL_GENERATED_FLOOR_MAX` (9999, `game/floors/floor_loader.gd:31`, checked at `:200`) to ten. Offline is the loader's existing predicate, an empty `_oracle_base_url` (`floor_loader.gd:98`); `RunBottom` reads the same predicate rather than minting a second one. Migrate every suite that relies on endless offline descent to a stubbed-oracle arena or to the cap: `test_run_bottom.gd` (`test_a_body_that_went_on_descends_and_floor_eleven_loads_offline` and its other `GO_ON` uses), `test_run_return.gd`'s offline `GO_ON` answers, `test_taunt_card.gd`'s, and `test_floor_loader.gd`'s `LOCAL_GENERATED_FLOOR_MAX + 1` cases. The climb home and the run's end are D-RETURN's, unchanged, so the run ends `returned` and no new end reason is added. Offline, `auto_answer` (scripted capture, `--skip-intro`) answers `go_back`, and the full-run bot answers `go_back` through the real screen and stops; under `--oracle` the ask is exactly today's. Card text is checked against Lore 0002 and D-CARD before it ships; the online line names no product, only that the full descent is online.
- **Scope:** D-BOTTOM, D-RETURN, D-CARD
- **Acceptance:**
  - An offline run that clears floor ten shows the card once per body, skippable by any input from its first frame, then a bottom screen offering only `go_back`; the input-handled flag is clear after each.
  - Offline, floor ten's stairs down never open, and asking `FloorLoader` for floor eleven or deeper offline is an error, not a floor.
  - No suite relies on an offline descent past ten: every test that answered `GO_ON` offline or loaded floor eleven offline is migrated, and `scripts/game-tests.sh` passes with the same suite list.
  - A body that answers `go_back` offline climbs and ends its run `returned` exactly as D-RETURN's online path does today.
  - Under `--oracle`, the floor-ten ask still offers `go_on` and `go_back` and shows no card; a scripted or `--skip-intro` body there is still answered `go_on`.
  - The full-run bot run offline with `--run-floors` above ten stops at floor ten with `go_back` and reports it; gdUnit4 covers the card, both screens, and the generator's refusal.

### C1 — Docs: carry these decisions into ARCHITECTURE.md

- **Epic:** none
- **Wave:** 4
- **Sprint:** 4
- **Depends on:** A5, B2, B3, B4, S3
- **Context:** Write against D-BRAVEST as #483 left it (merged in #489), and keep one ARCHITECTURE.md pull request open at a time, since two conflict on rebase. Add D-RUN, D-WHEEL, D-MEMORY, D-ACCOUNT, and D-GROW to ARCHITECTURE.md as one-paragraph principles under the concerns they belong to; reword D-SCOPE's shared-world clause and D-BOTTOM's offline clause as stated above, and correct D-TAUNT's "the oracle has no run" parenthetical; in D-BRAVEST, delete the `also open` clause on the online reveal and the sentence saying D-BOTTOM's "later version" line stands as written, since D-BOTTOM's reword now carries both, and leave D-BRAVEST's two other open clauses (skill slots, the claim's re-arm) to RFC 0011; cite D-NPC, D-FLOOR, D-LORE, and D-GEN as unchanged, and RFC 0008's D-RETURN as untouched. Update Lore 0003's "The world writing itself back" and Lore 0001's "Reserved ground" to say the mechanism exists and point here. The operator approves and merges this pull request; no agent merges a change to ARCHITECTURE.md.
- **Scope:** D-RUN, D-WHEEL, D-MEMORY, D-ACCOUNT, D-GROW, D-SCOPE, D-BOTTOM, D-TAUNT, D-BRAVEST
- **Acceptance:**
  - Each new `D-*` appears in ARCHITECTURE.md with a link to this RFC's resolved decisions, and the D-SCOPE and D-BOTTOM rewords each state what they replace.
  - D-BOTTOM no longer says the local mirror goes on past ten, and its scripted and `--skip-intro` answer is "go on" online and "go back" offline.
  - D-TAUNT's parenthetical no longer says the oracle has no run, and the rest of D-TAUNT is not edited.
  - D-BRAVEST no longer carries an open clause on the online reveal or says D-BOTTOM's "later version" line stands; its open clauses on skill slots and the claim's re-arm are unchanged.
  - D-NPC, D-FLOOR, D-LORE, and D-GEN are cited as unchanged and their text is not edited.
  - No `confirmed by the operator` line is written by an agent.

## References

- `oracle/isekai_oracle/floors/service.py:43` — `seed_for_world`, the fixed seed that makes every connected run walk the same floors.
- `oracle/isekai_oracle/floors/service.py:62` — `generate_floor`, keyed on `(world, floor)`, the row A1 re-keys by rotation.
- `oracle/isekai_oracle/floors/service.py:306` — `apply_backfill`, the immutability rule a turn keeps by never editing a stored floor.
- `oracle/isekai_oracle/models/floor.py` — `FloorRecord` and its `(world, floor)` unique constraint.
- `oracle/isekai_oracle/floors/persona_source.py` — the recorded-only persona source A3 gives a live counterpart.
- `oracle/isekai_oracle/floors/personas.py:88` — `backfill_persona`, the replacement told who died; the kin in D-GROW is its sibling.
- `oracle/isekai_oracle/floors/rumors.py` — the two templates and the reserved `about: player` A2 mints.
- `oracle/isekai_oracle/invention/prompt.py:192` — `NPC_VOICE` and `build_backfill_prompt`, the shape the persona, floor-name, account, and rotation prompts follow.
- `oracle/isekai_oracle/motifs/summary.py` — the bounded, sorted window summary the record's rendering imitates.
- `oracle/isekai_oracle/services/backfill_service.py` — the job shape every new model-call kind rides.
- `oracle/isekai_oracle/models/model_call.py:74` — `ModelCallKind`, which gains `persona`, `floor_name`, `account`, and `rotation`.
- `oracle/isekai_oracle/models/actor_progress.py` — the per-actor depth the oracle keeps today, and all it keeps of a run.
- `oracle/isekai_oracle/models/actor_event_window.py` — the bounded event window; the reason no transcript exists to replay.
- `oracle/isekai_oracle/api/link.py:285` — `_dispatch`, where `hello` and `death` are handled and `run_ended` joins them.
- `oracle/isekai_oracle/skills/validator.py` — the grammar validator `rotation.json` gets a sibling of.
- `oracle/isekai_oracle/core/config.py:49` — `world_flavor`, which the record section follows and never replaces.
- `contract/schema/floor.json` — the floor document with a name on personas and the boss and none on the floor.
- `contract/schema/common.json` — `rumor_about`, whose `player` value is reserved for this.
- `game/run/run_state.gd:121` — `start_run`, which mints the fresh seed the offline mirror already turns on, and `:158`, `end_run`.
- `game/scenes/game_over_flow.gd:237` — the call to `end_run` that sends `run_ended`.
- `game/floors/floor_loader.gd:94` — `load_floor`, where the game fetches a floor and reads its rotation.
- `game/floors/local_floor_generator.gd` — the offline mirror B3 gives a memory.
- `game/ui/death_overlay.gd:64`, `game/ui/game_over_screen.gd:142`, `game/ui/build_screen.gd:39`, `game/ui/run_event_screen.gd:191` — the four `Floor %d` labels B2 names.
- `docs/lore/0001-the-one-truth.md` — floors named by what happened on them; the fourth line a shared world must not break.
- `docs/lore/0002-the-prompt-register.md` — the rules every new prompt here is checked against.
- `docs/lore/0003-the-account-from-above.md` — the account this RFC has the world rewrite, and the reserved ground it builds on.
- `docs/rfcs/0008-the-record-and-the-false-bottom.md` — D-RETURN's per-body record, which this RFC leaves as it is, and finding 4, *there is no run on the oracle*.
- Issue #240 — the lineage seam `add_standing` builds narrowly.
- `oracle/isekai_oracle/floors/personas.py:152` and `:68` — `persona:{floor}:{index}`, minted at generation and by backfill, the id that repeats across rotations (finding 12).
- `oracle/isekai_oracle/models/conversation_turn.py:55` — conversation turns indexed on `(world, actor, persona_id)`, the state a repeated persona id would carry across a turn.
- `oracle/isekai_oracle/domain/social.py:91` — `persona_id_from_actor`, prefix-only parsing, which is why a rotation segment breaks no reader.
- `oracle/isekai_oracle/floors/document.py:40` — the floor id, minted and never read back.
- `oracle/isekai_oracle/services/teaching_service.py:179` — the bravest's claim key on the event id, which keeps no rotation on purpose.
- `oracle/isekai_oracle/core/config.py:43` — `world_id`, one world per oracle instance: the stair is the server.
- `game/run/run_bottom.gd:26` — `GO_BACK` and `GO_ON`, offered offline today; B4 removes `go_on` offline.
- `game/run/run_bottom.gd:36` — `auto_answer`, which answers `go_on` for scripted and `--skip-intro` bodies and answers `go_back` offline after B4.
- `game/tools/bot/full_run_bot.gd:589` — `_handle_bottom`, the bot's `go_on` answer B4 changes offline.
- `scripts/gameplay-test.sh:21` — CI's bot runs one floor, so no CI run reaches the offline cap.
- Issue #283 — the calm-credit bound that survives a reconnect; S2's run id unblocks keying it per run. Not in this RFC.
- Issue #210 — retention for `VitalCredit` rows; run rows need none (settle item 11).
- Issue #472 — `chain_effect.window_ms`; a contract change both sides round-trip, never sequenced alongside S1.
- Issue #483 (merged in #489) — settled D-BRAVEST (floor five only, once per body, a body ending at a nothing-left death) and left the open clause on the online reveal that C1 closes.

## Handoff Brief

**Authored:** 2026-10-05 at 6fe91da
**Exit:** 1 sprint block

### Decisions

- **D-1 — The online reveal lives here; the slot economy is RFC 0011's.** The offline cap and the full-version card are the other side of the line RFC 0010 draws: the remembering, endless stair is the online one. Skill slots, skill points, per-body progression, and the body ordinal go to RFC 0011. Rationale: the slot cap touches six grant paths and would hold this RFC hostage. Reverses at: never for this RFC.
- **D-2 — Offline ends at ten by D-RETURN's path.** Card, then `go_back` only; the run ends `returned`; no new end reason (settle item 10, B4). Rationale: the smallest change that makes the cap real, reusing RFC 0008's return. Reverses at: B4 plan review if the climb home proves unplayable offline.
- **D-3 — A stair is the oracle instance's one world.** The record and the rotation are the server's; per-body records refused (settle item 5). Reverses at: a party-system RFC.
- **D-4 — Persona ids carry the rotation from rotation one; floor and event ids do not.** Finding 12, settle item 8, S1 and A1. Reverses at: S1 plan review, only if a reader is found that parses past the `persona:` prefix.
- **D-5 — Run rows are kept with no retention rule.** Settle item 11. Reverses at: S2 plan review if the record's bound proves unbounded.

### Rejected approaches

- **Fold slots and the reveal into this RFC** — grows it toward eighteen tickets and rewords every grant path; RFC 0005 shows such drafts stall.
- **A third end reason, `cleared`** — a new end path in `game_over_flow.gd` and a contract value nobody offline sends.
- **A soft reveal (card only, offline stays endless)** — contradicts the operator's "procedurally generate the world, only if you're online".
- **A per-body record until RFC 0002** — floors are keyed by world, so other bodies would walk floors named by your run.
- **A rotation column on every persona-keyed table** — three or more migrations on populated tables for what an id segment does with none.
- **Every id carries the rotation** — re-pays the bravest each turn, reversing once per body.

### Evidence

- See `## References`; the findings are numbered 12 and 13 in *What the engine does today*.

### Do not re-adjudicate

- **Cut from scope:** going back up already pays no run XP (`run_state.gd:229`, keyed `floor:actor_id`, never cleared on refill), no second floor reward (`:187`), and no second firepit (`:624`); the operator's "sharp falloff on ascent" needs no ticket. Proficiency still credits on ascent, which is RFC 0011's question.
- **Deferred:** per-player XP, skill slots and their currency, the body ordinal for the bravest's re-arm → RFC 0011, next `/ideate` session. A party system with independent progression → a later RFC.
- **Deferred:** CLAUDE.md and README.md:8 say "no skill points"; RFC 0011 reconciles that, not this RFC.
- **Exit choice:** Exit 1, because the RFC already carries milestone, epic, and ticket structure in the cw format.

### Orchestrator brief

- **Drives:** `/sprint-buildout` on this RFC, then `/orchestrate-sprint` on the filed block.
- **Gates:** sprint-buildout's Approve/Abort; one ARCHITECTURE.md pull request open at a time (#483 merged in #489); #472 is never dispatched alongside S1; every PR touching ARCHITECTURE.md is the operator's to merge.
- **Terminal state:** thirteen tickets merged, C1 merged by the operator, and a playtest capture of the account screen, a named floor, and the offline card under `docs/playtests/`.

## Issues

Issues: Epics #522 (I), #523 (II), #524 (III), #525 (IV). Tickets S1 #526,
S2 #527, S3 #528, A1 #529, A2 #530, A3 #531, A4 #532, A5 #533, B1 #534, B2 #535,
B3 #536, B4 #537, C1 #538. Pulled in: #283 (a sibling of S2, not in any
ticket's scope). Milestone: https://github.com/mattwwarren/isekai/milestone/8
