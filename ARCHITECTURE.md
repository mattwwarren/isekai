# Architecture

This document is the contract: the standing `D-*` decisions, one paragraph each,
grouped by concern, for use in plan review. A decision that is not here is not
yet the contract, whatever the code does.

A decision reaches this file one of two ways, and each entry names which.

- **From an RFC.** An RFC is for a design large enough to need a ticket block
  (`docs/rfcs/` is the `cw sprint` format). When one is approved, its
  `## Resolved decisions` are restated here in the same pass. Approved and
  restated below: [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md),
  [RFC 0003](docs/rfcs/0003-origin-and-the-first-loan.md),
  [RFC 0004](docs/rfcs/0004-the-curve-and-the-war.md),
  [RFC 0006](docs/rfcs/0006-the-bleed-the-calm-and-the-dead.md),
  [RFC 0007](docs/rfcs/0007-the-price-of-standing.md),
  [RFC 0008](docs/rfcs/0008-the-record-and-the-false-bottom.md),
  [RFC 0009](docs/rfcs/0009-the-clock.md),
  [RFC 0010](docs/rfcs/0010-the-turn-of-the-wheel.md),
  [RFC 0011](docs/rfcs/0011-what-the-dead-let-you-carry.md),
  [RFC 0012](docs/rfcs/0012-the-world-that-answers.md),
  [RFC 0020](docs/rfcs/0020-the-clash.md), and
  [RFC 0021](docs/rfcs/0021-the-point-pool.md).
- **Recorded directly.** A decision found during ticket hardening, implementation,
  or a playtest does not need an RFC written around it. It is recorded here with
  a `Recorded directly` line giving the date, the evidence (commit, ticket,
  playtest or evaluation report), and the operator's confirmation. D-BUDGET's A3
  exception and D-CADENCE's floor-numbering clarification were already made this
  way; the entries marked below make it the stated practice.

