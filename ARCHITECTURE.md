# Architecture

This document restates the `## Resolved decisions` from
[RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md) as standing principles,
grouped by concern, for use in plan review. It mints no new decisions — every
principle below traces to a `D-*` id already approved in RFC 0001. A gap found
here belongs in a new RFC, not invented in this file.

## Process split

### D-SPLIT — Godot simulates, Python thinks
Godot owns real-time state and emits events. The oracle owns motif detection,
invention, validation, balance, floor generation, personas, and persistence.
Nothing that belongs to the oracle runs on the frame hot path.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-LINK — Raw WebSocket for Godot, SSE for browsers
Godot has no Socket.IO client, so the oracle exposes one raw WebSocket
endpoint for the game. Browsers are served by server-sent events
(`GET /worlds/{world}/actors/{actor}/stream`) rather than the Socket.IO server
this decision originally reserved for them, per the C5 pre-flight resolution:
the tree viewer's traffic is one-way, so no Socket.IO server is added.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-TEMPLATE — fastapi-template now, worker-template later
The oracle is generated from fastapi-template with Postgres in a local docker
container; model calls run as in-process async jobs backed by a job table so a
restart re-drives unfinished inventions. Promotion to worker-template (TaskIQ
over RabbitMQ) is a producer swap inside the oracle, triggered only when
inventions must survive load, floor generation needs separate scaling, or the
dedicated server lands — not before.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-FLOOR — Oracle generates one floor ahead
Floor documents are data: a seeded room graph, roster, NPC personas, and a
boss. In a connected run the oracle produces floor N+1 while the player is on
floor N, and Godot only instantiates the validated document. The local
mechanics playground has a deliberately bounded, deterministic mirror for
floor 3 onward so it remains playable without an oracle; that mirror is not an
online source of truth and is never used when `--oracle` is configured.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-NPC — NPCs run the player's engine
NPCs accrue proficiency and detect motifs on events within their perception
range like a player does, offering invented skills on a social success. A
killed NPC is backfilled by the oracle with a persona derived from the
provenance of what happened on that floor.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-PREDICT — The authority may approximate an oracle-owned algorithm, never own it
Where a decision must resolve inside one verb resolution — a skill trigger
matching the actor's recent events — the authority runs a stateless,
data-driven approximation of the oracle's algorithm from the same shipped
data the oracle reads (`contract/motifs/shipped.json`, exported from the
YAML source of truth and drift-tested). The approximation holds no
persistent score, no decay or dormancy math, and no invention, balance, or
credit authority; every durable consequence — credit, crossing, invention,
evolution — is the oracle's, computed from the same events replayed
through the link. Where the two disagree, the oracle is right and the
authority's effect is a prediction the next grant or decay corrects, the
same standing D-AUTH already gives client-side dodge prediction.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

## Authority

### D-AUTH — Server-authoritative from the first commit
All verb resolution, i-frames, HP damage, and will damage resolve on the
authority. Only movement and the player's own dodge start are
client-predicted. The prototype runs as a listen server; a dedicated
headless server is reserved behind a launch flag.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-MOVE — Momentum-based movement
Movement is velocity plus friction on `CharacterBody2D` from the first
commit, so that a slide verb can be added later without a movement rewrite.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

## Contract

### D-VERBS — Thirteen verbs
The fixed verb set is: dodge, strike, block, parry, sprint, jump, crouch,
sneak, observe, persuade, intimidate, deceive, soothe. Jump and crouch act on
a height layer in the top-down view. Sneak scales the perception radius of
enemies and NPCs.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-MOTIF — Motifs are data, from two sources
Shipped motifs live in YAML in the motif grammar. Model-mined motifs come
back from the model in that same grammar and compile through the identical
path. No motif is ever expressed as code.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

## Generation boundary

### D-GEN — Fully generative above a fixed verb set
The model invents skills and their effects, but never verbs — a verb is
animation plus simulation code, not something a skill document can add.
Effects are expressed only in the Effect grammar; anything outside that
grammar is a validation failure and is never applied.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-BUDGET — Scale, do not reject
Each motif earns a power budget from its difficulty. Effects that exceed the
budget are scaled down proportionally rather than rejected. Only schema and
clamp violations are rejected and logged; a budget overrun on its own never
is. One exception (A3, 2026-09-05): normalization is not linear for every
effect form, so scaling iterates toward the budget, and a skill whose effects
all sit at their clamp floors while still over budget is rejected with the
distinct code `budget_unreachable`.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-SIM — Two simulators with different jobs
The oracle's balance check is a seeded stat-level Monte Carlo over verb
parameters, not a spatial replay, and its job is to catch degenerate numbers.
The Godot headless full-run harness now separately walks the real room graph and
plays a bounded strong-arm descent to catch spatial reachability, collision,
combat, event, progression, stairs, and floor-loading regressions. It is a
mechanics integration gate, never a grant gate.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

## Testing

### D-TEST — Three test layers
Python is tested with pytest over the engine against recorded model fixtures.
Godot is tested with gdUnit4 headless on the official 4.7.2 binary, falling
back to GUT only if gdUnit4 lacks 4.7 support. The gameplay integration script
also runs the deterministic Godot player over generated floors. The contract
layer is tested by golden fixtures round-tripped by both sides in CI.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-LLM — One model, recorded in tests
Live mode targets LM Studio's OpenAI-compatible endpoint with qwen3.8-27b
pinned. No test is ever allowed to hit a live model — tests run only against
recorded prompt-response fixtures. Every live call is logged together with
the event window that caused it, as provenance. NPC conversation uses the same
authority-owned client and audit path: the game submits only the latest line,
the Oracle resolves the canonical persona and bounded transcript, and the
completed turn stores both the answer and its model-call parent. The client
renders only the authority's result, so a peer cannot invent a reply or send a
conversation to an out-of-range body.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

## Game mechanics & economy

### D-SOCIAL — Social verbs are combat verbs
Persuade, intimidate, deceive, and soothe are aimed, cost stamina, and carry
range, telegraph, and cooldown like a strike, damaging will instead of HP.
Will reaching zero yields a break state — flee, yield, follow, or betray —
chosen by which verb broke it. Observe is cheap and reveals will,
disposition, and attention. A floor counts as clear when every hostile is
dead or non-hostile.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-CREDIT — Usage credit is logistic, difficulty-weighted, nonzero on failure
Credit for using a verb scales with context difficulty (target telegraph
tier, HP percent, enemies in range) on a logistic curve. A failed attempt
still credits a nonzero fraction. Proficiency feeds verb parameters through
base curves even before any generated skill exists.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-DEATH — Selective decay
Death computes a decay debt scaled by floor depth. The player chooses how to
distribute that debt across skills, or resets instead. Skills that fall below
a floor go dormant and re-earn proficiency faster than normal.
In the offline mechanics playground, where no oracle can own that debt, the
same fork is represented by spending an ember, sacrificing proficiency from one
LLM skill, or taking a per-run scar; the connected path keeps the oracle-owned
decay flow above. A positive connected debt with no available skill is terminal:
the authority ends the run and replicates a game-over state rather than opening
an unanswerable decision screen.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

## Project scope & identity

### D-NAME — isekai
The repo slug is `isekai`, the display name is 異世界, and the `cw` client is
named `isekai` with two lanes — oracle and game — so tickets on each side run
in parallel, with Sonnet as the worker model.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-SCOPE — Out of scope for v0.1.0
Excluded from this milestone: items and inventory beyond carried currency,
crafting, art, audio, save slots, player-declared skills, sliding, and shared
world between players. Rumor objects are persisted now because they are the
seam for a future shared world, but nothing travels between players yet.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).
