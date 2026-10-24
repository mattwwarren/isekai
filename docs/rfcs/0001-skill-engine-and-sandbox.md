# RFC 0001 — Skill engine and sandbox foundation

**Date:** 2026-09-04
**Status:** shipped — [v0.1.0](https://github.com/mattwwarren/isekai/milestone/1) closed; issues #1–#23 (epics #1–#4, tickets #5–#23)
**Project:** isekai (異世界)
**Milestone:** [v0.1.0](https://github.com/mattwwarren/isekai/milestone/1)
**Issues:** epics I #1, II #2, III #3, IV #4 · tickets S1 #5, S2 #6, A1 #7, A2 #8, A3 #9, B1 #10, B2 #11, A4 #12, A5 #13, A6 #14, A7 #15, B3 #16, B4 #17, C1 #18, C2 #19, C3 #20, C4 #21, C5 #22, C6 #23

## Summary

isekai is a top-down soulsborne descent where every skill a player has was
invented by an LLM from the way that player actually plays. There is no skill
point, no designed tree. The engine watches a server-authoritative event stream,
detects motifs in it, and when a motif is strong enough asks a model to name it,
flavor it, and express its effects in a bounded grammar the engine validates,
budgets, simulates, and then applies. Skills have their own proficiency, evolve
into children, and form a DAG that falls out of lineage. Death imposes a decay
debt the player chooses where to absorb.

Social verbs are combat verbs. Every actor has will next to HP; persuade,
intimidate, deceive, and soothe damage will the way strikes damage HP, with the
same stamina, range, telegraph, and cooldown structure. A floor is clear when
every hostile is dead or non-hostile, so the game is beatable without a single
strike and charisma trees emerge through the same machinery as dodge trees.

The system is two processes. Godot owns the real-time simulation and emits
events. A Python oracle owns everything that thinks: motif detection, invention,
validation, balance, floor generation, NPC personas, and world state. This RFC
covers the foundation: the shared contract, the oracle skill engine, the Godot
sandbox, and the first live loop where a player dodges a lot and a skill with a
model-given name appears. Shared world between players is RFC 0002.

## Motivation

Usage-based progression exists (Skyrim, Ultima Online, Elder Scrolls) but its
skill lists are authored, finite, and identical for every player. Point-based
trees (Diablo, Path of Exile) are deep but the depth is designed once and
explored by everyone. Nothing in either lineage produces a tree that is unique
to a player because it was derived from that player's behavior. Local models
capable of doing that derivation now run on a home LAN: LM Studio at
`<lm-studio-host>` serves qwen3.8-27b, and the operator has ComfyUI on the same box
for assets later.

The risk of a generative skill system is that it stops being a game: effects
that cannot be balanced, tested, or reproduced. The design answers that with a
fixed verb set, a data-driven effect grammar, a power budget that scales instead
of rejecting, a seeded Monte Carlo balance check, and recorded-LLM fixtures so
the entire pipeline runs deterministically in CI with no model present.

## Design

### Epic I — Contract

One JSON Schema is the source of truth for the four documents both processes
exchange: Event, Motif, Effect, Skill. Python holds Pydantic models generated
from it; Godot holds a GDScript loader that validates the same golden fixtures.
Every ticket on either side round-trips the fixtures, so drift between the
oracle's validator and the game's interpreter is a test failure, not a mystery.

The Event carries timestamp, actor id, verb, outcome, and a context snapshot:
HP percent, stamina percent, target kind, target will percent, distance,
enemies in range, milliseconds since last verb, the last three verbs, and the
ids of actors who observed the event within perception range. The
Motif is a predicate over a sliding event window in a small grammar with four
motif kinds: sequence, context, frequency, and social. The Effect is a target
path (verb parameter, resource, or attribute), an operator (add, multiply,
set), a value, an optional condition in the motif grammar, and a duration,
plus three compositional forms: chain, convert, and aura. The Skill is name,
flavor, lineage, trigger motif, effects, costs, decay class, provenance, and
proficiency.

### Epic II — Oracle skill engine

The oracle ingests events and credits verb proficiency on a logistic curve,
difficulty-weighted by context, with nonzero credit on failure. It compiles
motifs from shipped YAML into evaluators and tracks threshold crossings. When
a motif fires, the invention pipeline builds a prompt from the motif, the
player's skills, attribute profile, and world flavor, calls the model, parses
the skill document, validates schema and per-target clamps, scales effects to
the motif's power budget, runs a seeded stat-level Monte Carlo with and without
the skill, and grants it if the win-rate delta sits inside the band. Skills
accumulate proficiency by firing and evolve into children at thresholds. Death
computes a decay debt scaled by floor depth and applies it wherever the player
chose. The oracle also generates floor documents: seeded room graphs, enemy
rosters, NPC personas, and a boss, one floor ahead of the player. All of this
is testable with no Godot and no model running.

### Epic III — Game sandbox

A Godot 4.7 top-down arena. Squares and rectangles only. Momentum-based
movement on CharacterBody2D so sliding is a later verb rather than a rewrite.
Thirteen verbs: dodge, strike, block, parry, sprint, jump, crouch, sneak,
observe, persuade, intimidate, deceive, soothe. Stamina, i-frames, telegraph
bars, and will bars. Every actor has HP and will; there is no visual class
distinction between enemy and NPC because there is no mechanical one, only a
disposition number. Floors instantiate from oracle floor documents with a warp
checkpoint per floor. Death drops the body, warps to the checkpoint, and
presents the decay screen. The game is server-authoritative with client
prediction from the first commit, running as a listen server on the developer's
laptop with a `--server` flag reserved for a dedicated headless host.

### Epic IV — Live loop

The two processes meet over a raw WebSocket: events up, grants, backfills, and
floor documents down, with reconnect and local buffering so a dropped oracle
never stalls a fight. The oracle gains a live LM Studio mode with every prompt
and response logged with the event window that caused it. Two generative
extensions land here: model-mined motifs, where the oracle periodically asks
the model what the player keeps doing that has no name, and NPCs running the
same engine so they detect motifs in what they watch the player do, offer
invented skills on a social success, and get backfilled by persona when killed.
A browser tree viewer subscribes to the oracle's Socket.IO server and renders
the skill DAG live. The epic closes with a scripted end-to-end run: a bot dodges,
a named skill appears.

## Phasing

Wave 0 is the seams, blocking everything. Wave 1 splits into an oracle track
and a game track that share nothing but the contract. Wave 2 finishes each
engine independently. Wave 3 joins them.

- Wave 0: S1 scaffold, S2 contract
- Wave 1 oracle: A1 usage credit, A2 motif compiler, A3 validator and budget, A7 floor generator
- Wave 1 game: B1 arena and verbs, B2 will and social
- Wave 2 oracle: A4 balance sim, A5 invention pipeline, A6 proficiency and decay
- Wave 2 game: B3 floors and checkpoints, B4 death flow
- Wave 3 live loop: C1 WebSocket link, C2 live model mode, C3 model-mined motifs, C4 NPC engine, C5 tree viewer, C6 first loop demo

## Resolved decisions

- **D-GEN — Fully generative above a fixed verb set.** The model invents skills and their effects. It does not invent verbs, because a verb is animation plus simulation code. Effects are expressed only in the Effect grammar; anything outside it is a validation failure, never applied. One amendment, added 2026-09-15 during RFC 0004 S4: the model may also invent into the backlash grammar (`backlash.json`) — a bounded loss of control that may only shuffle the turn action panel, substitute one verb for another, or drift aim (D-BACKLASH) — and anything outside either grammar is still a validation failure, never applied.
- **D-SPLIT — Godot simulates, Python thinks.** Godot owns real-time state and emits events. The oracle owns motif detection, invention, validation, balance, floors, personas, and persistence. Nothing in the oracle is on the frame hot path.
- **D-PREDICT — The authority may approximate an oracle-owned algorithm for a real-time decision, never own it.** Where a decision must resolve inside one verb resolution (a skill trigger matching the actor's recent events), the authority runs a stateless, data-driven approximation of the oracle's algorithm from the same shipped data the oracle reads (`contract/motifs/shipped.json`, exported from the YAML source of truth and drift-tested). The approximation holds no persistent score, no decay or dormancy math, and no invention, balance, or credit authority; every durable consequence (credit, crossing, invention, evolution) is the oracle's, computed from the same events replayed through the link. Where the two disagree, the oracle is right and the authority's effect is a prediction that the next grant or decay corrects, the same standing D-AUTH gives client-side dodge prediction.
- **D-AUTH — Server-authoritative from the first commit.** All verb resolution, i-frames, damage, and will damage resolve on the authority. Movement and the player's own dodge start are client-predicted. Prototype runs as a listen server; a dedicated headless server is a launch flag.
- **D-LINK — Raw WebSocket for Godot, SSE for browsers.** Godot has no Socket.IO client. The oracle exposes one raw WebSocket endpoint for the game. Socket.IO for browsers is superseded for the tree viewer by SSE (`GET /worlds/{world}/actors/{actor}/stream`), per the C5 pre-flight resolution: the viewer's traffic is one-way, so no Socket.IO server is added.
- **D-TEMPLATE — fastapi-template now, worker-template later.** The oracle is generated from fastapi-template with Postgres in a local docker container. Model calls run as in-process async jobs backed by a job table so a restart re-drives unfinished inventions. Promotion to worker-template (TaskIQ over RabbitMQ) is a producer swap inside the oracle and happens when inventions must survive load, floor generation needs separate scaling, or the dedicated server lands.
- **D-VERBS — Thirteen verbs.** dodge, strike, block, parry, sprint, jump, crouch, sneak, observe, persuade, intimidate, deceive, soothe. Jump and crouch operate on a height layer in top-down. Sneak scales enemy and NPC perception radius.
- **D-SOCIAL — Social verbs are combat verbs.** Persuade, intimidate, deceive, soothe are aimed, cost mana, have range, telegraph, and cooldown, and damage will. One amendment, added 2026-09-15 during RFC 0004 S2: the pool these verbs spend was called stamina when this decision was written, and is called mana from that ticket on (D-MANA) — the rename reaches the contract's `resource.mana.max` target path and `costs.mana`, and mana carries no regen leg, because it is restored by meditating rather than by waiting. Will at zero yields a break state (flee, yield, follow, betray) chosen by which verb broke it. Observe is cheap and reveals will, disposition, and attention. Floor clear is every hostile dead or non-hostile.
- **D-CREDIT — Usage credit is logistic, difficulty-weighted, nonzero on failure.** Credit scales with context difficulty (target telegraph tier, HP percent, enemies in range). Failure credits a fraction. Proficiency feeds verb parameters through base curves before any generated skill exists.
- **D-MOTIF — Motifs are data, from two sources.** Shipped motifs live in YAML in the motif grammar. Model-mined motifs come back from the model in the same grammar and compile through the same path. No motif is code.
- **D-BUDGET — Scale, do not reject.** Each motif earns a power budget from its difficulty. Effects exceeding the budget are scaled down proportionally. Schema and clamp violations are rejected and logged; budget overruns are not. One exception, added 2026-09-05 during A3: normalization is not linear for every effect form, so scaling iterates toward the budget, and if every effect has reached its clamp floor and the total is still over budget the skill is rejected with the distinct code `budget_unreachable`.
- **D-SIM — Two simulators with different jobs.** The oracle's balance check is a seeded stat-level Monte Carlo over verb parameters, not a spatial replay. It catches degenerate numbers. A Godot headless bot harness catches feel and is a later ticket, not a gate.
- **D-LLM — One model, recorded in tests.** Live mode targets LM Studio's OpenAI-compatible endpoint with qwen3.8-27b pinned. Tests run against recorded prompt-response fixtures; no test hits a model. Every live call is logged with its causing event window as provenance.
- **D-DEATH — Selective decay.** Death computes a decay debt scaled by floor depth. The player distributes it across skills or resets. Skills below a floor go dormant and re-earn faster.
- **D-FLOOR — Oracle generates one floor ahead.** Floor documents are data: seeded room graph, roster, NPC personas, boss. The oracle produces floor N+1 while the player is on N. Godot instantiates; it never generates.
- **D-NPC — NPCs run the player's engine.** NPCs accrue proficiency, detect motifs on events within perception range, and offer invented skills on a social success. A killed NPC is backfilled by the oracle with a persona derived from provenance of what happened on that floor.
- **D-MOVE — Momentum-based movement.** Velocity plus friction on CharacterBody2D from the first commit so slide is a verb added later.
- **D-TEST — Three test layers.** Python: pytest over the engine with recorded model fixtures. Godot: gdUnit4 headless on the official 4.7.2 binary, GUT as fallback if gdUnit4 does not support 4.7. Contract: golden fixtures round-tripped by both sides in CI.
- **D-NAME — isekai.** Repo slug `isekai`, display name 異世界, cw client `isekai` with two lanes so oracle and game tickets run in parallel, worker model Sonnet.
- **D-SCOPE — Out of scope for v0.1.0.** Items and inventory beyond carried currency, crafting, art, audio, save slots, player-declared skills, sliding, shared world between players. Rumors are persisted as objects in this RFC because they are the seam for shared world, but nothing travels between players yet.

## Tickets

### S1 — Repo scaffold, CI, and cw client

- **Epic:** none
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** Nothing exists. The oracle is generated from fastapi-template via Copier with its answers file scoped under `oracle/`; the game is a Godot 4.7 project under `game/`; docs at root. CI must run both toolchains with no editor and no model.
- **Scope:** D-TEMPLATE, D-TEST, D-NAME, D-SPLIT
- **Acceptance:**
  - `oracle/` generated from fastapi-template with Copier answers committed; `uv run pytest`, `ruff check`, `mypy --strict` pass on the generated baseline against a Postgres container started by a checked-in script.
  - `game/project.godot` exists; `godot --headless --path game -s` runs a smoke script; gdlint and gdformat pass; gdUnit4 (or GUT per D-TEST) runs one passing test headless.
  - GitHub Actions workflow runs oracle and game gates on every PR using the official Godot 4.7.2 Linux binary.
  - `~/.config/cw/clients.yaml` has an `isekai` client with `oracle` and `game` lanes, worker model Sonnet.

### S2 — Contract schema v0 and golden fixtures

- **Epic:** I
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** S1
- **Context:** Event, Motif, Effect, and Skill are exchanged by both processes and interpreted independently. One JSON Schema under `contract/` is the source; Pydantic models in the oracle and a GDScript loader in the game both validate the same golden fixtures so drift fails CI.
- **Scope:** D-GEN, D-MOTIF, D-VERBS, D-SPLIT
- **Acceptance:**
  - `contract/schema/` holds JSON Schema for Event, Motif, Effect, Skill with the fields named in Epic I, including the Event observer list, and the thirteen verbs as an enum.
  - `contract/fixtures/` holds at least three golden documents per type, including one invalid document per type that must be rejected.
  - Oracle Pydantic models load every valid fixture and reject every invalid one under pytest.
  - GDScript loader loads every valid fixture and rejects every invalid one under the game test runner.
  - A CI job fails if either side's fixture results diverge from the schema.

### A1 — Event ingest and usage credit

- **Epic:** II
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S2
- **Context:** Events arrive in order per actor. Each credits verb proficiency on a logistic curve, difficulty-weighted by the event's context snapshot, with a nonzero fraction on failure. Proficiency maps to verb parameter modifiers through base curves so trained dodge is wider and cheaper before any skill exists.
- **Scope:** D-CREDIT
- **Acceptance:**
  - `oracle` exposes an ingest function accepting a list of Events and updating per-actor, per-verb proficiency in Postgres.
  - Credit is logistic in cumulative use, multiplied by a difficulty weight derived from context; unit tests pin the curve at five points and show diminishing returns.
  - Failure outcomes credit a configurable fraction, default 0.3, never zero.
  - Base curves map proficiency to verb parameter modifiers; a table-driven test shows dodge window, cost, and distance at proficiency 0, 25, 50, 75, 100.

### A2 — Motif compiler and threshold tracking

- **Epic:** II
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S2
- **Context:** A motif is a predicate over a sliding event window in the contract grammar. Shipped motifs live in YAML. The compiler turns each into an evaluator; a tracker counts hits with recency decay and reports threshold crossings that the invention pipeline consumes.
- **Scope:** D-MOTIF
- **Acceptance:**
  - Compiler accepts all four motif kinds (sequence, context, frequency, social) and rejects malformed motifs with a message naming the field.
  - At least eight shipped motifs in `oracle/isekai_oracle/motifs/*.yaml` covering dodge-then-strike, dodge under 25 percent HP, three dodges in two seconds, persuade after observe on the same target, and four more spanning the social verbs.
  - Tracker maintains per-actor hit counts with recency decay and emits a crossing exactly once per threshold; a replay test on a recorded event stream produces a deterministic crossing list.
  - Model-mined motifs pass through the same compiler with no special path (proven by a test that compiles a motif document rather than a YAML file).

### A3 — Effect validator, clamps, and power budget

- **Epic:** II
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S2
- **Context:** The model will emit anything. The validator is the boundary: schema, then per-target clamps, then a power budget derived from motif difficulty. Budget overruns scale proportionally; schema and clamp violations reject.
- **Scope:** D-BUDGET, D-GEN
- **Acceptance:**
  - Per-target clamp table exists for every verb parameter, resource, and attribute, with a test that every target path in the schema has a clamp.
  - Power normalization maps each effect to a scalar; a skill's total is compared to the motif budget and scaled proportionally when over; a test shows scaling preserves effect ratios.
  - Schema and clamp violations reject with structured errors logged with the skill document; budget overruns do not reject.
  - Compositional effects (chain, convert, aura) have their own normalization and clamps, each covered by a test.

### B1 — Arena, movement, verbs, telegraphs, authority

- **Epic:** III
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** The first playable thing. Squares on a board, momentum movement, all thirteen verbs with stamina, i-frames, telegraph bars, and a height layer for jump and crouch. Server-authoritative from this commit with client prediction for movement and the player's own dodge start, running as a listen server.
- **Scope:** D-AUTH, D-VERBS, D-MOVE
- **Acceptance:**
  - Controls: WASD move, shift sprint, space jump, ctrl dodge, C crouch, alt sneak, mouse strike and block, parry as block inside a tight window, radial menu on hold for social verbs.
  - Movement uses CharacterBody2D velocity with friction; a test shows a sprinting body keeps momentum for a configurable distance after input stops.
  - Every verb resolves on the multiplayer authority and emits a contract Event; dodge has i-frames whose window is a parameter; enemies telegraph before attacks.
  - Running with `--server` starts headless with no window; a second instance can connect over ENet on localhost and see the first player's square move.
  - Height layer: jump clears a low sweep, crouch ducks a high swing, each covered by a headless test.

### B2 — Will, disposition, social verbs, floor clear

- **Epic:** III
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** B1
- **Context:** Every actor has will beside HP and a disposition number. Social verbs are aimed like attacks and damage will; will at zero yields a break state chosen by the breaking verb. Observe reveals will, disposition, and attention. Floor clear is every hostile dead or non-hostile.
- **Scope:** D-SOCIAL
- **Acceptance:**
  - Every actor scene has HP, will, disposition; both bars render; no distinct enemy and NPC scenes exist.
  - Persuade, intimidate, deceive, soothe consume stamina, have range, telegraph, cooldown, and damage will; parameters are contract verb parameters.
  - Will at zero triggers a break state: intimidate tends to flee or extract, soothe to follow, deceive to betray, persuade to yield; a table-driven headless test covers each.
  - Observe is cheap with a short cooldown and reveals the target's will, disposition, and what it is watching.
  - Floor clear fires when every hostile is dead or non-hostile; a headless test clears a floor with zero strikes.

### A4 — Balance Monte Carlo

- **Epic:** II
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** A1, A3
- **Context:** A seeded stat-level simulation over verb parameters, not a spatial replay. Runs a configurable number of abstract fights with and without a candidate skill and reports the win-rate delta. It is the last gate before grant.
- **Scope:** D-SIM
- **Acceptance:**
  - Simulator is deterministic under a seed; the same seed and inputs produce identical results across runs.
  - One thousand fights complete in under two seconds on the developer laptop (Ryzen AI 9 HX 370).
  - Given a skill that sets dodge window to five seconds, the delta falls outside the band and the skill is refused with a reason.
  - Band is configurable per decay class; defaults are documented in the module.

### A5 — Invention pipeline with recorded model

- **Epic:** II
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** A2, A3, A4
- **Context:** On a motif crossing, build a prompt from the motif, the actor's existing skills, attribute profile, and world flavor; call the model through an OpenAI-compatible client; parse the skill document; validate, budget, simulate, grant. Runs as an in-process async job backed by a job table so restarts re-drive unfinished work. Tests use recorded fixtures only.
- **Scope:** D-LLM, D-TEMPLATE, D-GEN
- **Acceptance:**
  - Prompt builder produces a stable prompt from fixed inputs; a snapshot test pins it.
  - Model client has a recorded mode that replays fixtures keyed by prompt hash; no test performs network IO.
  - A job table records each invention with status; a test kills the pipeline mid-job and shows it resumes on restart.
  - A recorded fixture of a valid skill flows crossing to grant; a recorded fixture of a malformed skill is rejected and logged with the document.

### A6 — Skill proficiency, evolution, selective decay

- **Epic:** II
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** A5
- **Context:** Granted skills accumulate proficiency by firing and evolve into children at thresholds via a second invention call carrying lineage. Death computes a decay debt scaled by floor depth that the player distributes across skills or resets. Dormant skills re-earn faster.
- **Scope:** D-DEATH, D-GEN
- **Acceptance:**
  - Skill fire events credit skill proficiency; a threshold triggers an evolution invention whose result records the parent in lineage.
  - Lineage forms a DAG queryable per actor; a test builds a three-generation chain.
  - Decay debt is a function of floor depth; an apply function takes a distribution across skills or a reset flag and updates proficiency; the debt and distribution messages are added to `contract/`.
  - Skills below the dormancy floor are marked dormant and credit at a multiplier when re-used; a test shows faster recovery.

### A7 — Floor generator

- **Epic:** II
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S2
- **Context:** Floors are data. The oracle produces a seeded room graph, enemy roster with telegraph tiers scaling by depth, a handful of NPC personas, and a boss, one floor ahead of the player. Personas are generated by the model in live mode and recorded in tests.
- **Scope:** D-FLOOR, D-LLM
- **Acceptance:**
  - Floor document schema added to `contract/` with room graph, spawns, personas, boss, checkpoint, and seed.
  - Generation is deterministic under a seed for layout and roster; persona text comes from the model in live mode and fixtures in tests.
  - Depth scales telegraph speed and roster motif complexity per a documented curve.
  - Generating floor N+1 is triggered when the player enters floor N and is idempotent per floor and seed.

### B3 — Floors, descent, warp checkpoints

- **Epic:** III
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** B2, A7
- **Context:** Godot instantiates a floor document from the contract: rooms, corridors, spawns, a checkpoint, a boss. Descent moves to the next floor; warp returns to any visited checkpoint. Godot never generates.
- **Scope:** D-FLOOR
- **Acceptance:**
  - A floor scene builds from any valid floor fixture; a headless test instantiates all fixtures without error.
  - Descent from a cleared floor loads the next floor document; warp menu lists visited checkpoints.
  - Spawned actors carry the roster's telegraph tier and, for NPCs, the persona text.
  - Floor documents load from local files when no oracle is connected so the sandbox is playable offline.

### B4 — Death flow and decay screen

- **Epic:** III
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** B3, A6
- **Context:** Death drops the body with carried resources, warps to the last checkpoint, and presents the skill tree with the decay debt. The player drags debt onto skills or resets, then runs back. Killed NPCs stay dead on that floor.
- **Scope:** D-DEATH
- **Acceptance:**
  - Death spawns a body node holding carried currency at the death point; reaching it recovers; dying again replaces it.
  - Decay screen renders the actor's skill DAG with proficiency and accepts a distribution of debt or a reset; result is sent as a contract message.
  - Warp to last checkpoint restores floor state with killed NPCs absent.
  - A headless test scripts a death, a distribution, and a corpse recovery.

### C1 — WebSocket link with buffering

- **Epic:** IV
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** A1, B1, S2
- **Context:** Godot opens one raw WebSocket to the oracle. Events flow up; grants, backfills, floor documents, and decay results flow down. A dropped oracle must never stall a fight: events buffer locally and replay on reconnect; grants apply when they arrive.
- **Scope:** D-LINK, D-SPLIT
- **Acceptance:**
  - Oracle exposes a raw WebSocket endpoint accepting contract Events and sending contract messages; the template's Socket.IO server is untouched.
  - Godot client buffers events while disconnected and replays them in order on reconnect; a test drops the socket mid-fight and shows no events lost.
  - Grants arriving mid-fight apply on the authority and replicate to clients.
  - Round-trip latency of a single event is logged; a local run reports under 20 ms median.

### C2 — Live model mode with provenance logging

- **Epic:** IV
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** A5
- **Context:** The invention pipeline gains a live mode against LM Studio's OpenAI-compatible endpoint with qwen3.8-27b pinned. Every prompt and response is stored with the event window that caused it so any skill can be traced to the play that earned it.
- **Scope:** D-LLM
- **Acceptance:**
  - Live mode is selected by configuration with base URL and model name; recorded mode remains the test default.
  - Each live call persists prompt, response, model, latency, and the causing event window ids.
  - A record command captures a live exchange into a fixture usable by recorded mode.
  - Timeouts and malformed responses are logged and retried per a documented policy without blocking other jobs.

### C3 — Model-mined motifs

- **Epic:** IV
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** A2, C2
- **Context:** Periodically the oracle compresses an actor's recent play into a summary and asks the model what the actor keeps doing that has no named motif. The model answers in the motif grammar; results compile through A2 and start tracking.
- **Scope:** D-MOTIF, D-LLM
- **Acceptance:**
  - Summary builder produces a bounded text description of the last N events with verb frequencies, sequences, and context distributions.
  - Mined motifs are validated by the A2 compiler; invalid ones are logged and dropped.
  - Duplicate detection prevents a mined motif that matches a shipped or existing motif from being added twice.
  - A recorded fixture yields a new motif that later fires on a replayed stream.

### C4 — NPC engine, teaching, backfill

- **Epic:** IV
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** A6, B2, C1
- **Context:** NPCs run the same engine as the player. They accrue proficiency, detect motifs on events within perception range, and offer an invented skill on a social success. A killed NPC is backfilled by the oracle with a persona derived from floor provenance. Rumors are persisted objects NPCs hold about floors, actors, and the player, extracted by intimidate or persuade.
- **Scope:** D-NPC, D-SOCIAL
- **Acceptance:**
  - Events include an observer list; the oracle credits NPC proficiency and runs motif tracking on observed events.
  - A social break state of yield or follow triggers an NPC-taught skill offer using the invention pipeline with NPC provenance.
  - Killing an NPC schedules a backfill job; the replacement's persona references the death in its text and appears on the floor when the job completes.
  - Rumor objects exist in the contract and persist; a successful intimidate or persuade returns one.

### C5 — Tree viewer

- **Epic:** IV
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** A6, C1
- **Context:** A browser page generated from react-template subscribes to the oracle's Socket.IO server and renders an actor's skill DAG live: nodes with name, flavor, proficiency, lineage edges, and a feed of recent grants with provenance. This is the demo surface.
- **Scope:** D-LINK, D-TEST
- **Acceptance:**
  - `viewer/` generated from react-template with its Copier answers committed and its lint and test gates in CI.
  - The oracle emits Socket.IO events on grant, evolution, and decay.
  - The page renders the DAG for a selected actor and updates within one second of a grant during a local run.
  - Clicking a node shows provenance: motif, causing events, prompt, and response.

### C6 — First loop demo and end-to-end test

- **Epic:** IV
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** C1, C2, C3, C4, C5
- **Context:** Prove the premise: a bot dodges a lot, a skill with a model-given name appears. Scripted end to end with recorded fixtures in CI and a documented live run against LM Studio.
- **Scope:** D-GEN, D-TEST
- **Demo surface:** `scripts/demo.sh`, `scripts/loop-test.sh`,
  `oracle/isekai_oracle/demo/seed_floor.py`, and
  `oracle/isekai_oracle/tests/integration/test_demo_seed_floor.py` are part of
  the C6 loop surface alongside the game bot and oracle.
- **Acceptance:**
  - A headless Godot bot script drives dodge-heavy play against telegraphing enemies for a fixed duration and emits events to a running oracle.
  - In recorded mode the run ends with at least one granted skill whose trigger is a dodge motif; the test asserts its presence and provenance.
  - A `scripts/demo.sh` starts Postgres, the oracle in live mode, the game as listen server, and the viewer, and documents the expected outcome.
  - README at the repo root explains the premise, the controls, and how to run the demo.

## References

- `templates/fastapi-template/fastapi_template/realtime/server.py` — Socket.IO server the oracle inherits; the raw WebSocket endpoint sits beside it, not inside it (D-LINK)
- `templates/worker-template/worker_template/realtime/emitter.py` — write-only Redis emitter; the later promotion path for invention jobs (D-TEMPLATE)
- `templates/fastapi-template/QUICKSTART.md` — Postgres via `docker run`; the oracle's dev database flow
- `projects/claude-workspace/src/cw/sprint.py` — parser this RFC must satisfy; ticket fields are single-line
- `~/.local/bin/godot` — Godot 4.7.2 stable official binary used by CI and local runs

## Issues

Milestone [v0.1.0](https://github.com/mattwwarren/isekai/milestone/1) · epics #1 #2 #3 #4 · tickets #5–#23 (filed 2026-09-04 by `/sprint-buildout`)