Either way, the gate is the operator's approval, not the document type. A `D-*`
id is added, reworded, or renamed only in a pull request that touches
`ARCHITECTURE.md`, with the operator's approval, and the operator merges it.
This repo has no branch protection, so nothing checks that mechanically; the
rule is therefore stated as conduct. An agent never merges a pull request that
touches this file, never commits to it on main, and never writes a `confirmed by
the operator` line unless the operator said so in the conversation or on the
pull request — the merge is the confirmation. An RFC's resolved decisions are not
edited in place without the matching change here.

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
Floor documents are data: a seeded room graph, roster, NPC personas, and, on
the boss floors D-CADENCE names, a boss. In a connected run the oracle produces floor N+1 while the player is on
floor N, and Godot only instantiates the validated document. The local
mechanics playground has a deliberately bounded, deterministic mirror for
floor 3 onward so it remains playable without an oracle; that mirror is not an
online source of truth and is never used when `--oracle` is configured.
A floor document's tree edges must be walkable: every corridor between rooms is
reachable on foot.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions);
the walkable-edges rule is from #831 (found by #459's plan, PR #851).
The boss-floor amendment is [RFC 0004](docs/rfcs/0004-the-curve-and-the-war.md#resolved-decisions)'s D-CADENCE.

### D-NPC — NPCs run the player's engine
NPCs accrue proficiency and detect motifs on events within their perception
range like a player does, offering invented skills on a social success. A
killed NPC is backfilled by the oracle with a persona derived from the
provenance of what happened on that floor.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-RUN — The oracle knows a run
A run is a row on the oracle keyed by the id the game mints at `start_run` from
its link epoch and run seed. `hello` names it, and `run_ended` closes it with a
reason (`death` or `returned`), the deepest floor, and the bodies. A run is
closed at most once, and a replayed `run_ended` changes nothing on the run or
the wheel. A `hello` that names a new run for a body whose earlier run is still
open does not close the earlier one: it records an `abandoned` candidate in the
transition audit, and that run stays open and keeps folding until its own
`run_ended` arrives. A run a dead game process left open therefore wedges
nothing, because a turn consults no other run (D-WHEEL). The run row holds the
record (D-MEMORY), folded at ingest and complete the moment the run closes; the
audit and the generation jobs that name a run do so for provenance, and hold no
record.
See [RFC 0010](docs/rfcs/0010-the-turn-of-the-wheel.md#resolved-decisions).
Recorded directly, 2026-10-06: abandonment shipped as a candidate only, in #527
(PR #558), where the RFC said a new `hello` closes the old run as abandoned.
The standing note on
[#538](https://github.com/mattwwarren/isekai/issues/538#issuecomment-6019856637)
carries the revisit trigger: once #503 and #499 settle player identity.

### D-WHEEL — The world turns when a run ends in a wipe
Closing a run with reason `death` raises the world's rotation ordinal by one and
turns its seed by keyed RNG of `(world seed, rotation)`. The oracle takes the
reason from the frame: the game sends `death` only when every body is dead and
none came back up, and `returned` when any did, so a run walked out of turns
nothing. A replayed close, an abandoned candidate, and a server reset turn
nothing either, and a management command turns or resets a world for testing.
A world is the oracle instance's one world, so a rotation is the server's; the
offline mirror keeps a small wheel of its own that only a death turns. From
rotation one on a persona's id carries its rotation
(`persona:r{rotation}:{floor}:{index}`), so nothing the oracle keys on a persona
crosses a turn; rotation zero's ids, the floor id, and event ids are unchanged.
No stored floor document is ever edited by a turn. The next rotation's floors
are generated on demand, one ahead (D-FLOOR unchanged), floor 0 right after the
turn commits (a failed build is logged and never fails the close), each
carrying its `rotation` and built from that rotation's seed and the record of
the run that turned it. A floor read that meets a turn in progress waits a
bounded time and then serves the previous rotation with a logged line (D-AUTH);
a turn commits in one transaction, so no reader meets one today and the bound is
a guard. Rotation zero has no record and is generated exactly as before the
wheel. Backfill (D-NPC) is unchanged and is the same principle applied within a
rotation.
See [RFC 0010](docs/rfcs/0010-the-turn-of-the-wheel.md#resolved-decisions).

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
New mutating RPC handlers in `any_peer` or `call_local` mode open with an
explicit authority guard; coincidentally empty client state is not a gate.
A screen blocking on a downstream round-trip states a maximum wait and a
fallback for every leg.

### D-JOIN — A peer may arrive late, drop, and come back
Every networked body — player, hostile, or NPC — is created through the
`MultiplayerSpawner`'s spawn function with a payload that builds the same scene
and initial state on every peer; a plain `add_child` on the authority is not a
replication request. A joining client can receive the standing roster before the
reliable floor-document RPC, so its first floor build keeps the bodies it
already holds instead of clearing them. What a joining body is owed (D-BODY) is
decided on the authority and sent in the run snapshot, never inferred from the
client's launch flags. Each wait has a stated bound, per D-AUTH: the client
connect and spawn waits time out, a dropped client pauses its arena, shows its
status, and reconnects with a capped backoff, and the authority retries an
oracle floor load five times a second apart on transport failures only — a
malformed or contract-invalid floor document still fails at once.
Recorded directly, 2026-09-20: `5468bc4`, `a3af9bb`, and
[the 2026-09-19 touch and network report](docs/playtests/2026-09-19-touch-network.md);
confirmed by the operator.
Recorded directly, 2026-12-31: the operator's decision of 2026-12-27
([#1322](https://github.com/mattwwarren/isekai/issues/1322#issuecomment-8127035218)),
shipped in PR #1327 (`6bbbd54c`). It narrows one case only, a client whose run a
dedicated host has ended: for that client's drop it replaces "shows its
status, and reconnects with a capped backoff" above. Once the host has put such a
player on Game Over, that player stays there until choosing to rejoin, and a
connection that drops from that screen leaves the screen up and is not
reconnected. Another player starting again neither admits them nor closes their
screen, and they do not block progress. After a full wipe the first player to
restart or join starts one new run on floor zero; a later rejoin is an ordinary
late join into the active run and resets nothing. A run that ends `returned` is
held the same way. A player who drops while their run is still going reconnects
as above, and leaving during a death beat does not undo the death (D-DEATH).
D-RUN's abandoned record is unchanged. The death-beat rule above holds on
every authority, listen servers and bot runs included; their restart is as
before.
Safety rule: a dedicated host with an oracle link starts the new run only after
the oracle has acknowledged the ended run's close (D-RUN, D-WHEEL), even if its
socket drops, and admits nobody until the new floor zero has loaded. A timeout
never authorizes admission to a stale floor: ruling PF-48ed47ec-2, in the same
comment, rejected a 5 s bypass. A dedicated host with no oracle link has no
close to wait for. A listen server's restart is unchanged: it waits at most 2
seconds (tuning) for the acknowledgement and then reloads anyway. On a
dedicated host the two ends differ. A joining client's wait for its body is
bounded: after `GameBootstrap.CLIENT_SPAWN_GIVE_UP_S` (20 seconds, tuning) it
drops the connection, reconnects after its backoff delay and, if the host still
cannot admit it, is held again. The dedicated host's wait for the
acknowledgement has no deadline.
Known open implementation defect, not a decision
([#1334](https://github.com/mattwwarren/isekai/issues/1334)): the host has no
bounded recovery of its own, and a close that was never enqueued can never be
acknowledged, so only a host restart clears it. D-AUTH and D-WALL stand, and
that ticket tracks bringing the host in line with them.
Evidence: PR #1327, whose `scripts/wipe-proof.sh` passed 10 of 10 on
`7fd300b0`.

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

### D-NOTICE — A hostile notices through the target's perception multiplier
This restates D-VERBS. A hostile's aggro radius toward a body is scaled by that
body's `perception_multiplier()`, which already folds sneak and crouch, so sneak
does what D-VERBS says it does. It mints no mechanic and reads no attribute;
attribute-scaled notice through the gap curve is a later ticket and not this
decision.
See [RFC 0012](docs/rfcs/0012-the-world-that-answers.md#resolved-decisions).

### D-MOTIF — Motifs are data, from two sources
Shipped motifs live in YAML in the motif grammar. Model-mined motifs come
back from the model in that same grammar and compile through the identical
path. No motif is ever expressed as code.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-CLASHFIELDS — The Event names a clash in flat fields
A strike's Event context carries three optional fields, never null: `met_by`
(`none`, `block`, `dodge` or `counter`) on every strike a reaction was drawn
for, `pressure` beside a `counter`, and `opening`, only ever `true` and beside a
`met_by` of `none`, when the blow spent an opening. A strike on a body that was
not drawn for and spent no opening carries none of them, and the reacting body's
own Event never does. They are populated only once the verb resolves, so they
are legal in a motif's `where` only (D-READ), and neither the mining model nor
the skill schema is shown them, so no mined motif can read a clash.
Reader-first: the oracle ships on every instance before a game build that sends
them, with no hello capability, and is not rolled back below them once an Event
carrying one is stored. No Effect target is added.
See [RFC 0020](docs/rfcs/0020-the-clash.md#resolved-decisions).
Carried as shipped, 2026-12-23 (#1228): PR #1261 and PR #1266. Whether the
mining model should see the fields is open (#1253).

## Generation boundary

### D-GEN — Fully generative above a fixed verb set
The model invents skills and their effects, but never verbs — a verb is
animation plus simulation code, not something a skill document can add.
Effects are expressed only in the Effect grammar, and it invents into the
backlash grammar the same way (D-BACKLASH); anything outside either
grammar is a validation failure and is never applied.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-SCHEMA — The model fills five fields, and the schema is derived
A skill request — invention, evolution, teaching, or a level-up offer — asks the
model for exactly `name`, `flavor`, `effects`, `costs`, and `decay_class`. Ids,
triggers, lineage, provenance, and proficiency belong to the pipeline and are
never model output. The response schema sent with the request is derived from
the contract models and the clamp table at call time, never written by hand, so
it cannot drift from what the validator accepts; it takes part in the prompt
hash, so a schema change re-keys the recorded fixtures. Constrained decoding
narrows what the model may say and replaces no check: the client re-validates
the reply against the schema it asked for, and the ordinary validator, D-BUDGET,
and the balance gate still run. A reply the client itself rejects — truncated,
empty, or failing the schema it asked for — is kept raw as provenance and ends
the call with no retry, because asking again at the same budget buys nothing.
Only a reply that passes the client and still cannot be parsed into a skill
document earns the one malformed retry round, and a validation or balance
refusal is never retried, except for the bravest's rite (D-BRAVEST). Skill and dialogue calls disable reasoning and cap
completion length (768 tokens for a skill).
Recorded directly, 2026-09-20: `a5b2fa0` and
[the 2026-09-19 skill schema evaluation](docs/evaluations/2026-09-19-skill-schema.md);
confirmed by the operator. A claim about generated output is reported against
[the evaluation rubric](docs/evaluations/README.md): schema-valid is not
engine-valid, engine-valid is not balanced, and balanced is not implemented or
reachable — usefulness and dialogue quality are judged separately again.
Reworded by [the 2026-10-05 completion-budget evaluation](docs/evaluations/2026-10-05-completion-budget.md) (#495):
the skill completion cap is 768 tokens (1.5 x 512), not 512, because a
five-kept-skills evolution prompt truncated at 512 in 1 of 9 in-scope calls and
its 1024-token re-run finished at 390 tokens.

### D-TYPE — One closed type vocabulary, four uses
A `damage_type` enum of six entries or fewer is a strike's or effect's tag, a
body's signed resistance, a terrain cell's type and a readable condition field.
An untyped strike or effect behaves exactly as before. The model-facing schema
is derived (D-SCHEMA), and the prompt hash moves only when the field is exposed
to the model. Nothing here is called magic and no fourteenth verb exists
(D-VERBS, D-TRUTH).
See [RFC 0012](docs/rfcs/0012-the-world-that-answers.md#resolved-decisions).

### D-READ — A condition reads a closed enum of typed fields
This changes the grammar D-GEN names. Each field has its own value type; the
any-JSON slot is removed and the response schema derives from the enum
(D-SCHEMA). The event-context fields known before a verb resolves are legal in
a Motif's `where` and an Effect's `when`; the fields populated only once the
verb resolves are legal in `where` only; world fields are legal in `when` only,
because the oracle replays events without world state (D-PREDICT). No condition
reads an attribute. An unknown field is a validation failure and is never
silently false.
See [RFC 0012](docs/rfcs/0012-the-world-that-answers.md#resolved-decisions).
Reworded by [RFC 0020](docs/rfcs/0020-the-clash.md#resolved-decisions) (#1228):
replaces "the two fields populated only once the verb resolves are legal in
`where` only"; the contract's `resolution_condition_field` list names them.

### D-BUDGET — Scale, do not reject
Each motif earns a power budget from its difficulty. Effects that exceed the
budget are scaled down proportionally rather than rejected. Only schema and
clamp violations are rejected and logged; a budget overrun on its own never
is. One exception (A3, 2026-09-05): normalization is not linear for every
effect form, so scaling iterates toward the budget, and a skill whose effects
all sit at their clamp floors while still over budget is rejected with the
distinct code `budget_unreachable`.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-NET — The gate nets signed effects and prices the unmodeled in full
Budget power is netted by a per-target good-direction table; a drawback pays for
power within its own skill and is never scaled toward neutral, and an overrun
scales the buff side (D-BUDGET unchanged in spirit: scale, do not reject). The
simulator evaluates the conditions it models and prices every condition it
cannot evaluate at full power, flagged `unmodeled` in the recorded verdict.
See [RFC 0012](docs/rfcs/0012-the-world-that-answers.md#resolved-decisions).

### D-SIM — Two simulators with different jobs
The oracle's balance check is a seeded stat-level Monte Carlo over verb
parameters, not a spatial replay, and its job is to catch degenerate numbers.
The Godot headless full-run harness now separately walks the real room graph and
plays a bounded strong-arm descent to catch spatial reachability, collision,
combat, event, progression, stairs, and floor-loading regressions. It is a
mechanics integration gate, never a grant gate.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-CLASHSIM — The balance simulator holds a twin of the clash
The oracle's balance check (D-SIM) draws the enemy's reaction to a strike with a
literal copy of the game's chances and draw order, reading the same contract
pairs and golden vectors: an opening is asked first, the enemy reacts at most
once between its own attacks, a dodge or counter takes no HP, a block takes its
column, and a dodge that avoids an attack opens the next two player decisions.
It is not the whole clash. A counter costs the simulated player nothing
(D-PRESSURE and D-LADDER have no twin), the enemy can always pay, a shocked
enemy still reacts (#1272), only a dodge opens, and a verdict's enemy names no
archetype and carries no attributes, so it reacts at the default base rates.
See [RFC 0020](docs/rfcs/0020-the-clash.md#resolved-decisions).
Carried as shipped, 2026-12-23 (#1228): PR #1270. Not carried: the clause that
"the gate stays in record mode (D-RECORDGATE), so no grant is refused on a blind
verdict". `ISEKAI_BALANCE_GATE` defaults to `enforce`, production refuses to
start on `record`, so these verdicts do refuse grants, and D-RECORDGATE is an
RFC 0013 proposal this file does not carry (#1271).

### D-BACKLASH — Losing control is a backlash the model invents
A backlash lasts a bounded number of the body's own turns, and may only
shuffle the turn action panel, substitute one chosen verb for another, or drift
aim. This extends D-GEN: the model may invent into the
backlash grammar as well as the Effect grammar, and anything outside either is
a validation failure. A canned set in the contract fixtures serves offline play
and every run until invented pools ship; after that the oracle invents a
per-player pool off the hot path, validates it, and sends it over refresh, and
the game picks from it with the seeded draw. No test hits a model.
See [RFC 0004](docs/rfcs/0004-the-curve-and-the-war.md#resolved-decisions).
Reworded by [RFC 0009](docs/rfcs/0009-the-clock.md#resolved-decisions) (#422):
a backlash counts the body's own turns only; the wall-clock fallback is removed.

### D-MEMORY — A turn reads a bounded record, never a transcript, and never a build
The record is counts and named facts folded at ingest and cut at a character
limit, rendered as one sorted, deterministic prompt section appended after
`world_flavor` (D-LORE: extends, never replaces).
It names Rites and personas; it carries no effect, proficiency, or skill
document, and it is never shown to the invention prompt, so a Rite is named for
what this body did and never for what the last one did. No raw event is
archived and a turn replays none. Rumors read it as templates at generation;
persona text, floor names, a conversation, the account, and the rotation grammar
read it through model calls, all but a conversation riding the backfill job's
shape. Tests answer every such call from recorded fixtures (D-LLM), and a stair
that never runs live serves the shipped account and no moves (D-ACCOUNT,
D-GROW). The offline mirror keeps a record of its own, smaller and never deeper
than floor ten, that feeds the same rumor templates and nothing else.
See [RFC 0010](docs/rfcs/0010-the-turn-of-the-wheel.md#resolved-decisions).

### D-GROW — The world grows only inside the rotation grammar
A turn may ask the model what the stair should grow, and the answer is
validated against `contract/schema/rotation.json` with the discipline D-GEN
gives effects: enumerated ops, clamped parameters, and a whole-reply refusal
for anything outside the grammar, so one refused move refuses every move, the
raw reply is kept as provenance, and nothing retries. A per-rotation budget on
moves, two today and tuning rather than contract, is a count and not D-BUDGET's
scaling: a reply over it is refused, never scaled down. Three ops ship,
`roster_mix`, which shifts a floor's hostile head-count within a clamp (this
head-count rule is for legacy generation; for ranked generation with the point
pool on, that same clamped shift instead scales the floor's point pool, rounded
half up, before encounter placement, so a particular seed's head-count need not
follow the shift's direction),
`add_standing`, one extra standing whose `lineage` must name a persona the
record shows killed on that floor, and `lean` (D-LEAN), which sets a later
floor's `ambient` and `resilience` inside clamps and counts against the same
per-rotation budget; every other candidate (extra rooms, a changed respawn
timer, a new floor event, a second stair, a named boss lineage, and any terrain,
overlay or cell stored in the record or on a floor) is listed as refused until
a later RFC adds to the list. Validated moves are
stored against the rotation and the generator applies them to each floor of it
as that floor is generated, so a move lands on floors generated after it does;
floor 0 is built right after the turn commits and in practice carries none, and
nothing is ever applied to a stored floor. The ask sits behind a setting,
`ISEKAI_ROTATION_MOVES`, that defaults off and works only in live mode; stored
moves apply either way. This extends D-GEN and D-BACKLASH and mints no verb,
and D-GEN is unchanged: this is a third grammar under it, not a widening.
See [RFC 0010](docs/rfcs/0010-the-turn-of-the-wheel.md#resolved-decisions).
Reworded by [RFC 0012](docs/rfcs/0012-the-world-that-answers.md#resolved-decisions)
(#708): replaces the sentence that named two ops and the refused list in
"(extra rooms, ... a named boss lineage)": a third op, `lean`, ships, and any
terrain, overlay or cell stored in the record or on a floor is added to the
refused list. Everything else is unchanged.
Reworded by [RFC 0021 A2](docs/rfcs/0021-the-point-pool.md#a2--oracle-world-moves-act-on-the-pool)
(#1300): replaces "`roster_mix`, which shifts a floor's hostile head-count
within a clamp": that rule now covers legacy generation, and ranked generation
with the point pool on is to scale the pool instead. Everything else is
unchanged.
Reworded by [RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions)
(#1292), shipped in PR #1305: replaces, as #1302 worded it, "for ranked
generation with the point pool on, that same clamped shift is instead to scale
the floor's point pool". The record above quotes what #1300 replaced.

### D-LEAN — Across rotations the world leans and nothing is carried
This rewords D-GROW's refused list. The record (D-MEMORY) names, per floor and
type, what the previous run shaped, as bounded counts. The rotation grammar
gains one op, `lean`, that sets a later floor's `ambient` and `resilience`
inside clamps; it shares the per-rotation move budget, sits behind
`ISEKAI_ROTATION_MOVES`, applies only to floors generated after it lands, and a
refused reply refuses the whole reply as D-GROW already has it. No terrain,
overlay or cell is ever stored in the record or on a floor.
See [RFC 0012](docs/rfcs/0012-the-world-that-answers.md#resolved-decisions).

## World and voice

### D-TRUTH — The one truth is the verb set
The Thirteen are the world's only law, are never extended, and are never
presented to a player as skills. Every in-world explanation of what a body can
do resolves to them. This restates D-VERBS and D-GEN in the world's voice and
mints no mechanic of its own.
See [RFC 0003](docs/rfcs/0003-origin-and-the-first-loan.md).

### D-CHORUS — The dead are the engine's diegesis
Events are what the dead can see; motifs are figures they notice; invention is
them naming one; provenance is the figure and the moments it came from; embers
are one of them paying a death for you. The model is never a designer outside
the world handing out powers. Teaching is the exception on that list: it is done
by a *standing* — anyone below still drawing breath — whose will breaks under a
social verb (C4), not by the dead. One exception (D-BRAVEST, 2026-09-28): a
bravest killed rather than talked down is taught in the Chorus's name, the
Chorus naming once more what it watched them do. Every clause names a system
that already exists.
See [RFC 0003](docs/rfcs/0003-origin-and-the-first-loan.md).
Recorded directly, 2026-09-28: the operator's decision, relayed on
[#392](https://github.com/mattwwarren/isekai/issues/392#issuecomment-5868370521)
and carried here by the carry-in note on
[#397](https://github.com/mattwwarren/isekai/issues/397#issuecomment-5868384236);
shipped in #392 (PR #441).

### D-ROTE — The antagonist is the designed tree
The Rote is one shape that wants to be the shape of everyone: this project's own
motivation section made into a villain, which is what makes it generatable.
Its account of a deep floor — no figures, one shape repeated in every body — is
how the Chorus describes such a floor, not a property the floor generator is
asserted to have. It is deliberately not called "the Pattern", because the
invention prompt already spends that word on the player's own motif.
See [RFC 0003](docs/rfcs/0003-origin-and-the-first-loan.md).

### D-LORE — Lore is imitable, never obeyable
`docs/lore/` is prose, is not a contract, and gates nothing. Prompts may quote
it; no prompt may turn a lore claim into a constraint the pipeline enforces, and
no lore document may reject a document. A model that wanders off register
produces a worse name, not a validation failure. `world_flavor` remains the base
setting text a model is conditioned on; lore extends it and never silently
replaces it.
See [RFC 0003](docs/rfcs/0003-origin-and-the-first-loan.md).

### D-CARD — The world speaks on the card; the game speaks on the screen
The opening is a silent-film intertitle: black ground, iris, serif type, a reel
flicker, no art and no audio (D-SCOPE). It states and never explains. Every
surface after it — the loan, the build panel, the decay screen — is visibly UI
and explains without stating. Keeping that line clean is what lets the card stay
two sentences long.
See [RFC 0003](docs/rfcs/0003-origin-and-the-first-loan.md).

### D-HUB — No hostiles before the first descent
The hub is safe: nothing hostile spawns before the first descent. This is
reversible at ticket hardening if the opening needs a tutorial fight, but the
First Loan already fills that slot.
See [RFC 0004](docs/rfcs/0004-the-curve-and-the-war.md#resolved-decisions).

### D-WAR — The war is one paragraph of lore
RFC 0003's lore document gains one paragraph and `world_flavor` gains one
sentence: a war between good and evil that nobody wins, the player as one more
entrant, and the dungeon naming what you do as the only way anyone has
mattered. It mints no new cosmology and, like all lore, gates nothing (D-LORE).
See [RFC 0004](docs/rfcs/0004-the-curve-and-the-war.md#resolved-decisions).

### D-SOURCE — The body is the source, and the Descent answers
A world-changing effect is a typed effect on one of the Thirteen, paid in mana
and rolled in the red like any verb (D-MANA, D-RED). The Chorus names the figure
and never acts (D-CHORUS unchanged). One lore paragraph says the Descent
remembers what was done on a floor; it mints no mechanic and gates nothing
(D-LORE).
See [RFC 0012](docs/rfcs/0012-the-world-that-answers.md#resolved-decisions).

### D-ACCOUNT — The account above is written by the world and shown on a screen
In live mode, each turn queues one account generation job. When its
preconditions pass, the job may invoke model-call attempts under the retry
policy to write one paragraph in the surface's voice from the record and the
previous paragraph, stored on the world row against its rotation; in recorded
mode, it serves the stored paragraph or, if absent, the shipped one without a
model call. `hello` always carries one: the stored paragraph, else the shipped
one, the same string the offline game holds; the write is a model call in live
mode only, so a stair that has never run live serves the shipped paragraph. The
game shows it in the hub on a screen in the plain register as something people
say, once per rotation to each body, per process today and not persisted. It is
never a card (D-CARD unchanged) and gates nothing (D-LORE unchanged), and a
paragraph wrong about the run is kept, as a Rite's name is: the record is the
truth and the text is what people say. It reads the record of the run that
turned the wheel, so a wipe by any party on the stair moves it, and a run that
walked out moves nothing. RFC 0008's per-body record (D-RETURN) is untouched,
and is what a body's own rumors read once it ships.
See [RFC 0010](docs/rfcs/0010-the-turn-of-the-wheel.md#resolved-decisions).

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
Open, 2026-09-20, awaiting the operator: the configured default is still
qwen3.8-27b, but three recorded invention fixtures are now
`google/gemma-4-12b-qat` captures and the 2026-09-19 Android playtest ran a
Gemma-backed oracle. Until this is settled, a plan treats the pin as standing
and a second model as an evaluation subject, not a supported target.

## Game mechanics & economy

### D-TURN — Combat pauses at the decision
The player-facing game is turn-based, and there is no supported real-time
player mode. The turn clock is D-CLOCK, not a layer over a real-time simulation
and not a second combat system: the verb controller still resolves every effect
and emits every Event, so the contract, the oracle, and D-CREDIT see the same
events. A fight begins when an opponent stands inside the widest targeted-verb
range of the asking actor. Each turn, hostiles in strike range show their tell
and wait; the player spends one decision — a panel verb or one 32px board step —
that decision resolves first, and the waiting attacks land after it, which is
what makes dodge, block, and parry an answer rather than a race. Hostile
movement never advances on the wall clock, in or out of a fight. Read the
real-time vocabulary elsewhere in this file through this entry: a telegraph tier
is still a tell, a block lasts one response, and dodge, parry, and strike keep
their existing resolution rules against the attack that lands after them. Not
settled, and not to be assumed by a plan: explicit target selection
(nearest-target for now). Cooldowns count the acting body's own turns
(D-COOLDOWN). Turn order with more than one player in a fight, once the clock's
other open item, is settled by D-ORDER.
Recorded directly, 2026-09-20: shipped in #196 and stated in the README;
RFC 0004 assumes it ("the game launches turn-based"); confirmed by the operator.
Reworded by [RFC 0009](docs/rfcs/0009-the-clock.md#resolved-decisions) (#422):
the turn clock is D-CLOCK rather than a layer over a real-time simulation, the
real-time carve-out is deleted, and D-COOLDOWN closes the cooldown item.

**Development room exception.** Only in the isolated, offline Commitment
Window room, the authority may accept one immutable chart per participant
for a shared fixed span. Charting freezes time without an idle timeout.
One integer clock resolves simultaneous phases together and carries unfinished
work across boundaries. It replaces the player-first queue and spawn-only
cadence (D-CLOCK, D-ORDER, D-SPEED) in this room. Capabilities and effort
may change motion durations. The player can aim at a person or a place.
Grouping and playback pace use only perceived participants (D-GROUP, D-PACE).
A labeled Practice mode may hold enemies still and omit incoming attacks
and D-CLASH draws.

Prepared responses and elapsed readiness replace beat-long defense and
turn cooldowns (D-WINDOW, D-COOLDOWN). A non-player body can draw at most
one paid reaction between its own completed ordinary actions (D-REACT).
Stumbles delay readiness, openings expire in ticks and Body refills
only for eligible elapsed ticks
(D-LADDER, D-OPENING, D-BODYFILL). An unaffordable physical attempt costs
time but cannot overdraw Body or fall back to mana. Strain stays local
(D-RED, D-EXHAUST). If the player goes down, play stops after resolving
that instant. Defeats grant no refunds or progression (D-DOWNED, D-POINTPAY).

Only a separate development playtest project may package the room. It cannot
join a run, connect to the oracle, send Events, write campaign state or enter
a release build. D-AUTH, D-INPUT, D-WALL, D-SPLIT and D-VERBS still apply.
Local action ordinals and ticks leave production fields, including
`actor_turn`, and D-TICKS unchanged. Ordinary launches retain all existing
turn rules. Production adoption requires separate review.
See [RFC 0022, development room exception](https://github.com/mattwwarren/isekai/blob/a43cd350cd4268b4f92117e002df05033ce5a32a/docs/rfcs/0022-the-commitment-window.md#resolved-decisions).

**Solo commitment ruleset.** A new solo run may explicitly opt into
[One Continuous Clock](docs/rfcs/0023-one-continuous-clock.md). Pin its
rules at creation. Existing runs, default launches and network games keep
the rules above, including D-ORDER protection. A run cannot switch rules or
admit a second player under the solo rules. The offline room stays separate.
The following overrides apply only to these opt-in runs.

The authority collects one private chart per eligible body for the same
fixed span. Planning freezes the world without a timeout. Exploration,
pursuit and combat use one integer timeline. Quick input submits a chart.
Unused time passes. A new observation may stop the next automatic chart,
never undo the current one. A person can be tracked only within perception,
reach and remaining adjustment. A place stays fixed. Resolve arrivals,
then compatible impacts from one snapshot, then consequences. Carry every
outstanding phase and recovery across boundaries. Neither player priority
nor presentation orders simultaneous impacts. Spawn speed applies once.
Capability and effort may change motion duration. Grouping and playback
expose only witnessed activity (D-CLOCK, D-ORDER, D-SPEED, D-GROUP, D-PACE).

Reach tests contact. An engagement persists through pursuit and unresolved
hostile work. Losing reach, turning a corner or crossing a room boundary
cannot rearm a strong blow, grant travel recovery or cancel commitment.
Account for eligible elapsed ticks once per body, retaining fractions.
Settling a fight preserves recovery debt. Existing costs, downing choices,
social outcomes, floor clear and rewards still apply (D-MANA, D-BODYFILL,
D-BIGBLOW, D-DOWNED, D-SOCIAL, D-POINTPAY).

Prepared responses reserve time and pay on execution. Readiness,
stumbles and openings use elapsed ticks. A drawn reaction remains
separate and limited to one between completed ordinary actions
(D-WINDOW, D-COOLDOWN, D-LADDER, D-OPENING, D-REACT). Count a body's
ordinary actions separately from windows and instants. Preserve the
meaning of stored turn counts, effects, chains and motif history
(D-TICKS, D-WALL). Give simultaneous Events a complete group and stable
authority order before applying any of them downstream. Replay and recovery
must preserve costs, effects and credit exactly once.

D-AUTH, D-INPUT, D-VERBS and D-SPLIT still apply. Ship compatible readers
before enabling writers. Require matching rules, recovery and replay
support for live records. This decision enables staged solo integration.
Changing the default or extending commitment to multiplayer requires
separate review.

### D-CLOCK — One seeded clock, owned by the authority, for the whole run
Its unit is a fixed integer tick. Every body has a `speed` and a `next_at`; a
body that acts is rescheduled at `next_at + BASE_INTERVAL_TICKS / speed`; the
body due soonest acts next, ties broken by a seeded order. A player decision
resolves first and every hostile action due before that player's next decision
lands after it, in clock order, as one beat. The clock runs in and out of a
fight; out of a fight each decision advances it by the deciding player's
interval. D-TURN's fight-start rule remains the barrier between the two.
D-ORDER is unchanged: this is the one queue it already requires, and players
are bodies with due times.

Every contract `Event` names its authority timestamp `t_ticks`, measured on this
clock. It is a timestamp for ordering, not wall time, and no motif window is
measured on it (D-WALL); legacy stored events may omit the optional `actor_turn`
because that decision index was not recorded when they were written. The field
names landed in #431 (PR #444).
See [RFC 0009](docs/rfcs/0009-the-clock.md#resolved-decisions).

### D-SPEED — Speed comes from the spawn, and is 1.0 unless the spawn supplies it
A body's `speed` is set where the body is created, and is 1.0 unless its spawn
supplies one. A floor's hostile spawn may carry an optional `speed` (RFC 0021
S1), already resolved: it is applied as written, and the spawn's `spends` never
raise it again. A spawn without it, as on every legacy floor, runs at 1.0; a
ranked spawn from the pool carries it, 1.0 plus 0.5 (tuning) for each `speed`
the body bought, at most twice (a bound validation imposes, D-SPEND). At
uniform speed the clock is one action per body per rotation, the equivalence
proven before anything was tuned. Deriving speed from the attribute gap is
D-TEMPO's, in RFC 0005, which is a draft and not the contract; until it is
carried here, a plan treats speed as spawn data.
See [RFC 0009](docs/rfcs/0009-the-clock.md#resolved-decisions).
Recorded directly, 2026-12-23:
[RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions)'s S1 put the
field on the contract (#1281). The game did not apply it when this was recorded
(B1, #1285), so every body still ran at 1.0. No clock rule changes. Evidence:
plan review for #1285 (#1299).
Carried as shipped, 2026-12-31 (#1292): PR #1294, PR #1298, PR #1310 and
PR #1315, so the game now applies the field. For ranked floors it replaces, as
the sentence stood before #1301, "A body's `speed` is set where the body is
created, and every body ships at 1.0; no contract document carries a speed field
yet."

### D-PACE — Time is paced relative to the fastest thing on the field
The beat between two player decisions plays at a pace normalised to the fastest
body present, and the turn strip reads in those terms. The clock's unit never
changes with who is present. Pacing is presentation: it never reschedules an
action, and the resolved event sequence is identical at any pace. D-MOVE is
unchanged: velocity and friction animate a step between decisions and never
decide when anything happens.
See [RFC 0009](docs/rfcs/0009-the-clock.md#resolved-decisions).

### D-GROUP — A horde acts as groups
Hostiles of one archetype in one speed band share one clock entry and act
together in the beat; the turn strip shows the next entries, groups as a count,
and no internal numbers. Grouping is scheduling and legibility, never a change
to resolution: each member in strike range prepares and resolves its own strike
in the beat, a member out of range acts as it would alone, and the strip's count
is the members that will strike this beat.
See [RFC 0009](docs/rfcs/0009-the-clock.md#resolved-decisions). The grouping
rule is recorded on #420, 2026-09-27 and 2026-09-28; see
[the playtest report](docs/playtests/2026-09-28-reading-a-horde.md).

### D-COOLDOWN — A cooldown counts the acting body's own turns
The contract unit is `cooldown_turns`, an integer, converted once from the
shipped `cooldown_ms` at 700 ms to the turn, rounded up (dodge 350 → 1, strike
420 → 1, persuade 1400 → 2); a nonzero delta converts to at least one turn in
its direction. This closes D-TURN's open item on how cooldowns count in turns.
D-SIM and D-LLM are unchanged: the balance model counts the same turns, and any
recorded prompt that renders the Effect target list re-records against the new
target names.
See [RFC 0009](docs/rfcs/0009-the-clock.md#resolved-decisions).

### D-WINDOW — Response windows are gone
`window_ms` is removed as a `VerbSpec` field and as an Effect target. A dodge,
block or parry answers the attacks that land after it in the same beat, as
D-TURN already has it, and a block converts every attack that lands before the
blocking body's own next decision into a parry. Stored skill effects that target
a window are removed by migration; a skill left with no effect is removed from
the ledger and kept in quarantine (`skill_migration_quarantine`), and each
removal is logged.
See [RFC 0009](docs/rfcs/0009-the-clock.md#resolved-decisions).

### D-WALL — No gameplay decision reads the wall clock
Cooldowns, breaks, stagger, backlash, floor refill and deadlines count clock
ticks or the body's own turns, and so do motif gaps and spans (below).
Presentation may read wall time and says so where it does. A wait on a
downstream round-trip is bounded on the wall clock, because the run clock does
not advance while a player waits on it; it keeps the maximum wait and per-leg
fallback D-AUTH requires, and says so where it reads the clock. A run is a pure
function of its seed, and the replay harness gates it in CI.

Motif sequence and social patterns use `max_gap_turns`, and frequency patterns
use `span_turns`. Both count the acting body's own `Event.actor_turn` decisions,
never elapsed wall-clock time or the position of an observed event in another
body's window. Events without a recorded `actor_turn` are unknown history and
do not participate in turn-based matching until live stamped events refill the
window. A motif carries no evaluation window. Each side derives it from the
pattern's own turn counts (a sequence or social pattern's gap times its steps
less one, a frequency pattern's span, a context pattern none) and trims a body's
events by that body's own turns. Nothing in a motif is measured in ticks.
See [RFC 0009](docs/rfcs/0009-the-clock.md#resolved-decisions); the motif rule
landed in #431 (PR #444) and #442 (PR #458).

A dead body is not an obstacle; its fade is presentation only. A corpse's
collision was tied to the render-clock fade and so depended on frame rate;
#459 (PR #851) moved it to the death edge. See #459 and #831.

### D-TICKS — Effect time is counted in turns
This restates D-WALL and D-COOLDOWN for effects. An effect's `duration` is
`"instant"`, `"while"` or `{"turns": n}`, n whole turns of the acting body's
own, 1 to 100. A chain effect's window is `window_turns`, a whole number of
turns, which the oracle clamps to 1 to 3 (tuning, not contract). Both count
turns only, never milliseconds. Stored millisecond values convert once, one way,
at `max(1, ceil(ms / 700))`, the rule D-COOLDOWN used. `shape.duration_ticks`
(D-OVERLAY) is on the run clock, in ticks, and stays separate.
See [RFC 0012](docs/rfcs/0012-the-world-that-answers.md#resolved-decisions).

### D-ORDER — The clock tracks every player in a fight
Turn order with more than one player in a fight is resolved on the authority,
in one queue, by the same rule that governs one: a second player is another
body with decisions, not a second clock. This closes one of D-TURN's three
stated open items and is a prerequisite for a living body answering another's
call-out (D-DOWNED, D-EMBER).
See [RFC 0006](docs/rfcs/0006-the-bleed-the-calm-and-the-dead.md#resolved-decisions).

An undecided front turn is bounded. The authority counts 30 s of its own physics
frames (read from the engine's physics tick, not from the OS clock, and not the
run clock, which does not move while a player waits) against the body at the
front of the queue. When the count runs out with no decision, that body is
protected: it leaves the queue without spending a turn, the tells prepared
against it are cancelled rather than landed, and while it is protected it takes
no damage, cannot be targeted and cannot be downed.

Protection ends on the first input from that player that acts in the world, and
on nothing else a player does: a verb, a board step, a pass, a call-out answer,
a validated conversation request, an accepted run-event answer, an answer to a
level-up pick or an oracle offer, or a whole step the authority sees the body
walk. For a body held for a level-up pick (below), none of these ends protection
except the answer that spends its last owed pick, and an oracle pick ends it
when the grant lands, not at the click; until then the body takes no
world-acting input but its pick, and a verb, a board step, a pass, a call-out
answer, a conversation request or a run-event answer from it is refused. For a
body held for a pick, an answer to a pick is an input once its owed picks are
all spent; any other protected body is released by its first answer, as today.
The authority never spends a pick on a player's behalf. The body
then joins the back of the queue at that moment, with a fresh bound; a body that
still owes a pick joins on the first frame it may act. The input that ends
protection is judged as it would be from a body that has just joined the back: a
verb or board step in a fight is refused until the body's turn comes, unless the
body is alone in the fight, and a body with no opponent in reach simply walks; a
conversation, a run-event answer or a pick is not a turn and goes ahead. A
protected body is not downed and not dead, counts as living for the party, and
is not counted as acted. A body whose level-up menu is open is held, not timed.
While another body shares the run (live, not returned, not leaving), it is
protected as above from the frame its menu opens until its last owed pick is
answered, and the bound does not run for it. The hold is keyed on a menu the
authority itself rendered, so it is not held for a screen the authority cannot
see. It is released when no other body shares the run, when the body no longer
owes a pick or is no longer up, or when the run is replaced. Alone, a body is
not held and nothing runs (D-TURN), so a solo player has no bound. A body
protected for being undecided that then owes a pick is not held for it, and its
inputs end its protection as above.
A body that idles repeatedly is not escalated. The turn strip shows
a count of absent bodies, and a protected body is drawn dimmed on every peer.
The flag also clears when the body leaves play (dead, downed, game over,
returned, or gone); that is a backstop for a state that cannot normally arise,
since a protected body cannot be downed or killed, and it does not queue the
body.

This counts physics frames, which D-WALL's "Cooldowns, breaks, stagger,
backlash, floor refill and deadlines count clock ticks or the body's own turns"
does not name; this entry states the unit rather than leaving it implied, and
the PR body names the tension so the operator can ask for a D-WALL hunk if
wanted. The idle bound is the only frame-counted bound on a player: a level-up
pick has no clock, wall or frame, and a presented menu is never replaced or
spent on the player's account. Only the wait for the model (D-WALL, D-AUTH) is
bounded: the listening wait, the grant wait, and the offer TTL of a request not
yet presented.
D-BOTTOM's 300 ticks is a remote screen's own counter and is not cited as one.

### D-ALIVE — The level-up wait stays a block and stops being silent
The owed-pick gate is unchanged, and the pick window on a presented menu is
outside this decision: D-ORDER governs it. The oracle reports an offer's state
(queued, thinking, validating) and its observed latency over the link; the game
shows the state in the plain register (D-CARD). The latency is presentation
only and no gameplay decision reads it; D-WALL keeps only its existing
wait-bound carve-out. The prefetch point is a fixed point in the XP bar, tuning
and not contract; RFC 0012's draft text derived the prefetch lead from the
latency, and this entry does not. The menu is the tracker's top three with no
top-up (`_select_candidates` stays a binary switch). The wait keeps its D-AUTH
bound and its canned fallback.
See [RFC 0012](docs/rfcs/0012-the-world-that-answers.md#resolved-decisions).

### D-INPUT — Every input surface feeds one resolver
Keyboard, the desktop action panel, and the touch surface submit the same
decisions to the same turn resolver and none of them carries rules of its own.
The touch surface is a four-way D-pad plus named action and social buttons:
holding a direction outside a fight holds the ordinary movement action, tapping
one inside a fight requests one board step directly rather than faking an input
edge a phone can press and release between physics ticks. A new surface is a new
way to ask, never a new thing that can be asked.
Recorded directly, 2026-09-20: `a3af9bb` and
[the 2026-09-19 touch and network report](docs/playtests/2026-09-19-touch-network.md);
confirmed by the operator.

### D-SOCIAL — Social verbs are combat verbs, on every body
Persuade, intimidate, deceive, and soothe are aimed, cost mana, and carry
range, telegraph, and cooldown like a strike, damaging will instead of HP.
Will reaching zero yields a break state — flee, yield, extract, follow, or
betray — chosen by which verb broke it; a will emptied by a downing's own
cost, which has no verb, breaks as D-RATCHET states. Observe is cheap and
reveals will, disposition, and attention. A floor counts as clear when every hostile is
dead or non-hostile. A player body's will breaks exactly as any body's does:
for the break's duration the authority drives the body through the break
state the verb chose, ignoring the player's own input until the break ends.
Before this, a player's break state was set but never acted out. How strong a
breaker must be to empty a default player's will is balance, not contract.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).
See [RFC 0007](docs/rfcs/0007-the-price-of-standing.md#resolved-decisions).

### D-CREDIT — Usage credit is logistic, difficulty-weighted, nonzero on failure
Credit for using a verb scales with context difficulty (target telegraph
tier, HP percent, enemies in range) on a logistic curve. A failed attempt
still credits a nonzero fraction. Proficiency feeds verb parameters through
base curves even before any generated skill exists.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-CLASH — A strike on a driven body is met by a drawn reaction
When a strike passes its gate, is not stopped by i-frames or height, and reaches
any body but a player's, the authority draws that body's reaction (none, block,
dodge or counter) before its guard is read, from a stream seeded by the run seed
and the striker's event sequence, salted with the target (D-WALL: a run stays a
pure function of its seed). A player body is never drawn for, even while the
authority drives it through a break (D-SOCIAL); it answers by decision, and
D-TURN, D-WINDOW and D-INPUT are unchanged for it. Only a strike is clashed: not
a social verb, a hazard or a shape.
See [RFC 0020](docs/rfcs/0020-the-clash.md#resolved-decisions).
Carried as shipped, 2026-12-23 (#1228): PR #1232 and PR #1237.

### D-ODDS — A reaction's chance is a base rate times twice the gap curve
Twice the gap (D-GAP) is exactly 1.0 at equal attributes, so a base rate is the
chance between equals; each chance is held to a ceiling below 1.0, and `none`
takes what the three leave. The pairs, target first, are dodge `dex` against
`dex`, block `con` against `str` and counter `str` against `dex`, each read live
so a timed attribute modifier moves the odds. The pairs are a contract table of
their own with golden vectors both runtimes read, not rows of the damage
opposition table. Base rates are per archetype, with a default for a body with
no row, and they, the factor and the ceiling (0.9) are tuning held in both
runtimes (D-SPLIT). E1 retuned none of them. A rare or unique ordinary body's
row is its archetype's with the leading reaction times 2 and the other two
times 1; the flat fallback has no leader, so all three take 1 and it keeps the
default row (tuning). Every row still sums to at most 0.5, special bodies keep
their own rows, and the gap math, the ceiling and the parity of the two runtimes
are unchanged.
See [RFC 0020](docs/rfcs/0020-the-clash.md#resolved-decisions).
Carried as shipped, 2026-12-23 (#1228): PR #1232, PR #1261 and PR #1266;
[the E1 bot report](docs/playtests/2026-12-22-1224-clash-pace.md). The operator
playtest (2026-12-23, #1224, in the same report) asked for no change to any of
them.
Recorded directly, 2026-12-23: the rare and unique rows are
[RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions)'s proposal
D-RARE (not carried here; #1292), and had not shipped when recorded (B1,
#1285). Evidence: #1306.
Recorded directly, 2026-12-26: the operator's decision for the next playtest,
recorded on
[#1320](https://github.com/mattwwarren/isekai/issues/1320#issuecomment-8101853565).
It replaces "A rare or unique ordinary body's row is its archetype's with the
leading reaction times 4 and the other two times 2; the flat fallback has no
leader, so all three are doubled (starting values)." Evidence: the E1 paired
comparison of 2026-12-26 on the captured floor-zero opening
([#1291](https://github.com/mattwwarren/isekai/issues/1291#issuecomment-8099613518)).
Of 42 one-floor bot starts, 0 cleared with the previous values (50 HP, factors 4
and 2), 3 with a four-strike target (40 HP) and factors 2 and 1, and 28 with a
three-strike target (30 HP) and factors 2 and 1. It measures one fixed opening
under two bot policies, not a player win rate; the operator's retest is still
open (#1291).
Carried as shipped, 2026-12-31 (#1292): D-RARE, PR #1310 and PR #1321. The
operator's retest that the record of 2026-12-26 names as open is done: on
2026-12-31 the operator kept the merged values
([the E1 report](docs/playtests/2026-12-24-1291-point-pool.md)).

### D-REACT — A reaction is not a decision
It resolves on its own path, never through the verb resolver: it spends no turn,
changes no momentum, reads and sets no cooldown, fires no skill, pays no skill
mana, takes no stance and is not remapped by a backlash. A dodge stands for
`dodge`, a block for `block` and a counter for `parry`; the body pays that
verb's cost once as a flat body-pool charge (block's too, though a held block
drains at that rate) and emits that verb's Event from itself with no fired ids,
and the verb enters its recent-verb history. A reaction the body cannot pay for
is not drawn and its share falls to `none`; D-RED's roll past empty stays a rule
about decisions. A body reacts at most once between two turn actions it resolves
(D-TURN), so one that resolves none, or only other verbs, does not regain its
reaction. A staggered or stumbled body, a broken body (D-SOCIAL), a body under a
shock's delay (D-ELEMENT) and a body that has not noticed the striker (D-NOTICE)
do not react.
See [RFC 0020](docs/rfcs/0020-the-clash.md#resolved-decisions).
Carried as shipped, 2026-12-23 (#1228): PR #1237 and PR #1266.

### D-PRESSURE — A counter gathers pressure from every hostile in reach
Pressure is the sum of the gap of `str` against the striker's `con`, times a
weight, over the countering body and every other living hostile that has the
striker inside its own strike reach. The floor's boss weighs 5 and every other
unranked body, the bravest included, weighs 1 (starting values): each gap is
below 1.0, so unweighted, no lone boss could match the 1.5 that three husks
press between equals. A ranked ordinary body weighs its rank's points instead: a
grunt 1, a heavy 2, and a rare or a unique 3 (starting values), so at equal
attributes one rare can reach stumble alone. The countering body counts whatever
its disposition; a joining body must be hostile, but joins even if it could not
itself react. Joining is by reach at the moment of the strike and never by horde
group, so D-GROUP is unchanged. A joining body pays nothing and emits no Event.
See [RFC 0020](docs/rfcs/0020-the-clash.md#resolved-decisions).
Carried as shipped, 2026-12-23 (#1228): PR #1245.
Recorded directly, 2026-12-23: the ranked weights are
[RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions)'s proposal
D-POINTPRESS (not carried here; #1292), and had not shipped when recorded (B1,
#1285). Evidence: plan review for #1285 found them in conflict with this entry
(#1299).
Carried as shipped, 2026-12-31 (#1292): D-POINTPRESS, PR #1310, unchanged by E1.
For ranked floors it replaces, as the wording stood before #1301, "The floor's
boss weighs 5 and every other body, the bravest included, weighs 1 (starting
values)".

### D-LADDER — Pressure picks what a lost clash costs
Four rungs in rising order: turned (no cost), stumble (one action lost), chip (a
stumble and a little HP; no stumble if the chip empties it) and backlash (one
from the canned set, D-BACKLASH unchanged, with no HP or action lost). A stumble
is counted on the striker's own turns: every verb tried on its next turn is
refused, and a board step spends that turn. A driven body no turn clock commits
is staggered one action's worth of clock ticks instead. The rungs start at 1.2,
2.0 and 2.6 pressure and the chip is 4 HP, all tuning E1 did not change: between
equals one or two unranked ordinary bodies turn a blow, three stumble the
striker, four chip it and six draw a backlash, and a lone boss chips, needing a
lead of just over 2 in `str` over the striker's `con` to draw a backlash. Ranked
ordinary bodies count their points (D-PRESSURE) instead of their number: between
equals 3 points in reach stumble the striker, 4 chip it and 6 draw a backlash,
so one rare can reach stumble alone and one heavy cannot. A drawn counter uses
the ladder in place of the fixed parry stagger; a player's chosen parry keeps
that stagger on the attacker. A big blow is the one exception: the chosen
parry and its opening stand, but the one-action stumble the striker takes after
the blow resolves replaces the parry stagger, so the two never stack. An
ordinary parry is unchanged.
See [RFC 0020](docs/rfcs/0020-the-clash.md#resolved-decisions).
Carried as shipped, 2026-12-23 (#1228): PR #1245 and PR #1254;
[the E1 bot report](docs/playtests/2026-12-22-1224-clash-pace.md), which saw
turned and stumble only.
Recorded directly, 2026-12-23: the count by points is
[RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions)'s proposal
D-POINTPRESS (not carried here; #1292), and had not shipped when recorded (B1,
#1285). The thresholds do not move. Evidence: plan review for #1285 (#1299).
Recorded directly, 2026-12-23: the big-blow exception is
[RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions)'s proposal
D-BIGBLOW (not carried here; #1292), and had not shipped when recorded (B2,
#1287). Evidence: #1306.
Carried as shipped, 2026-12-31 (#1292): D-POINTPRESS (PR #1310) and D-BIGBLOW
(PR #1312). For ranked floors it replaces, as the sentence stood before #1301,
"between equals one or two ordinary bodies turn a blow, three stumble the
striker, four chip it and six draw a backlash, and a lone boss chips, needing a
lead of just over 2 in `str` over the striker's `con` to draw a backlash." and,
for a big blow only, as the entry stood before #1307 added its exception, "a
player's chosen parry keeps that stagger on the attacker."

### D-OPENING — A chosen answer that works leaves an opening
A player whose chosen dodge avoided a blow, or whose chosen block parried one,
holds an opening on that attacker for two of its own turns (starting value,
which E1 did not change). The next strike from that body to reach the attacker
is not drawn for and spends the opening, whether or not the attacker could have
reacted. A block that only softens a blow opens nothing. There is one opening
per attacker, refreshed and never stacked. It is authority-only state on the
body, as the verb streak is, read by the owning peer through the status feed,
cleared by a respawn after death, and it needs no skill.
See [RFC 0020](docs/rfcs/0020-the-clash.md#resolved-decisions).
Carried as shipped, 2026-12-23 (#1228): PR #1243. The E1 bot never dodged, and
the operator's playtest notes say nothing about openings, so nothing has
measured one in play (#1224).

### D-ELEMENT — The riders need no new mechanic to matter
The riders (RFC 0014's proposals) act on the clash through what it already
reads: a `chill` lowers `dex`, so the chilled body dodges less, and a `heat`
lowers `con`, so it blocks less. An enemy body whose action a `shock` delayed
does not react until the run clock reaches that delayed action; a strike's shock
on one already telegraphing in the current beat can lapse before the next
strike. A player or an NPC body takes no delay; the rule goes by the body, not
its disposition, so a soothed hostile is still delayed.
See [RFC 0020](docs/rfcs/0020-the-clash.md#resolved-decisions).
Carried as shipped, 2026-12-23 (#1228): PR #1237 and PR #1266.

### D-READOUT — The clash is named, never numbered
A drawn reaction is shown as one plain word on the body that drew it, and a
counter's rung as one on the striker, on every peer; a player's own chosen
dodge, block or parry gets no word. The status strip shows a held opening, and
observe names the reaction an observed enemy leans to, read off its archetype's
base rates and never the live odds, or nothing when the three are equal. No
odds, rates or pressure figures reach a screen.
See [RFC 0020](docs/rfcs/0020-the-clash.md#resolved-decisions).
Carried as shipped, 2026-12-23 (#1228): PR #1248 and
[the on-screen report](docs/playtests/2026-12-22-1222-clash-on-screen.md).

### D-BLEED — HP is the deepest currency, not a life bar
A body spends mana first, accumulates exhaustion when it spends past mana, and
spends HP when there is nothing else. This generalizes the rule the red
already applies at the bodily-harm checkpoint, where an unpayable mana deficit
is charged to health with the killer recorded as self. HP stays easy to
refill — D-HEAL and D-MEDITATE are unchanged — because what makes it costly is
that spending it is the last thing a body can do, not that it is hard to get
back.
See [RFC 0006](docs/rfcs/0006-the-bleed-the-calm-and-the-dead.md#resolved-decisions).

### D-SACRIFICE — A downed body pays with what it can give up
A downed panel option is paid with one sacrifice the body chooses when it
acts: its ceiling (`hp_max`, recovering at the next meditation per
D-MEDITATE), proficiency from one of its own skills, or a scar (a
permanent-for-the-run cut to the ceiling). The ceiling is always offered
while it can cover the option, and is the riskiest payment — a smaller
ceiling stands up closer to the next downing, which the ratchet (D-RATCHET)
makes harder to leave. A skill pays whatever proficiency it has left, so the
last payment may drain it to zero, and any skill above zero can pay. What
each source costs for each option is tuning; the event records which source
paid and how much. Embers are not a general sacrifice: D-EMBER is unchanged
and stays call-out only.
See [RFC 0007](docs/rfcs/0007-the-price-of-standing.md#resolved-decisions).

### D-DOWNED — Emptying HP downs a body; it does not kill it
A downed body is offered five answers: struggle, aggress, escape, call out,
and let go — a fifth answer beside the standing four. Each of the first four
is paid per D-SACRIFICE, so acting while downed spends whatever the body
chooses to give up, not only its ceiling as before; let go costs nothing and
is D-DEATH's door, not a payment. The panel shows each paid option's resolved
chance to the player; call out shows "ember" in its place, since answering a
call-out spends an ember (D-EMBER) rather than rolling. At least one answer is
always available, or the panel falls through to death with nothing kept, per
D-DEATH. Downed is its own state and is not a D-SOCIAL break.
See [RFC 0006](docs/rfcs/0006-the-bleed-the-calm-and-the-dead.md#resolved-decisions).
See [RFC 0007](docs/rfcs/0007-the-price-of-standing.md#resolved-decisions).

### D-DEATH — Death is what a downed body chooses, or can no longer pay
HP reaching zero enters the downed state (D-DOWNED) rather than ending the
run. A downed body dies when it lets go, when D-SACRIFICE can no longer
pay for any remaining option — the ceiling too small, no skill above zero,
no room for another scar — or when its will empties and D-RATCHET's roll
comes up death. Letting go names up to as many skills as the body has slots
(D-KEEP), not one, from those it holds, each at whatever proficiency it has,
zero included: a skill worn all the way down is still the body's to keep, even
though it could no longer pay with it. Each kept skill starts the body's next
run at the proficiency it held. A body that dies with nothing left keeps no
skill, and is reborn from its origin instead (D-LOAN); the body ends there too
(D-KEEP). Either way, everything else the body held — every other skill, all
run state — is lost. Vitals still decay at D-VITALS's unchanged half rate
through either door.

How far a death reaches depends on who else is standing. Solo, it ends the
run, and the next run starts from the top, holding the kept skills or only the
origin. In co-op, a death ends only the dying body's run: that player is
reborn and rejoins the party's current descent, and the shared descent ends
only when no living player remains — the same reach applies to the
nothing-left door, which used to end the run for every peer.

There is no decay debt, no distribution screen, and no offline rebirth fork:
the panel is where the price of death is chosen, in the moment that made it
matter, not after. The authority still never opens a decision screen with no
available answer.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).
See [RFC 0006](docs/rfcs/0006-the-bleed-the-calm-and-the-dead.md#resolved-decisions).
See [RFC 0007](docs/rfcs/0007-the-price-of-standing.md#resolved-decisions).
Reworded by [RFC 0011](docs/rfcs/0011-what-the-dead-let-you-carry.md#resolved-decisions)
(#550): replaces "Letting go names one skill from those it holds, at whatever
proficiency that skill has", "That skill starts the body's next run at the
proficiency it held" and, in the solo reach, "holding the kept skill or only
the origin": a let-go now names up to as many skills as the body has slots,
each kept at the proficiency it held. The nothing-left door now also ends the
body (D-KEEP). Everything else is unchanged.

### D-RATCHET — Each downing makes the next harder to leave
A run counts how many times each body has been downed. Struggle's success
chance falls with each downing in that count, down to a floor; when the
ratchet engages and how steeply it falls are tuning parameters, not contract.
The count survives meditation and clears when a new run starts. Because a
co-op death ends only the dying body's run (D-DEATH), that body's count clears
when it is reborn, while the rest of the party's counts continue.
See [RFC 0007](docs/rfcs/0007-the-price-of-standing.md#resolved-decisions).

The downing spiral also feeds the hijack: each downing costs will, rising
with the same downing count, on tuning parameters of its own. When a downed
body's will empties, a chance roll decides between death and hijack, its odds
tuning and shown on the panel beside the others. A death this way keeps
nothing and is reborn from its origin, with the same reach as D-DEATH's
nothing-left door. A hijack is a D-SOCIAL break that stands the body up:
with no verb to choose the state, it takes the follow state, walking with
whatever downed it (the state is tuning). It stands at a tuned HP, so no
body is left standing at zero once the break ends.
Recorded directly, 2026-09-24: the operator's answer to RFC 0007's open
Settle-on-review reading 6, on
[#325](https://github.com/mattwwarren/isekai/issues/325#issuecomment-5822119198),
and the follow state on
[#376](https://github.com/mattwwarren/isekai/issues/376#issuecomment-5824085545);
shipped in #376 (PR #380).

### D-KEEP — A body keeps through death as many skills as it has slots
A body starts with one slot. Once the body has bested floor five's bravest
(D-BRAVEST), its let-go panel may buy one more, paid in proficiency out of the
skills it is not keeping, at a price that rises per slot up to a soft maximum,
both tuning. A bought slot belongs to the body until the body ends, and later
deaths keep that many without paying again. No kept skill loses proficiency to
a purchase. A body ends at a death that keeps nothing, by any door (a let-go
naming none, the can't-pay fallthrough, or D-RATCHET's death roll), and its
slots end with it. Offline nothing owns proficiency, so a body keeps one. A bot
or scripted body never buys. Grants within a run are unchanged: nothing caps
what a body holds or what fires.

D-DOWNED, D-SACRIFICE, D-CREDIT, D-BODY, D-LOAN, D-RETURN, D-EMBER, D-SCOPE,
D-AUTH, and D-ASK are unchanged. Let go still costs nothing (D-DOWNED): a bare
let-go is free, and the slot purchase is an optional extra on it, paid only from
skills the death prunes anyway. Everything a body held beyond what it keeps is
still lost (D-DEATH). Proficiency is now also spent at death, on a slot, beside
the downed panel's sacrifices (D-SACRIFICE); D-CREDIT's credit is untouched.
The loan stays per body (D-BODY), and so do slots: a joining peer shows its own
body's, never another's. A return still prunes nothing (D-RETURN). Embers stay
call-out only (D-EMBER). Nothing here is an item (D-SCOPE). The let-go panel
reads only the slots state the body already holds and never waits on the oracle
(D-AUTH); a bot or scripted body is never offered a slot (D-ASK).
See [RFC 0011](docs/rfcs/0011-what-the-dead-let-you-carry.md#resolved-decisions).
Recorded directly, 2026-10-13: shipped in #545 (PR #572), #546 (PR #575), #547
(PR #568), #566 (PR #574) and #548 (PR #565). The price constants are named
placeholders in `skill_progress.py`, which
[the 2026-10-07 slot-price evaluation](docs/evaluations/2026-10-07-slot-price.md)
reports on (#549); the maximum is mirrored by the `kept_skills` schema's
`maxItems`, so raising it also changes the contract. A body is keyed on
`player:<peer_id>`, so a bought slot is only as durable as that id, until #499
and #503 settle player identity.

D-SAME — A drop is not a death. A reconnect is the same body in principle, by
D-KEEP's own wording that a body ends at a death that keeps nothing. The
identity mechanism stays with #499 and #503. All new state is keyed on the
existing actor id; there is no peer-keyed durability, and the overlay is floor
state, not body state. Until #499 lands a reconnect still loses stats and
skills, as it does today.
See [RFC 0012](docs/rfcs/0012-the-world-that-answers.md#resolved-decisions).
This note adds no clause to D-KEEP and rewords none of it.

### D-EMBER — An ember is what the dead spend to answer a call-out
D-CHORUS already defines an ember as one of the dead paying a death for you,
and the run already accrues them per floor clear and per miniboss. A call-out
with nobody living to answer it may be answered by the dead, at the cost of
one ember. This mints no new resource and changes no accrual.
See [RFC 0006](docs/rfcs/0006-the-bleed-the-calm-and-the-dead.md#resolved-decisions).

### D-LOAN — The origin is the one authored skill, authored to be replaced
Each player body is offered one leaning and one borrowed rite before its first
descent (D-BODY). The leaning
occupies the first level of an ordinary run upgrade and costs no upgrade point,
so the origin and every later level-up share one vocabulary. The rite is a whole
Skill document granted through the ordinary grant path at proficiency zero on a
shipped motif trigger, so it only fires when the player makes the lender's
figure and only reaches its authored strength once they have earned it. Nothing
else in the game grants an authored skill, and a player who outgrows the loan
never receives another authored one.
See [RFC 0003](docs/rfcs/0003-origin-and-the-first-loan.md).

### D-SEED — An authored starting skill is inside D-GEN and outside D-SCOPE
D-GEN bounds what a model may invent and how any skill must express itself; it
does not say the game may ship no skill document. The lent rite passes the same
grammar validation an oracle grant passes, so nothing outside the Effect grammar
is ever applied. D-SCOPE excludes *player-declared* skills; the player picks from
a shipped list and authors nothing. The loan is the only exception of its kind,
and widening it needs a new RFC.
See [RFC 0003](docs/rfcs/0003-origin-and-the-first-loan.md).

### D-ASK — Only a body with somebody to answer is asked
The listen host's local body gets the opening cards and the loan. A headless
`--server` has no local modal but arms a loan for each remote body that joins
it. A bot or a tool driver is never asked, and `--skip-intro` disables the offer
for local and remote bodies alike; a run with no loan is a legal run rather than
a broken one, and an unanswered modal never blocks a scripted body. A body whose
run has not begun is also not targetable, so a frozen body is never attacked by
something it has no legal answer to.
See [RFC 0003](docs/rfcs/0003-origin-and-the-first-loan.md), as amended by
ticket O4 on 2026-09-19 (`5468bc4`) from "only a launch" to "only a body".

### D-BODY — The loan is per body, not inherited
A joining peer receives an authority-owned pending bit in the run snapshot,
renders the same shipped offer without replaying the opening cards, and sends
its two-part answer through a `RunState` request/result RPC pair. The leaning
mutates the shared run-upgrade vocabulary; the borrowed rite is keyed to the
joining actor, so one player's starting skill never appears in another player's
ledger.
See [RFC 0003](docs/rfcs/0003-origin-and-the-first-loan.md), where ticket O4
asked for this decision to be recorded. First written there as `D-O4`; renamed
here and in the RFC because a decision id names a principle, not the ticket
that settled it.

### D-FODDER — Ordinary hostiles start weaker than the player
A floor document's spawn entry carries `hp_max` and `strike_power`. In legacy
generation, hostiles on floors zero to four ship at 10 HP, at or below one plain
player strike (12) at equal attributes, so one clean strike fells one and a
blocked strike does not; they stand three to a room, and the HP curve reaches
the player's starting 100 HP near floor ten and exceeds it after. In both kinds
of floor, hostiles on floors zero to four start at strike 9 on telegraph tier
zero, and the depth-based strike curve reaches the player's strike 12 near floor
ten and exceeds it after; a ranked body's bought spends modify its resolved
spawn values on top. On a ranked floor the body's rank and the floor's expected
strike set its HP, and the encounter's composition sets the head-count. The
player's own starting numbers do not change, and the oracle's curves and the
offline mirror move together (D-SPLIT). Floor numbers follow D-CADENCE.
See [RFC 0004](docs/rfcs/0004-the-curve-and-the-war.md#resolved-decisions).
Recorded directly, 2026-12-21:
[RFC 0020](docs/rfcs/0020-the-clash.md#resolved-decisions)'s D-ONEHIT, shipped
in PR #1242. It replaces "Hostiles on floors zero to four ship at 30 HP and
strike 9 on telegraph tier zero, and the curves reach the player's starting 100
HP and strike 12 near floor ten and exceed them after." E1 changed neither the
HP nor the head-count
([bot report](docs/playtests/2026-12-22-1224-clash-pace.md)), and the operator's
playtest (2026-12-23, #1224) asked for no change to either.
Recorded directly, 2026-12-23: the split between legacy and ranked floors is
[RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions)'s proposals
D-RANK, D-ENCOUNTER and D-SPEND (not carried here; #1292). The oracle writes
ranked floors behind `ISEKAI_FLOOR_POINTS`, default off (#1284); when recorded,
the game did not yet apply rank (B1, #1285) and the offline mirror did not
generate ranked floors (B3, #1289). Evidence: #1306.
Recorded directly, 2026-12-30: floor-wide ceilings on ranked head count for
newly generated point-pool floors, approved for review during the E1 playtest
([#1291](https://github.com/mattwwarren/isekai/issues/1291#issuecomment-8239534041),
#1330). This clarifies "On a ranked floor the body's rank and the floor's
expected strike set its HP, and the encounter's composition sets the
head-count." At zero-based depth d, at most d + 2 bodies on a floor are heavy,
rare or unique, and at most 1 + floor(d / 2) of those are rare or unique. Each
excess body becomes grunts of the same point cost, so the ceilings also set the
head-count. Stored floors keep their bodies (D-FLOOR). Evidence: in 126 paired
two-floor descents with no attribute points spent, capped rosters cleared both
floors 90 times against 39 (33 against 25 of 42 on the fresh layouts alone). The
comparison overweights two captured layouts, and the ceilings do not keep any
build from rolling.
Carried as shipped, 2026-12-31 (#1292): D-RANK, D-ENCOUNTER and D-SPEND below;
the game and the offline mirror both apply rank (PR #1310, PR #1315). For ranked
floors it replaces, as these sentences stood before #1307, "Hostiles on floors
zero to four ship at 10 HP, at or below one plain player strike (12) at equal
attributes, so one clean strike fells one and a blocked strike does not. They
stand three to a room, strike 9 on telegraph tier zero, and the curves reach the
player's starting 100 HP and strike 12 near floor ten and exceed them after."
Their strike and telegraph figures still hold on both kinds of floor, as the
entry says.
The record of 2026-12-30 above calls the ceilings approved for review. On
2026-12-31, after a live run to floor 10, the operator kept the merged floor
ceilings and the three-strike tuning of rare and unique bodies for milestone 19
([the E1 report](docs/playtests/2026-12-24-1291-point-pool.md), PR #1332).
The ceiling figures and the three-strike target are tuning; that depth caps a
floor's heavies, rares and uniques is contract (D-ENCOUNTER).

### D-CADENCE — Bosses every ten floors, minibosses on the fives
Boss entries and boss rooms exist only on floors divisible by ten, never on
floor zero, and miniboss events roll only on floors that are five modulo ten.
Every other floor's stairs open on an ordinary clear. The floor document's
`stairs_room` names where the stairs down stand: the boss room on a boss floor,
the chamber farthest from the entry elsewhere. Floors zero to four get two
extra rooms. This amends D-FLOOR: a floor document carries a boss only on a
boss floor. Floor numbers are the stored and displayed floor index, and floor
zero is the first combat floor; RFC 0004 records this as a clarification made
at B1 and A1 hardening (#181, #180, 2026-09-15) and confirmed by the operator.
See [RFC 0004](docs/rfcs/0004-the-curve-and-the-war.md#resolved-decisions).
Recorded directly, 2026-11-13, amending RFC 0004's D-CADENCE: a boss floor's
`spawns` holds no entry with `actor_kind` `hostile`, so the boss is the floor's
only hostile body. On a floor five modulo ten where a miniboss event rolls, no
`actor_kind` `hostile` spawn is placed in the room named by that event's
`room`, and, in legacy generation, every other chamber keeps its spawn; ranked
placement may leave a chamber empty; where none rolls, the floor is an ordinary
floor. Both rules bind the oracle's floor generation and the
offline mirror alike. Neutral and friendly spawns (`actor_kind` `neutral` or
`friendly`, such as a persona's body or the social event's firepit guide) are
unaffected. Evidence: operator direction during the v0.12.0 economy playtest
(#989), "boss-only on boss floors. I'm ok with fodder in miniboss floors, but
miniboss room should be unoccupied". Implementation: #1043.
Recorded directly, 2026-12-23: the empty chamber under ranked placement is
[RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions)'s proposal
D-FLOORPOINTS (not carried here; #1292). The oracle's ranked placement was
merged behind its setting, default off (#1284), and the offline mirror's had not
shipped when recorded (B3, #1289). Evidence: #1306.
Carried as shipped, 2026-12-31 (#1292): D-FLOORPOINTS, PR #1298 and PR #1315. For
ranked floors it replaces, as the sentence stood before #1307, "On a floor five
modulo ten where a miniboss event rolls, no `actor_kind` `hostile` spawn is
placed in the room named by that event's `room`, and every other chamber keeps
its spawn; where none rolls, the floor is an ordinary floor."

### D-BRAVEST — The miniboss on the fives is a named body with one figure, and besting it yields the figure
The floor document's miniboss, which D-CADENCE places on floors that are five
modulo ten, is the village's bravest: it is named from the shared pool, has the
archetype `the-bravest`, a `will_max`, and a seeded `motif_id` from the shipped
catalogue, and can be talked down (D-SOCIAL) as well as struck. One definition
of "bested" serves this reward and D-TAUNT's taunt: it dies, or a social verb
breaks its will into `yield` or `follow`; `flee`, `extract`, and `betray` best
nothing. Either way the body that bested it is taught an invented rite, never
an authored one, at proficiency zero on that motif's trigger. Talked down, the
bravest teaches in its own name; killed, the invention runs with a Chorus
teacher and the loan's `chorus:<name>` provenance, D-CHORUS's one exception to
"not by the dead". The bravest die as any hostile does, since hostiles have no
downed state, and the ember bonus is unchanged. D-CADENCE and D-LOAN are
unchanged: nothing but the origin grants an authored skill.
The reward is floor five's bravest only: the oracle pays it there and nowhere
else (`BRAVEST_FLOOR = 5`). Later fives still have a bravest (D-CADENCE) that is
named and can be bested, and D-TAUNT's rule that no deeper bravest triggers a
taunt is unchanged, but besting a deeper bravest teaches nothing. The reward is
paid once per body, keyed on the oracle's body ordinal (with the world and the
bravest), so a body that goes back up and re-bests floor five's bravest after its
rite was banked or granted, or while it is still being made, is paid nothing. A
rite is not guaranteed. A first reply that the validator or the balance gate
refuses earns exactly one further ask, which carries the refusal reason and is
judged by the same gate. A rite job that ends with no rite banked or granted
releases the claim in the transaction that writes its final status, so besting
the bravest again earns another attempt; the body keeps its slot-purchase unlock.
A job left unfinished releases nothing. A body ends at a death that keeps nothing (D-KEEP), after which the
player is reborn from its origin (D-LOAN) and the next body is paid once more.
A body that keeps any skill through a death, a full wipe of the party, or a
return (D-RETURN) is the same body and is not paid again. Besting floor five's
bravest also unlocks buying slots for that body (D-KEEP), in proficiency rather
than any new currency.
Recorded directly, 2026-12-22:
[#1255](https://github.com/mattwwarren/isekai/issues/1255). The evidence is that
ticket: in a live playtest of `37d0c87`, a `balance_harmful` refusal left a body
that had killed floor five's bravest with no rite and no way to earn one. It
makes the one exception to D-SCHEMA's "a validation or balance refusal is never
retried", and changes "paid once per body" so that a job that produced no rite
does not count as payment.
See [RFC 0008](docs/rfcs/0008-the-record-and-the-false-bottom.md#resolved-decisions).
Recorded directly, 2026-10-05: the operator's decision, relayed on
[#471](https://github.com/mattwwarren/isekai/issues/471#issuecomment-5986226943) and
[#471](https://github.com/mattwwarren/isekai/issues/471#issuecomment-5986277528),
and, for the definition of a body, on
[#483](https://github.com/mattwwarren/isekai/issues/483#issuecomment-5986634843),
and carried here by [#483](https://github.com/mattwwarren/isekai/issues/483);
evidence is `BRAVEST_FLOOR = 5` and the claim key in `teaching_service.py`. It
supersedes RFC 0008 A3's same-run limit ("A second best of the same bravest in
the same run enqueues nothing") and its reach to every five, which the See line
above still cites.
See [RFC 0011](docs/rfcs/0011-what-the-dead-let-you-carry.md#resolved-decisions).
Reworded by [RFC 0011](docs/rfcs/0011-what-the-dead-let-you-carry.md#resolved-decisions)
(#550): replaces "paid once per body ever (per world, body, and bravest)" and
"(D-DEATH's nothing-left door)": the reward is paid once per body, keyed on the
oracle's body ordinal, and a body ends at a death that keeps nothing, by any
door (D-KEEP). Deletes the Open paragraph, whose two remaining clauses (buying
skill slots with skill points, and the claim's re-arm not being built, "today's
code pays once per actor") D-KEEP and the ordinal close. RFC 0010 had closed
its third, the reveal.

### D-TAUNT — A boss floor's boss is a pure function of the seed, and the first boss taunts when floor five's bravest fall
A boss's name and archetype derive from `(seed, floor)` with the keyed RNG, so
the boss on floor ten is the same whether computed from floor five or read out
of floor ten's own document; asking a floor off D-CADENCE's boss cadence is an
error, not an absent value. The taunt fires once per body per run, on floor
five only, when that floor's bravest are bested by D-BRAVEST's one definition:
one model-written line in the persona register, served offline from a recorded
fixture, stored against the actor (D-RUN's run is not its key: the taunt
re-arms per body, on that body's `death` or `returned` frame, and `run_ended`
re-arms nothing), and shown once on a
card (D-CARD) that is skippable from its first frame, never as a rumor. No
deeper bravest triggers one. A scripted, `--skip-intro`, or bot body is never
shown the card. D-CADENCE is unchanged.
See [RFC 0008](docs/rfcs/0008-the-record-and-the-false-bottom.md#resolved-decisions).

### D-HEAL — Heal on kill is a floor field
`heal_on_kill` lives on the floor document: 1.0 through floor four, 0.5 from
floor five, and 0.25 on boss floors. `RunState.KILL_HEAL_FRACTION` is only the
offline default. A boss, a bravest and any unranked body pay as before,
including the division of defeat XP by three on floors zero to four. A ranked
body's defeat instead pays its rank's points (grunt 1, heavy 2, rare and unique
3) divided by three of the floor's full `heal_on_kill`, of its `pool_on_defeat`
refund shares and of the defeat XP, so a rare pays a whole one. Each of the
three is scaled through its own constant, so the heal can be lowered alone. A
ranked body's XP is not also divided by the floor-zero-to-four three.
See [RFC 0004](docs/rfcs/0004-the-curve-and-the-war.md#resolved-decisions).
Recorded directly, 2026-12-23: the ranked payout is
[RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions)'s proposal
D-POINTPAY (not carried here; #1292), and had not shipped when recorded (B1,
#1285). Evidence: plan review for #1285 (#1299).
Carried as shipped, 2026-12-31 (#1292): D-POINTPAY, PR #1310; the "not carried
here" of the record above is closed. For a ranked body it replaces the rule of
"`heal_on_kill` lives on the floor document: 1.0 through floor four, 0.5 from
floor five, and 0.25 on boss floors." as that sentence stood alone before #1301:
the field is unchanged, and such a body pays its points' share of it. The third
a point pays is tuning (D-POINTPAY).

### D-FLOORPOINTS — A floor spends a pool of points on its ordinary hostiles
A floor's ordinary hostiles are bought from a pool of `20 + 2 * floor` points
(tuning, unchanged by E1), scaled by the world's clamped `roster_mix` shift and
rounded half up before anything is placed (D-GROW). The oracle does this only
behind `ISEKAI_FLOOR_POINTS` (D-POINTWRITER); the offline generator always does
it, with no setting and no shift. The pool is spent one encounter a room, on
chambers only, until it is empty or the rooms are; what cannot be placed is
dropped and logged, never squeezed in. A miniboss event's room is left out
before anything is spent, so no point is lost to it and the bravest is outside
the pool. A chamber stands empty when the pool is spent before the rooms are
(D-CADENCE). A boss floor has no pool. A document whose floor spent a pool
states the points it placed as `point_total`, and validation refuses a total
that is not the sum of its ranked spawns (contract). The three bundled offline
floors are authored, and state 4, 10 and 5 points (tuning) rather than the
formula's figure. This takes up RFC 0005's proposed D-POOL and replaces it; the
player's attribute points are not the pool.
See [RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions).
Carried as shipped, 2026-12-31 (#1292): PR #1294, PR #1298, PR #1305 and
PR #1315.

### D-ENCOUNTER — An encounter is a group with an id, and a room is only where it stands
An encounter is the bodies that share one `encounter` id. Each draws one of
three mixes: grunts; heavies, with or without grunts; or one rare with one to
four grunts (tuning). A floor draws one bias that weighs one mix three times
(tuning) as much as each other one, so every mix stays possible. An encounter
holds at most 4 points on floors zero and one, 6 on floors two to four and 7
deeper (tuning). The first encounter placed is reserved, when there is a room
and it can hold 4 points (tuning): it draws heavies or a rare at that size or
more, and if its summed pressure against a neutral `con` is below the chip
threshold (D-LADDER), the `str` of its first largest body is raised by the least
that reaches it, with no further draw. Depth puts ceilings on the heavies, rares
and uniques of a newly generated floor: today at most `floor + 2` of the three
together, of which at most `1 + floor // 2` are rares or uniques (the figures
are tuning). That depth caps them, and that `encounter` and `rank` come together
(validation refuses one without the other), are contract. These are ceilings,
not targets. The reserved encounter's first such body is kept first, then other
rares and uniques, then heavies, each in placement and member order, and each
body over a ceiling becomes grunts of the same points in the same encounter.
Every draw has a keyed stream of its own (D-FLOOR); the two runtimes share the
tables, not the draws (D-SPLIT). Membership changes no aggro, turn or resolution
rule (D-GROUP and D-TURN unchanged).
See [RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions).
Carried as shipped, 2026-12-31 (#1292): PR #1298, PR #1315 and PR #1331. The
ceilings are not in the RFC's text; D-FODDER's records give their evidence and
the operator's decision to keep them.

### D-RANK — A rank is a number of clean strikes at any depth
A rank is a fixed number of clean strikes at any depth, and is worth points:
grunt 1, heavy 2, rare and unique 3. Both rules are contract, and validation
counts those points for `point_total` and `spends`. The strike counts are
tuning: today a grunt is built to fall to 1 clean strike, a heavy to 2, and a
rare or a unique to 3. `hp_max` is five sixths (tuning) of those strikes times
the floor's expected strike, rounded down for each body. The expected strike is
what an untrained player's plain strike deals to a body whose `con` is the
floor's attribute base, held at 100, rounded down: 12 on floors zero to four, so
10, 20 and 30 HP, falling with depth to 2 by floor 53; the base reaches 100 at
floor 54 and the figure falls no further. A strike count is a target, not a
guarantee. The margin lets a slightly low strike still count; a player whose
strikes fall below five sixths of the expected strike can leave bodies standing.
An untrained player's one strike leaves the toughest grunt standing on floors
30, 31 and 37 alone, of floors 0 to 100; and `guard` can add a strike. E1's
figures for `guard` count clean kills only, every strike a plain one from full
HP: in its one-floor bot starts on floors 3 to 9, all 124 clean kills of a heavy
without `guard` took two strikes, 26 of 93 with one took three, and all 23 with
two took three. 48 of the 376 heavies struck there were not felled, and the
counts say nothing of them. The world's answer can add a strike too (RFC 0013's
proposed D-ANSWER, not yet in this file): with `ISEKAI_SPAWN_ATTRIBUTES` on, the
oracle weighs a ranked floor's archetype draw by it and raises the answered
attribute, and any typed resistance, before the spends resolve. A grunt's `con`
bound holds then too, and the offline mirror has no answer. Telegraph tier and
the attribute base keep their depth curves.
See [RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions).
Carried as shipped, 2026-12-31 (#1292): PR #1304, PR #1298, PR #1310, PR #1315
and PR #1321;
[the E1 report](docs/playtests/2026-12-24-1291-point-pool.md). The RFC proposed
5 strikes for a rare; 3 shipped (#1320). E1's strike table was taken before that
change.

### D-SPEND — A body's points buy what it is good at
Each of a body's points buys one of four things, drawn evenly among those it may
still buy: `might` (`str` +8 and `strike_power` +3), `speed` (+0.5 on a speed of
1.0), `guard` (`con` +8) or `big_blow` (D-BIGBLOW). The closed list of four, no
more spends than the rank's points, `speed` at most twice, `big_blow` at most
once and attributes stopping at 100 are contract, bounds validation imposes; the
amounts, the even draw and the grunt margin below are tuning. The generator
resolves the spends once and writes the raised `attributes`, `strike_power` and
`speed` on the spawn, starting from a neutral block when the body has none. A
grunt's `con` never exceeds the floor's base by more than 8, however it was
raised. The game applies those values as written and reads `spends` only to arm
the big blow and to name the build, so nothing is applied twice. `speed` reaches
the clock through D-SPEED's field; D-CLOCK, D-PACE and D-GROUP are unchanged,
and D-TEMPO stays unbuilt.
See [RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions).
Carried as shipped, 2026-12-31 (#1292): PR #1294, PR #1298, PR #1310 and
PR #1315.

### D-RARE — A rare exaggerates its archetype's lean
A rare or unique ordinary body reacts with its archetype's row, the leading
reaction times 2 and the other two times 1; a row with no leader, the default,
is unchanged, and the boss and the bravest keep their own (D-ODDS). Observe
reads the lean off the unscaled row, so it names the reaction a rare
exaggerates. Each rare drawn has a 0.1 chance of being a unique, rolled before
D-ENCOUNTER's ceilings, so a rolled unique can become grunts and the share of
uniques on an emitted floor can be lower than the roll. A unique has a rare's
points, strikes and rates, and a name from the shared persona pool. Neither
teaches a skill or pays anything beyond its points. The factors of 2 and 1 and
the 0.1 chance are tuning; that a unique is worth a rare's points, and that only
a unique carries a `name`, are contract.
See [RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions).
Carried as shipped, 2026-12-31 (#1292): PR #1298, PR #1310, PR #1315 and
PR #1321. The RFC proposed factors of 4 and 2; 2 and 1 shipped (#1320).

### D-BIGBLOW — One strong strike a fight, then a stumble
A body that bought `big_blow` makes its second (tuning) swung strike of a fight
at double power (tuning), under a tell of its own, a purple diamond, and then
stumbles, losing one action, whether or not the blow hurt. One such blow a fight
and then a stumble is the rule, and validation lets a body buy `big_blow` at
most once. A strike counts once it is swung: it reached resolution, dodged and
parried strikes included, or the gate refused a prepared strike for range alone.
A strike that was cancelled, was refused for any other reason, or could not be
prepared again for a second action in a beat because the player had stepped out
of reach is not swung: it spends nothing, brings no stumble and leaves the blow
owed. The lost action is committed even with the target out of reach and is
still owed if the battle ends first; a social verb that leaves the body
non-hostile (a soothe, or a persuade that makes it yield) turns it into a
stagger on the run clock (D-LADDER). The blow is rearmed when the battle ends,
not when one player leaves a turn queue that others remain in. The stumble is
the clash stumble, in place of a parry's stagger, and a stumbling body does not
react (D-REACT). It is a fixed variant of `strike`, not a verb and not a skill,
so D-VERBS, D-GEN and the rule on which bodies hold skills are unchanged, and
dodge, block and parry answer it as any strike (D-TURN).
See [RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions).
Carried as shipped, 2026-12-31 (#1292): PR #1312. The case of a speed-2 body
whose told blow is cancelled by stepping away was not observed in E1.

### D-POINTPRESS — A body presses by its points
D-PRESSURE's weight for a ranked ordinary body is its rank's points: 1, 2 or 3
(D-RANK). That a body presses by its points is contract. The boss's 5, the 1 of
a body with no rank and D-LADDER's thresholds are tuning; this decision moves
none of them, so at equal attributes 3 points in reach stumble a striker, 4 chip
it and 6 draw a backlash. Who joins is still decided by strike reach, not by
encounter.
See [RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions).
Carried as shipped, 2026-12-31 (#1292): PR #1310.

### D-POINTPAY — A defeat pays by points
Pay follows points, and that is contract; the share a point pays is tuning. Each
point of a ranked body pays a third of the floor's `heal_on_kill`, of its
`pool_on_defeat` shares for body and mana, and of the defeat XP, so a rare or
unique pays a whole one; the XP is rounded. The three thirds are separate
constants. A boss, a bravest and any body with no rank pay the whole heal and
refund as before, their XP still divided by three (tuning) on floors zero to
four. This narrows D-HEAL, and, for ranked bodies, RFC 0015's proposed
D-DEFEATPAY, "A defeat refunds both pools by the floor's shares; a level-up
refunds nothing.", which is not yet in this file.
See [RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions).
Carried as shipped, 2026-12-31 (#1292): PR #1310.

### D-POINTMETER — The cost of acting is measured, never gated
The full-run bot reports, for each completed fight, HP lost, HP healed by
defeats, the part of that heal wasted at full HP, body spent and refunded, and
downings. Where it observed them, it also reports the encounters' points, ranks,
spends, ids and builds, and, for counters on the player's own strikes only, each
counter and the peak pressure. A zero cost or rung count is a measured zero; an
encounter or counter key with nothing observed is left out rather than zeroed; a
fight still open when a run stops is not reported. An opt-in policy
(`--bot-defend`) answers tells with dodge and block. No threshold on any figure
fails a run, as RFC 0016's proposed D-FIGHTPACE, not yet in this file, has it.
See [RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions).
Carried as shipped, 2026-12-31 (#1292): PR #1296 and PR #1311.

### D-POINTWRITER — Every game applies the fields before anything writes them
A spawn's `encounter`, `rank`, `spends`, `speed` and `name`, and a floor's
`point_total`, travel on the floor document, and an older game or oracle refuses
a floor with a key it does not know. Accepting them is not enough: a game with
S1 alone would play a rare at a grunt's pressure and pay. The oracle writes them
only under `ISEKAI_FLOOR_POINTS`, default off; off, generation is byte-identical
to what it was. The order is S1 on every oracle, then B1, B2 and B4 on every
installed game, then the setting. A floor stored before the setting is on
carries no rank and plays as it did. Turning the setting off changes future
floors only: a stored ranked floor keeps its ranks, so rolling an oracle back
below S1, or a game below B2, is unsafe once one is stored. A host sends its
floor to joining peers and the offline generator always writes ranks, so every
peer needs B1, B2 and B4 before any host runs a build with B3.
See [RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions).
Carried as shipped, 2026-12-31 (#1292): PR #1294, PR #1298, PR #1310, PR #1312,
PR #1313 and PR #1315. The rollout ran in that order and the setting was turned
on on 2026-12-24
([#1292](https://github.com/mattwwarren/isekai/issues/1292#issuecomment-8049875110)).
The shipped default stays off.

### D-POINTLATER — What the point pool defers
None of these is built, and each is a later decision: a new home for healing (a
floor function, a cooldown item, which D-SCOPE excludes today, or magic); an
advantage table; rares that hold or teach a skill (#870); lineage between bodies
(#240); an encounter that aggroes as one (#406); more pressure from a bravest;
and stating the floor below's points at the stairs (RFC 0005's proposed
D-GATE). The RFC put each outside its own scope. E1 moved none of them: it found
no evidence for or against an advantage table and did not settle whether kill
healing alone keeps a player up.
See [RFC 0021](docs/rfcs/0021-the-point-pool.md#resolved-decisions).
Carried as deferred, 2026-12-31 (#1292).

### D-CALM — Calm is a fourth vital and sets how deep a meditation reaches
Calm takes D-VITALS's existing shape: credited from the `meditate` event the
game already emits, mapped by an oracle-owned base curve, and delivered in the
refresh frame's `vitals` object. It governs how much exhaustion a meditation
clears and nothing else. There is no duration, no channel, and no timer: a
body cannot meditate longer, only deeper, and only by having meditated before.
See [RFC 0006](docs/rfcs/0006-the-bleed-the-calm-and-the-dead.md#resolved-decisions).

### D-VITALS — Vitals are four
Vitality credits damage taken and survived, resolve credits will damage dealt
and taken, and dexterity is already derived from use. Oracle-owned base curves
map them to `hp_max`, `will_max`, and `mana_max` bonuses that travel in the
refresh frame's `vitals` object, and they decay at half the skill rate under
D-DEATH. Calm joins them as a fourth credited vital (D-CALM), travelling in
the same `vitals` object and decaying at the same half rate. The bars are the
display of the vitals; the build screen shows the attributes and is where a
player places the points D-PLACED awards.
See [RFC 0004](docs/rfcs/0004-the-curve-and-the-war.md#resolved-decisions).
See [RFC 0006](docs/rfcs/0006-the-bleed-the-calm-and-the-dead.md#resolved-decisions).
See [RFC 0017](docs/rfcs/0017-the-one-door.md#resolved-decisions).

### D-VERBMOD — Verb proficiency reaches the verb
The refresh frame's `verbs` object carries per-verb parameter modifiers the
oracle derives from proficiency, and the authority applies them to `VerbParams`
as a layer over the base spec; a cost modifier lowers a verb's mana cost. This
is the channel D-CREDIT described.
See [RFC 0004](docs/rfcs/0004-the-curve-and-the-war.md#resolved-decisions).

### D-MANA — Mana replaces stamina
Every actor, hostile or not, has a mana pool starting at `mana_max` 100. Verbs
cost mana only in combat. Completed out-of-combat actions restore it at 18 points
per second of run-clock time; battle actions do not. Stamina is removed from the
game, the contract, and the oracle: `stamina_pct` becomes
`mana_pct`, `resource.stamina.max` becomes `resource.mana.max` with no regen
target, and `costs.stamina` becomes `costs.mana`. D-SOCIAL's social verbs cost
mana.
See [RFC 0004](docs/rfcs/0004-the-curve-and-the-war.md#resolved-decisions).

### D-BODYFILL — The body pool refills slowly in a fight
In a fight, every actor's body pool refills toward full as the fight's turns
pass, players and hostiles alike, through the red. Fight time is counted from
the fighting players' own action intervals, so time another player spends
walking outside the fight does not count. The rate is lower than the
out-of-combat recharge; 6 per second is the starting value, tuning and not
contract. No body is refilled for time it spent dead or out of the queue. Mana
is unchanged (D-MANA). The balance model mirrors the rule (D-SPLIT). This
supersedes, for the body pool only, RFC 0015's D-POOLS sentence "Neither pool
regenerates in combat".
Recorded directly, 2026-12-22. Evidence: #1258, a live playtest of build
37d0c87 where player and boss both ran out of body on floor ten and nothing in
the fight could refill it.

### D-MEDITATE — Meditation clears to the depth calm allows
Neutral ground is the hub and any floor whose clear flag is set. Meditation,
out of combat on neutral ground, still restores mana and HP in full. It no
longer fully clears exhaustion: it clears to the depth D-CALM sets, and what
remains is residue the body carries to the next floor. It also restores
ceiling spent on the downed panel (D-SACRIFICE); a scar, being permanent for
the run, does not recover. It replaces the checkpoint rest: checkpoints keep
the death return and the warp menu, and the `rest` link message becomes
`meditate`.
See [RFC 0004](docs/rfcs/0004-the-curve-and-the-war.md#resolved-decisions).
See [RFC 0006](docs/rfcs/0006-the-bleed-the-calm-and-the-dead.md#resolved-decisions).
See [RFC 0007](docs/rfcs/0007-the-price-of-standing.md#resolved-decisions).

### D-ASCENT — Stairs go up, and a left floor refills
Every floor past the first has stairs up in its entry room, landing at the
previous floor's stairs down. Leaving a floor starts its document's
`respawn_after_ticks` count on the run clock (D-CLOCK); when it elapses, the
roster stands again and the floor is no longer clear.
See [RFC 0004](docs/rfcs/0004-the-curve-and-the-war.md#resolved-decisions).
Reworded by [RFC 0009](docs/rfcs/0009-the-clock.md#resolved-decisions) (#422):
a left floor refills after a number of clock ticks (`respawn_after_ticks`), not
seconds; the rule is otherwise unchanged.

### D-BOTTOM — The first boss floor is the false bottom
When floor ten's boss dies and the floor clears, the authority asks each living
body, once per run, on a screen in the plain register (D-CARD), whether to go
back up or go on. A body that arrives after the clear is asked at its first
touch of floor ten's stairs; those stairs stay shut to a body until it has
answered, and open only to one that went on. Going on is the oracle's descent
without end on D-CADENCE's cadence, so it exists only under `--oracle`. Offline
(no `--oracle`) the descent ends at ten: each living body is first shown one
card in the world's voice (D-CARD) saying the depths know no bounds, then the
bottom screen with only "go back", which says in the plain register that the
full descent is played online; floor ten's stairs stay shut and the local
mirror generates no floor past ten. That card and note are the reveal that the
full version is online, and they sit at the floor-ten boss's death, not at
floor five, where D-TAUNT's taunt is only the lure. No deeper boss asks again.
A remote body's wait for the reply is bounded (D-AUTH): its screen re-arms with
a notice after 300 of its own physics ticks and never resends on its own; the
300 is tuning, not contract. A bot is asked and answers through the real
screen, "go on" online and "go back" offline, where it stops; a scripted or
`--skip-intro` body is answered for it the same way, "go on" online and "go
back" offline. The climb home and the run's end are D-RETURN's, unchanged:
going back offline ends the run `returned`, and no new end reason exists.
D-FLOOR and D-CADENCE are unchanged.
See [RFC 0008](docs/rfcs/0008-the-record-and-the-false-bottom.md#resolved-decisions).
Reworded by [RFC 0010](docs/rfcs/0010-the-turn-of-the-wheel.md#resolved-decisions)
(#538): offline, the descent ends at ten, and the online reveal D-BRAVEST had
left open is this screen's. Replaces "offline and online alike", "the local
mirror's otherwise" and "nothing cuts the mirror off at ten" (going on now means
only the oracle's descent), "a scripted or `--skip-intro` body is answered "go
on" for it" (now online only), and "A later version may reserve the full descent
for online play; this one does not."

### D-RETURN — A body that walks back up out of the Descent ends its run alive and keeps what it holds
A body that answers "go back" (D-BOTTOM) walks up one floor at a time
(D-ASCENT): every floor left has refilled, so the way up is those floors
climbed again, and the screen says so. Reaching the hub ends that body's run
alive: the game sends one `returned` frame naming the body and the floor it came
back from, and the run ends once every body has returned or died, a body that
went on keeping it alive for the rest. Everything the oracle owns for the body
(skills, proficiency, vitals, verb modifiers) survives untouched, since only a
player's death prunes it; everything the run owns (level, XP, embers, upgrade
points and levels) resets with the next run exactly as after a death. A return
is a death without the ledger prune. The surface's record is the deepest floor a
body has returned from, per body (D-SCOPE), for the rumor pool to read. Until
that ships, the oracle logs the `returned` frame and re-arms the body's taunt
(D-TAUNT) but stores no record, and the rumor pool reads none. A later version
will likely make a return a full reset with the online run as the full
experience, and may reuse a past run's skills after a second model pass; the
kept ledger is the seam for both and neither is built.
See [RFC 0008](docs/rfcs/0008-the-record-and-the-false-bottom.md#resolved-decisions).

### D-RED — Any verb can be attempted past empty
In combat, a verb costing more than the actor's mana is an attempt in the red,
rolled on the authority from a draw seeded by the run seed and the event
sequence, so replays and tests stay deterministic. Odds are 1.0 at zero deficit
and fall with the deficit over `mana_max`; the deficit itself is capped at one
full pool. A success resolves the verb and adds its cost to the deficit; a failure resolves
nothing and raises exhaustion. The event records the roll.
See [RFC 0004](docs/rfcs/0004-the-curve-and-the-war.md#resolved-decisions).

### D-EXHAUST — Exhaustion answers the red, not the hits taken
Exhaustion runs from 0 to 100 and rises on red failures only; damage taken
does not raise it. Its effects have onset checkpoints rather than steps (woozy, steeper odds, dark
energy, bodily harm, catastrophe), and each red attempt rolls every effect at
or near its checkpoint, likelier the further past it. Dark energy surges on a
red success and sometimes backfires into a backlash. Exhaustion clears fully
on death and partially on meditation, per D-MEDITATE. Catastrophe is reserved
for a later RFC and rolls as bodily harm until then.
Recorded directly, 2026-11-17, reversing RFC 0006's damage channel: a landed
hit no longer adds exhaustion. Evidence: the 2026-11-16 playtest host log,
where about 41 landed enemy strikes before the first meditation carried the
player toward dark energy with no red failure needed, and the operator's
direction after it, that exhaustion should come only "from pushing body/mana
too far". Implementation: #1171.
See [RFC 0004](docs/rfcs/0004-the-curve-and-the-war.md#resolved-decisions).
See [RFC 0006](docs/rfcs/0006-the-bleed-the-calm-and-the-dead.md#resolved-decisions).

### D-ATTR — Attributes govern the red
Attributes are derived from use, plus points the player places (D-PLACED):
`con` from vitality credit and `lck` from red rolls survived join `dex`,
`str`, `wis`, and `cha`. A verb's red odds fall at a slope set by its
governing attribute, luck shifts the whole curve, and attributes reach the
game in the refresh frame's `attributes` object. Until that ships, every verb
uses D-RED's single curve.
See [RFC 0004](docs/rfcs/0004-the-curve-and-the-war.md#resolved-decisions).
See [RFC 0017](docs/rfcs/0017-the-one-door.md#resolved-decisions).

### D-PLACED — Level-ups give attribute points the player places
A player level-up gives attribute points, placed on the build screen outside
combat. Placed points are a layer beside the use-derived attributes: the
oracle sums the two on the neutral scale, caps each attribute's placed points
(tuning), and decays placed points at death at the use-derived rate. A later
oracle-proposed placement writes the same layer.
See [RFC 0017](docs/rfcs/0017-the-one-door.md#resolved-decisions).

### D-GAP — One gap curve serves perception, interaction and shaping
A single bounded function of an actor's attribute and the opposition's:
monotone, one half at equality, `gap(a, b) + gap(b, a) = 1`, its scale tuning
and not contract. It exists once in the game and once in the oracle's balance
code with shared golden vectors. A typed effect inherits the governing attribute
of the verb it rides, so there is no new mapping table. This does not change
D-RED's odds; RFC 0005's relative red may call the same function.
See [RFC 0012](docs/rfcs/0012-the-world-that-answers.md#resolved-decisions).

### D-OVERLAY — The floor has one authority-owned, replicated overlay, in tiers
Cells carry `(type, intensity, expires_at_tick)` on the run clock; only a
`shape` effect and the floor's `ambient` write it. It is replicated and
snapshotted to late joiners (D-JOIN), is part of the replay harness (D-WALL),
and never edits a stored floor (D-FLOOR). A left floor's cells are set aside and
restored when the party returns, minus whatever lapsed on the run clock while it
was away, and the end of the run drops every cell. D-ASCENT's refill restores
the roster and not the terrain. The `shape` effect is one form in the Effect
grammar, clamped and budgeted like the others.
See [RFC 0012](docs/rfcs/0012-the-world-that-answers.md#resolved-decisions).

## Project scope & identity

### D-NAME — isekai
The repo slug is `isekai`, the display name is 異世界, and the `cw` client is
named `isekai` with two lanes — oracle and game — so tickets on each side run
in parallel, with Sonnet as the worker model.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).

### D-SCOPE — Out of scope
Excluded from this milestone: items and inventory beyond carried currency,
crafting, art, audio, save slots, player-declared skills, sliding, and shared
world between players. Rumor objects are persisted because they are the seam
for a shared world. One thing now travels, and it is not that world: the memory
of a run that ended in a wipe travels to the next run on the same stair through
the run record (D-MEMORY), whoever plays it, and it is the first thing to
travel; a rumor `about: player` is minted from it, naming what the last run did
and never who.
What a living descender may hand another — a Rite, a loan stamped with a real
player's name — is still excluded. RFC 0002 is reserved for that shared world
and is not yet written; `docs/lore/0001-the-one-truth.md` carries a
`## Reserved ground` section stating what such an RFC may assume without
committing this milestone to any of it.
See [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md#resolved-decisions).
Reworded by [RFC 0010](docs/rfcs/0010-the-turn-of-the-wheel.md#resolved-decisions)
(#538): replaces "Rumor objects are persisted now because they are the seam for
a future shared world, but nothing travels between players yet." "Shared world
between players" stays excluded and RFC 0002 stays reserved for it.
