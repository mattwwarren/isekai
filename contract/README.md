# Contract

JSON Schema and golden fixtures for Event, Motif, Effect, Skill, Floor,
LinkMessage, Rotation and the verb marks — the one source of truth both
`oracle/` and `game/` validate against.

`link_message.json` is the C1 WebSocket envelope (RFC 0001 D-LINK): `{type,
seq, payload}`, where `type` is one of `hello`, `event`, `ack`, `grant`,
`death`, `meditate`, `refresh`, `offer_request`, `offer`, `offer_choice`,
`offer_status`, `downed`, `panel_resolved`, `returned`, `run_ended`,
`world_shaped`, `grant_report` and `placement`, and the payload shape
follows from it. `seq` is
monotonic from 1 within its own direction and never restarts on reconnect, so
an `ack`'s own `seq` names its position in the acknowledging direction while
`payload.seq` is the cumulative watermark it grants over the opposite one. A
`grant` payload wraps `{actor, skill}` rather than being a bare Skill document,
because a Skill carries no actor of its own. A `grant` may also carry `motif`,
the document of the skill's trigger when that trigger is a mined motif (an id
beginning `mined:`). It is optional, never null, and its `id` equals
`skill.trigger`; JSON Schema cannot compare two fields, so both validators
check it, and `fixtures/grant_motif/` holds the mismatch. A `grant` may also
carry `retires`, the one or two parents a fused skill replaces (RFC 0015 S4);
a `retires` naming the grant's own skill is the same kind of cross-field
refusal, and `fixtures/grant_retires_self/` holds it.

`downed` and `panel_resolved` travel game-to-oracle only: `downed` records a
body entering the downed state (D-DOWNED, RFC 0006) and names who emptied its
HP, and `panel_resolved` records one panel option it took, the resolver's
verdict on that option, and its `cost` off the `hp_max` ceiling. A death that
ends the downed state is the ordinary `death` frame — carrying RFC 0011's
optional `kept_skills` and `bought_slot`, but otherwise the same shape — whose `killer`
is that `downed` frame's `downed_by`; the contract cannot check that across frames.

`death` may name the skills the body keeps into its next run (RFC 0011).
`kept_skills` is a list of unique skill ids, at most five, in the
order the player named them; it is optional, absent and `[]` both mean nothing
kept, and it is never null. `bought_slot` is optional too and defaults to
false; true means the body pays to keep one more skill than the slots it holds.
The oracle keeps the first ids named, up to the slots the body holds, and a
true `bought_slot` buys one more only if the body has bested floor five's
bravest, holds fewer than five slots and the skills it does not keep cover
the price (RFC 0011 A2, #546); a refused purchase keeps only the
first ids up to the slots already held. The game sends the list in the order
the player named it and `bought_slot` only when the let-go bought a slot
(`game/scenes/game_over_flow.gd`). A `refresh` follows every player death and
carries the body's `slots`, the authority on what it holds now. The
single `kept_skill` of RFC 0007 S2 is retired and a frame still carrying it is
refused, so the game and the oracle must ship together. `refresh` may carry
`slots`, a body's slots: `held` (how many, at least 1), `unlocked` (true once
the body has bested floor five's bravest) and `next_price` (the next slot's
price in proficiency points, meaningful only when `unlocked` and `held` is
below 5), all three required together. Like `vitals`, `verbs`, `attributes` and
`backlashes`, it needs the refresh's `actor`. `refresh` may also carry `skills`
(#784), the oracle's absolute proficiency of the skills its `actor` holds, only
to a game that listed `skill_proficiency`; see "Skill proficiency on refresh"
below.

`death` and `panel_resolved` may each carry an optional `epoch`: the sending
game process's own link epoch (#335). The game keeps its outbound `seq` in
memory, so it restarts at 1 with the process; the oracle folds `epoch` into
those two frames' replay keys so a restarted process's frame is not mistaken
for a resend of an earlier one. It rides the frame, not the `hello`, so a
resend carries the identical value on whichever connection it lands. Absent
means a game from before #335; it is never null.

Overkill, the killing verb and damage type on `death` (RFC 0013 S1, #793):
every hostile death is reported, not only a persona-backed one's and not only
the bravest's, and the report describes the killing blow (D-OVERKILL).
`overkill` is the blow's damage over the HP the body had before it, a number
never below 1.0 (1.0 is an exact kill) with no maximum on the wire; the cap the
run's record applies is the oracle's tuning (A3, #800). It is computed once by
the authority at the death edge (D-AUTH), and a remote client never computes
it. `verb` is the blow's verb, one of the thirteen (`common.json`
`$defs.verb`). `damage_type` is the type the blow carried (`common.json`
`$defs.damage_type`, `dark` and `light` reserved but valid), absent for an
untyped kill and never null.

The three readers hold the pair to different bars on purpose. The schema
requires `overkill` and `verb` on a new message. The oracle's `DeathPayload`
leaves both optional, so a frame from a game build that predates RFC 0013
still ingests and A3 reads the absent figure as "no figure". Since B2 (#799)
the game's emitter (`_report_persona_death`) sends the pair on every death it
reports, a player's, a persona-backed body's or any hostile body's, and the
game's validator requires both. A player's figure is its downing blow
(D-DOWNED); a hazard kill reports verb `strike`, the hazard's type and a
`hazard:<type>` killer; a death with no blow on record reports `overkill` 1.0
and verb `strike`, untyped. Every fixture carries
the pair, so no invalid fixture omits either key: the oracle model would call
such a frame valid while the schema called it invalid, and the matrices would
drift. A pre-RFC-0013 frame is exercised only by the oracle's model-level test
(`test_link_message_death_overkill.py`).

The rolling deploy is reader-first. Ship the oracle on every instance before
any game build sends the fields: `DeathPayload` is `extra="forbid"`, so an
older oracle refuses a `death` carrying them, and a refused frame can
close-loop the link (as "Capabilities on hello" records). `death` is the
trusted wipe signal behind a run's death close and the wheel's turn (RFC 0010
D-RUN, D-WHEEL) and it feeds the run's record (`run_service.fold_death`), so a
refused death also stalls the run's close.

`offer_status` travels oracle-to-game only and tells the game where an offer
it asked for stands while it waits: `offer_id`, a `state` of `queued`,
`thinking` or `validating`, and an optional `latency_ms`. `latency_ms` is the
oracle's bounded, rolling observed latency of finished generations, in whole
milliseconds, from 0 to 600000 (the game's own cap on how long a menu listens,
`MAX_LISTENING_WAIT_S`, 600 s, in milliseconds; a figure beyond it carries no
meaning to the game): a world-level figure rather than that offer's own
elapsed time, absent until a generation has finished, and never null. It is
presentation only, so no gameplay decision reads it (D-WALL).

`world_shaped` travels game-to-oracle only and reports the cells one `shape`
effect wrote on a floor (RFC 0012 proposal). It is not an `event` and never
reaches credit or motif detection; see "The shape effect, the floor's ambient
and resilience, and the world_shaped frame" below.

## The run, the rotation, the name and the account (RFC 0010)

`hello.run` names the run the connecting game is in: the id the game mints at
`start_run`, a non-empty string the contract promises nothing more about.
`hello.account` is the world's one paragraph for the turn it was written at,
`{rotation, text}`, with `text` at most 600 characters; the oracle serves it on
hello. Both are optional and never null: absent means a game from before the
field, or an oracle that sent none.

Grant resend and ack release are scoped to the bodies a socket hosts (#849):
`hello.actors` plus the actors seen on that socket's event frames. The outbound
`seq` is one counter shared by every socket, so a `hello`'s `last_ack` or an
`ack` frame settles only those actors' pending grants, and the `hello` resend
covers only them. A hello that names no actors gets no grant resend. The game's
behavior is unchanged, since it already registers its hosted bodies in
`hello.actors`. Mixed-version note: an old game that hosts a body but sends no
`actors` stops getting hello resends. A grant never dispatched to that body
still arrives on its next event reply, but a grant dispatched and not acked is
not resent until a hello names the body.

`run_ended` closes a run however it ends. It names the `run` the game sent on
its `hello`, a `reason` of `death` or `returned` (the oracle's own `abandoned`
close never travels), the `deepest_floor` any of its bodies reached, the
`actors` it held (one to eight, as on `hello`), and an `epoch`. Unlike on
`death`, `epoch` is required: the game buffers this frame and resends the
identical one.

A floor document may carry `rotation`, the turn of the wheel that generated it
(minimum 0), and `name`, the floor's own name (at most 40 characters). Absent
`rotation` means rotation zero, and the oracle omits it there, so a
rotation-zero floor is byte-identical to one written before the field. A
persona may carry `lineage`, the name of a persona who died on this floor in
the previous rotation, and `source`, `recorded` or `model`; absent `source`
means written before the field and is treated as `recorded`. All four are
optional and never null. A persona may also carry `kind`, `adventurer` or `lost`
(RFC 0019 S1), optional and never null; see "Retiring `respawn_after_ticks`, and a
persona's `kind`" below. Persona ids are `persona:{floor}:{index}` at rotation
zero and `persona:r{rotation}:{floor}:{index}` from rotation one on; the floor's
own id and every event id are unchanged by rotation. A spawn, a persona and a
boss may each carry an attribute block and a resist map; a spawn alone may also
carry an optional `blow_type` (RFC 0014 S2, D-BLOWTYPE proposal, not yet in
ARCHITECTURE.md); see "Attributes and resistance on hostiles" below.

`rotation.json` is the rotation grammar: a reply is `{"moves": [...]}`, each
move a `roster_mix` (one floor's `shift`, clamped to -0.25..+0.25; positive
toward hostile), an `add_standing` (one floor's `lineage`, bounded like a
persona's name) or a `lean` (D-LEAN in ARCHITECTURE.md:
one floor's standing `ambient`, a `damage_type` and an
`intensity` clamped to 1..40, and its `resilience`, clamped to 0..70). A lean
carries at least one of `ambient` and `resilience`, never null, and its
`lean_ambient` mirrors `floor.json`'s `ambient` without a cross-file `$ref`.
The clamps are tuning, strict subsets of the floor's bounds. That a lean's
floor is one the previous run shaped, that its type is one the vocabulary
offers (not `dark` or `light`) and that a floor takes one lean are the
oracle validator's (`floors/rotation_moves.py`), not the schema's. Anything
outside it refuses the whole reply. Five candidates
are refused by name in its description until a later RFC adds them; how many
moves one rotation may carry is a budget the schema does not hold. It ships in
`contract/` and is judged by both validators, but it is never bundled into the
game: `scripts/sync-game-contract.sh` copies neither `rotation.json` nor
`link_message.json`, and the game's rotation ops are defined once on
`ContractRotationChecks` with a test that pins them to the schema.

A fourth op, `answer` (RFC 0013 S2, proposal D-ANSWER, not yet in
ARCHITECTURE.md), is derived and stored, never offered. At a wipe the oracle
derives it from the dead run's record with no model call: `verb`, the dead
run's dominant killing verb by overkill-weighted kills (D-KILLS, proposal);
`attribute`, the one opposing that verb's governing attribute in the opposition
table below (any of the six at the schema level); `strength`, a whole number
from 1 to 3; and `damage_type`, present only when typed kills dominated and
never null. It names no floor and sits outside the move budget (D-GROW,
proposal) and `ISEKAI_ROTATION_MOVES`. `rotation.json` is the stored grammar,
so its one `move` `oneOf` has four branches, but the model-facing request
schema is still the three offered ops: the oracle derives it from the offered
Pydantic `Rotation` (`StoredRotation` carries all four), and a model reply that
carries an `answer` is refused as `op_outside_enum`. The prompt and its hash
are unchanged. S2 shipped the shape, both validators and the budget exclusion
in `floors/rotation_moves.check_moves`. A4 (#802, proposals D-ANSWER and
D-KILLS, not yet in ARCHITECTURE.md) derives it: a run's first `death` close
folds the record's `weighted_kills` (`oracle/isekai_oracle/floors/answer.py`)
and stores one answer in `world_record.moves` for the new rotation, with no
model call; an unreinforced answer carries forward one strength step weaker
and is dropped at 0. What a floor does with one (A5) comes later.

Rolling deploy: an oracle that predates this build fails safe on a stored
answer. `turn.stored_moves` (`floors/turn.py`) catches the `ValidationError`,
logs `rotation_moves_unreadable` and returns `None`, so the floor is built
without moves. A mixed-version replica set is forbidden, as for the lean. The
game judges an answer only as a contract fixture; it never receives one.

Clamp ranges (per-target `mul`/`add` bounds on verb, resource, attribute, and
compositional effect parameters) are enforced by the oracle's
`skills.clamps`/`skills.validator` layer at validation time — `set` is
forbidden outright for every target path, not range-limited — not by the JSON
Schema or Pydantic contract models. A schema-valid document can still be
clamp-illegal.

## The opposition table (RFC 0013 S2, proposal D-OPPOSE)

`common.json#/$defs/opposition` is the one opposition table: which attribute
opposes a governing attribute, keyed by the governing attribute and valued by
the opposing one, both keys of `floor.json`'s `attribute_block`. Not yet in
ARCHITECTURE.md. It is a `const`, and this RFC fills exactly one row, `str` to
`con`. No document validates against it, so the `const` is pinned by tests on
both sides (`oracle/isekai_oracle/tests/unit/contract/test_opposition.py`,
`game/tests/test_contract_loader.gd`), not by any schema check.

Both sides read this table rather than restating it. The oracle's reader is
`isekai_oracle.contract.opposition` (`opposition_table()`,
`opposing_attribute()`), which reads the `const` through
`validate.load_schema`; the game's is `ContractLoader.opposition()`, loaded
from the bundled `common.json` with the rest of the vocabulary. Its consumers:
a plain strike's HP damage reading the gap curve between the attacker's
governing attribute and the target's opposing one (B1, landed in the game:
`StrikeSwing.opposition_multiplier`), the sim's twin of that strike (A2,
landed: `fight.strike_opposition_multiplier`, held to
`fixtures/strike_opposition/01_vectors.json` by
`oracle/isekai_oracle/tests/unit/balance/test_strike_opposition_vectors.py`;
see "The strike opposition vectors" below), and the `answer` op's derived
`attribute` (A4, `oracle/isekai_oracle/floors/answer.py`: the attribute
opposing the dominant killing verb's first governing attribute with a row).
The strike multiplier's factor and any later row are tuning, not contract.

## The damage type vocabulary (RFC 0012 S1)

`common.json#/$defs/damage_type` is one closed vocabulary of five, in this order:
`heat`, `chill`, `shock`, `dark`, `light`. It is a damage type and nothing else:
the resource a debuff drains, a delivery (range) and a channel (psychic or
social) are not values of it and are out of scope. It is a tag, not a magic
category (D-TRUTH), and one vocabulary with four uses (D-TYPE); only the first
is wired here. A simple effect (`effect.json`) and an Event (`event.json`, top
level, never `ctx`) may each carry an optional `damage_type`. It is optional
and never null: absent means untyped, behaves exactly as before, and dumps
without the key; a physical strike carries no type. A chain, convert or aura
effect has no such key.

`dark` and `light` are reserved. The contract, the fixtures and stored
documents accept them, but they are not offered to the model, not derived as a
spawn resistance and given no engine effect until healing and necromancy are
built. Adding a value later is a reader-first change.

A value outside the five is refused with a distinct signal on each side. On the
oracle, pydantic reports `type == "enum"` at `loc[-1] == "damage_type"`, on an
`Event` and on a link `event` frame through `payload`; the skill validator
relabels that `damage_type_outside_enum` for a simple effect only (a document
with no `form` key), and a chain, convert or aura document carrying
`damage_type` keeps the generic `schema` code. In the game, the validator's
error is `<where>.damage_type: <v> is not a legal value`. A link frame has no
per-field code and closes on the one malformed-frame code. The model-facing
schema is derived (D-SCHEMA) and offers the field only while the oracle's
producer setting `ISEKAI_TYPED_EFFECTS` is on (RFC 0012 A3), and then only
`heat`, `chill` and `shock` (`offered_damage_types()` in
`oracle/isekai_oracle/invention/schema.py`). The setting defaults off, and off
the schema holds the field back (`UNEXPOSED_SIMPLE_EFFECT_FIELDS`), so no
prompt hash moves. `dark` and `light` stay contract-valid, but the oracle's
skill validator refuses a simple effect carrying one as `damage_type_disabled`
while it is in `DISABLED_DAMAGE_TYPES` (`oracle/isekai_oracle/contract/common.py`), whichever way the setting is.

S1 must be deployed on every reader (oracle models, game validator, persisted-row loaders) before B4 or A3 emits a typed event, and a rollback past the first typed event is unsafe.

The typed-effects producer is refused by default: `validate_config` refuses
`ISEKAI_TYPED_EFFECTS=true`. It starts, with a warning, only with
`ORACLE_MODEL_MODE=live` and the explicit opt-in `ISEKAI_EFFECTS_DEV_OPT_IN=true`
(a single-tenant development server only; the process is not tenant-isolated),
never when `environment` is exactly `production`, and never with
`ORACLE_MODEL_MODE=recorded`. Keep it off in production until tenant
routing, isolated-process allowlisting and an audited ungrant migration are
enforced by runtime configuration. On a dev database, rollback is a data reset.
Before enabling it anywhere that matters, save a read-only inventory of typed
rows in `skills`. A flag flip never removes a persisted
grant; any ungrant must be a reviewed, coordinated migration with the affected
row ids and game-side removal recorded.

## Attributes and resistance on hostiles (RFC 0012 S2)

A `spawn`, a `persona` and a `boss` in a floor document may each carry two
optional keys, so a gap (D-GAP) has another side and a typed strike has
something to land against. The `floor_event` miniboss carries neither.

- `attributes` is the six attributes `dex`, `str`, `wis`, `cha`, `con`, `lck`,
  all six together or none (`$defs/attribute_block`), the way the refresh
  frame's attributes travel. Each is a whole number on the 0..100 scale,
  inclusive (`$defs/attribute_score`), an absolute value rather than a bonus
  over a base. The refresh frame's own `attributes` is unchanged by this.
- `resist` maps a damage type to a number in the closed range -1..1
  (`$defs/resist`): negative is a weakness, 0 is none, 1 is full, and damage of
  that type is multiplied by one minus the value, so 0.5 deals half and -0.5
  one and a half times. Its keys are `common.json#/$defs/damage_type`; `dark`
  and `light` are accepted, though A2 does not derive them. A type left out is
  0, and `{}` means the same as absent.

Both are optional and never null: absent means the body carries no attributes
and no resistance and behaves exactly as before. A document without either key
dumps byte-identically to one written before they existed; a block that is
present round-trips by JSON equality (a resist of `1` dumps as `1.0`). A
persona and her neutral spawn may each carry a block, with different values,
and nothing in the contract checks one against the other. B3 applied the
hostile spawn's and the boss's blocks to their bodies and left persona and
neutral-spawn blocks unread; see "Applying a spawn's stat block" below.

A `spawn` alone may carry a third optional key, `blow_type` (RFC 0014 S2,
D-BLOWTYPE proposal, not yet in ARCHITECTURE.md): the damage type this body's
blows carry.

- It is a `$ref` to `common.json#/$defs/damage_type`, so it is one of `heat`,
  `chill`, `shock`, `dark` and `light`. The reserved `dark` and `light` are
  valid and inert, as they are for a resist key.
- It is optional and never null: absent means an untyped blow and behaves
  exactly as before. A floor without the key dumps byte-identically to one
  written before it existed.
- A spawn only. A persona and a boss are closed shapes
  (`additionalProperties: false` in the schema, `extra="forbid"` on the oracle's
  models), so the key on either is refused with no new rule.
- A neutral spawn is still a `spawn` and may carry it, inert there, with no
  conditional rule (as fixture 09 gives a neutral spawn a `resist`).

The three refusals each have their own signal. An unknown value is an `enum`
error on the oracle at `loc` `(..., "spawns", <i>, "blow_type")` and
`<where>.blow_type: <value> is not a legal value` in the game. An explicit null
is a `value_error` on the oracle carrying `blow_type must be omitted, not null:
absent means an untyped blow`, and `<where>.blow_type: <null> is not a legal
value` in the game. The key on a persona or the boss is `extra_forbidden` on the
oracle and `<where>: unexpected key blow_type` in the game. The game keeps the
key apart from `ContractFloorChecks.STAT_BLOCK_KEYS` (shared by all three
carriers and indexed by position in `ActorAttributes`) in a constant of its
own, `BLOW_TYPE_KEY`, so only a spawn admits it. Fixtures
`valid/15_spawn_blow_type_each_of_five.json` and `invalid/40`, `41`, `42` and
`43` (unknown value, null, on a persona, on the boss) hold both sides to the
schema through the drift matrix; `test_floor_blow_type.py` pins the oracle's
codes.

The oracle generates both (A2, #690) unless its producer setting
`ISEKAI_SPAWN_ATTRIBUTES` is `false`; it ships on (RFC 0013 A1, proposal
D-SPAWNATTR, not yet in ARCHITECTURE.md), and off it writes none of the keys
(no `attributes`, no `resist` and no `blow_type`). On, every hostile spawn, the boss and every persona of a newly generated
floor carry a block, each derived from that body's own key, and a persona's
neutral spawn carries her persona's values. A hostile or boss carries `resist`
only when its archetype resists something; no persona does. Only `heat`,
`chill` and `shock` are ever derived; `dark` and `light` never are. A floor
stored without a block is never given one. The game's offline mirror (B3) is
gated by its own `--spawn-attributes` switch (parsed key
`spawn_attributes`), independent of the oracle's setting and off by default,
unlike the oracle's. The switch governs the derived block, `resist`,
`blow_type` and the boss's block. A ranked hostile carries the `attributes` its
points bought either way (RFC 0021 B3), onto a neutral block when it is off.

A value off the scale and a value out of the range are refused with distinct
signals. On the oracle, pydantic reports `type == "attribute_outside_scale"`
at `loc` `(..., "attributes", "<attr>")` and `type == "resist_outside_range"`
at `(..., "resist", "<type>")`; a key outside the damage types is an `enum`
error. In the game, the messages are
`<where>.attributes.<attr>: attribute_outside_scale (0..100)` and
`<where>.resist.<type>: resist_outside_range (-1..1)`, and a key outside the
damage types reads `<where>.resist: <key> is not a legal damage type`.

The bounds are written in three places: `floor.json`, the oracle's
`contract/floor.py` (`ATTRIBUTE_SCALE_MIN`/`MAX`, `RESIST_MIN`/`MAX`) and the
game's `ContractFloorChecks`. `test_floor_stat_block.py` holds the schema to the
oracle's constants; fixture `10_stat_block_at_its_bounds.json` (accepted) and
invalid fixtures 18, 19, 24 and 25 (one past each bound) hold the game's copy
to the schema through the drift matrix.

Rolling deploy: this is reader-first, like S1. A reader that predates the keys
refuses a stored floor carrying one: an older oracle's models forbid unknown
keys (`extra="forbid"`) and answer the floor route with an error, and an
installed older game build's `ContractChecks.shape` reports `unexpected key`,
which D-JOIN makes a floor that fails at once. Nothing may write a block until
this build is on every oracle and every installed game: this build's oracle
writes one by default (A2, #690; shipped on by RFC 0013 A1), so deploying the
oracle crosses the boundary. Every installed game build must be S2 (#728) or
later first, or the deploy sets `ISEKAI_SPAWN_ATTRIBUTES=false`.

`blow_type` (RFC 0014 S2, D-BLOWTYPE proposal, not yet in ARCHITECTURE.md)
follows the same order, in both directions. Every oracle and every installed
game build must be RFC 0014 S2 or later before A2 deploys, because A2 on the
oracle is what writes the field: an older game's `ContractChecks.shape` reports
`unexpected key`, which D-JOIN makes a floor that fails at once, and an older
oracle's `extra="forbid"` models refuse a stored floor carrying it. Rolling back
below RFC 0014 S2 once any floor stores a `blow_type` is unsafe. The RFC's
"ship the oracle on every instance before a game build that sends or reads the
field" holds only for a game that reads it. No `hello.capabilities` member is
added: floors travel the floor route, not the link, and the capabilities enum
is closed. This section calls the build "RFC 0014 S2" because the bare "S2
(#728)" above means RFC 0012 S2.

A2 (#945) is that writer. It derives `blow_type` for `censer-bearer` (`heat`)
and `stitched-choir` (`shock`), about a third of hostile spawns, from a static
per-archetype table (`stat_block.BLOW_TYPE_BY_ARCHETYPE`, a tuning proposal E1
retunes), never drawn, so no stream moves. An archetype with no entry carries
no key; no boss, persona or neutral spawn ever does. It rides the existing
`ISEKAI_SPAWN_ATTRIBUTES` and is written only when that is on; there is no new
setting (D-NOFLAGS). A default deploy therefore writes `blow_type`, which
crosses the RFC 0014 S2 boundary: every installed game build must be S2 (#943)
or later first, or the deploy sets `ISEKAI_SPAWN_ATTRIBUTES=false`, which also
drops attributes and resist. This is the same shape as RFC 0013 A1. The RFC's
"ship the oracle first" is true only for a game that reads the field; this
paragraph states the writer direction. The table lives in
`fixtures/stat_block/01_tables.json` as `blow_type_by_archetype`, held to the
oracle's by `test_stat_block_parity.py`; the game's twin is
`LocalFloorGenerator.BLOW_TYPE_BY_ARCHETYPE`, held to the file by
`test_local_floor_stat_block.gd`. B5 (#949) is the game's reader: it stores the
key on `EnemySquare.blow_type` and uses it as a hostile's strike type, so the
oracle must be deployed before any game build that reads it. An older oracle
never sends the key and the game stays untyped.

The A2 deployment check is an operator-run preflight; this repository does not
implement an automated deployment or CI compatibility gate. Before enabling the
writer, the operator must manually verify every installed game consumer in the
active fleet against its release manifest or health check and require an
explicit RFC 0014 S2 (#943)-or-later result. Missing, unknown or older evidence
means the operator must abort enabling the writer and keep
`ISEKAI_SPAWN_ATTRIBUTES=false`; record the fleet inventory, release identifier
and check result in the deployment system's normal audit. If an incompatible
floor is written, immediately set the writer false for future floors, stop or
quarantine incompatible consumers, preserve the affected floor IDs and
deployment evidence in the incident record, and upgrade every consumer before
reopening the floor route. Do not roll the oracle below S2: stored floors are
immutable, so the setting does not repair an already-written floor; if an
upgrade cannot be completed, keep that floor quarantined and serve it only to
an S2-compatible consumer.

## Typed conditions (RFC 0012 S3)

A condition leaf `{field, op, value}` names a field of a closed enum, an op that
field holds, and a value of that field's type. `common.json` defines three field
sets, and two placements built from them:

- `event_condition_field`, the eleven pre-resolution fields (the required keys
  of `event.json`'s ctx): `hp_pct`, `mana_pct`, `exhaustion`, `distance`,
  `enemies_in_range`, `ms_since_last_verb`, `telegraph_tier`, `floor`,
  `target_kind`, `last_verbs`, `target_will_pct`.
- `resolution_condition_field`: `red`, `social_break`, `infused_type`,
  `streak`, `met_by`, `pressure` and `opening`, seven, populated only once the
  verb resolves (`infused_type` and `streak` RFC 0015 S3, the last three RFC
  0020 S2, both below).
- `world_condition_field`: `terrain` and `last_damage_type` (each a
  `damage_type`, D-TYPE) and `opponents_in_reach`, read off the world rather
  than the event.

A Motif pattern's `where` (`where_condition`) is evaluated over a recorded
event's ctx, so it admits the event and resolution fields: eighteen, every key
`EventCtx` has except the optional `body_pct` and `fallback`. World fields are not legal there, since a replayed event carries
no world state (D-READ). An Effect `when` (`condition`, the name kept so
`effect.json` is untouched) is evaluated before the verb resolves, so it admits
the event and world fields, fourteen; none of the seven resolution fields
exists yet when it runs. No top-level Event key is a condition field: `verb`, `outcome`,
`actor_turn`, `damage_type` and the rest are never handed to either evaluator,
only `ctx` is. An attribute (`attr.dex`, `dex`) is an unknown field: no condition
reads an attribute (D-READ). D-READ and D-TYPE are in ARCHITECTURE.md (RFC 0012).

Value types, grouped as the leaf `oneOf` groups them:

- The numeric fields other than `hp_pct` (seven event fields and
  `opponents_in_reach`) take a number under `lt`, `le`, `gt`, `ge`, `eq` and
  `ne`, unbounded, and an array of numbers under `in`. A boolean is never a
  number.
- `hp_pct` takes the same ops, but each threshold, scalar or `in` item, is an
  `hp_pct_threshold`: exactly 0, or a number of at least 1 (D-PCT, RFC 0013 S3,
  #795; an RFC 0013 proposal, not yet in ARCHITECTURE.md, which RFC 0013's C1
  restates). `hp_pct` is a percent from 0 to 100, so a value strictly between 0
  and 1 is a fraction written where a percent belongs, always true below it,
  and a negative can never be reached; both fail. There is no upper bound: a
  threshold above 100 is legal. A value that is not a number is still the
  wrong value type, not this failure.
- `target_will_pct` takes a number from 0 to 100 or null under `eq` and `ne`
  (and each `in` item), and a plain number under an ordering op.
- `target_kind`, `terrain` and `last_damage_type` take their enum under `eq`
  and `ne`, and an array of it under `in`. No ordering op. An untyped last
  event cannot be asked for: `last_damage_type eq null` is refused.
- `last_verbs` takes three verbs or nulls under `eq` and `ne`, and an array of
  such triples under `in`: `in` asks whether the whole value is one of a list,
  never whether a verb is in the history.
- `social_break` takes a `social_break_state` or null; `red` takes a `red_roll`
  (a restatement of `event.json`'s `ctx.red`, pinned to it by a test) or null.
  `red ne null` means a roll happened.
- `infused_type` takes a `damage_type` under `eq` and `ne`, and an array of
  them under `in`, never null: an uninfused verb cannot be asked for. No
  ordering op.
- `streak` and `pressure` take a number under `lt`, `le`, `gt`, `ge`, `eq` and
  `ne`, and an array of numbers under `in`, as the other numeric fields do.
- `met_by` takes one of `none`, `block`, `dodge` and `counter` under `eq` and
  `ne`, and an array of them under `in`, never null. No ordering op.
- `opening` takes `true` alone under `eq` and `ne`, and an array of it under
  `in`. No ordering op. `opening ne true` therefore never holds: an event with
  no opening is asked for as `not (opening eq true)`.

Five failures, each with its own signal on each side:

- Unknown field. Oracle error type and code `condition_unknown_field`; game
  `<where>.field: <v> is not a legal condition field`.
- Wrong value type, or an op the field does not hold. Oracle
  `condition_value_type`; game `<where>.value: expected <kind> for <field>` or
  `<where>.op: <op> is not legal for <field>`.
- A threshold on `hp_pct` that is a number but neither 0 nor at least 1, at any
  depth and on any `in` item (D-PCT). Oracle `condition_pct_threshold`; game
  `<where>.value: expected a percent, 0 or a number of at least 1, for hp_pct`.
  Judged after the value type, before placement. The drift matrix compares
  verdicts only, so each side pins its signal on the same invalid fixtures
  (`effect/invalid/28`-`30`, `motif/invalid/09`).
- A world field under a motif's `where`, at any depth. Oracle
  `condition_world_field_in_where`; game `<where>.field: <v> reads the world and
  is legal under when only`.
- A resolution field (`red`, `social_break`, `infused_type`, `streak`,
  `met_by`, `pressure`, `opening`) under an effect's `when`, at any depth. Oracle
  `condition_resolution_field_in_when`; game `<where>.field: <v> is known only
  after the verb resolves and is legal under where only`.

The JSON Schema carries no codes; the fixtures tell the failures apart by
directory and `_reason`. On the oracle the type is a `PydanticCustomError` with a
fixed sentence that interpolates only the field and the op of the closed
vocabulary, never the value and never an unknown field's own string. The skill
validator emits the condition errors alone when any is present, once per path
and code, and `MotifCompileError.code` carries the first one.

The world fields are held back from the model-facing schema
(`UNEXPOSED_CONDITION_FIELDS` in `oracle/isekai_oracle/invention/schema.py`), so
holding them back moved no prompt hash before #795 (the `hp_pct` change below
moved every one). #725 exposes them. A5
(#694, D-NET in ARCHITECTURE.md) prices them: the
oracle's balance sim models no world field, so a world-field `when` is priced
at its unconditional twin's full price, banks no credit as a drawback, is
applied always in the balance check, and flags the verdict `unmodeled`. The
same holds for the event fields the sim holds constant (`distance`,
`enemies_in_range`, `ms_since_last_verb`, `telegraph_tier`, `floor`,
`target_kind`) and for a condition over the modeled fields (`hp_pct`,
`mana_pct`, `exhaustion`, `target_will_pct`, `last_verbs`) that no shipped bot
ever satisfies at the tier. A condition the sim does measure is priced by the
share of baseline rounds in which it holds. The mining prompt already lists the
thirteen `where` fields. It still lists exactly those thirteen after RFC 0015
S3 and RFC 0020 S2: `UNEXPOSED_WHERE_FIELDS` in
`oracle/isekai_oracle/invention/schema.py` holds `infused_type`, `streak`,
`met_by`, `pressure` and `opening` back, so the mining prompt hash does not move
and a mined motif cannot read a field an older game refuses.

The model-facing schema offers `hp_pct` in branches of its own, its value (and
each `in` item) a number from 1 to 100 with the schema's one `description`,
`HP_PCT_MODEL_DESCRIPTION` in `oracle/isekai_oracle/contract/common.py` (D-PCT,
#795). That is a D-SCHEMA narrowing: the model is not offered exactly 0, which
the contract accepts, and the validator stays authoritative. It moved every
skill-invention prompt hash in all four setting states; the recorded fixtures
were re-keyed by rename, not re-recorded. The mining prompt carries no response
schema, so its hashes did not move.

Deployment is reader-first: every validator narrows before anything writes a
world-field `when`. Rollback is safe for validation, since a pre-S3 validator
accepts any string field and its evaluator returns false for an unknown one.
Stored documents are not migrated for the RFC 0012 S3 failures (D-PCT, below,
is the exception). A stored mined motif that no longer compiles is logged
`mined_motif_uncompilable` and skipped, by `resolve_motif` as well as
`load_mined_motifs`; a stored skill or offered candidate that no longer
validates fails its read path. The pre-merge field-name audit is a best-effort
check on field names only, not a guarantee: a known field with a wrong-typed
value or a refused op is not listed by it and surfaces at read time.

Before enforcement, the operator must complete a separate, read-only validation
of every stored skill and offered candidate with the current reader, and repair
or quarantine every failure. The field-name audit above is not that gate, and
this ticket adds no script, CLI, or value-type SQL for it. Keep the pre-S3
reader active until the gate passes; if a failure is found after enforcement,
quarantine the row and roll back to that reader before retrying the read path.

D-PCT (#795) is the exception, and a hard cutover like A6 rather than
reader-first. Migration `d8a2f4c6b150` converts every stored numeric `hp_pct`
threshold once, in stored skills, `offered` invention candidates and mined
motifs of every status: a fraction becomes `round(value * 100)` (`ge 0.5`
becomes `ge 50`; below 0.005 it becomes 0, which is valid) and a negative is
clamped to 0. The clamp changes a threshold that could never fire only at
exactly 0 HP: `gt` against a negative was always true and `gt 0` is false at 0
HP; `le` against a negative was always false and `le 0` is true at 0 HP; `eq -5`
was always false and `eq 0` is true at 0 HP; `ne -5` was always true and `ne 0`
is false at 0 HP; an `in` list with a negative item gains 0. It logs
`leaves_rewritten`, `leaves_clamped` and `leaves_left_invalid`, a post-rewrite
count that must be 0: otherwise it raises before the revision is stamped, so no
stored row the strict reader refuses for this rule survives it. The read-only
audit gate above is not needed for this rule. A stored threshold that is not a
number at all (a string, a bool, null) still fails as it did before; the
migration neither touches nor counts it. Rollout: stop every old oracle
instance first (an old instance would write fractions the new reader refuses),
run `uv run alembic upgrade head` (optionally `-x dry_run=true` first, when only
this revision is pending, for the counts without a stamp), then start the new
oracle. Its downgrade is a no-op.

How an absent field evaluates, and where a world field is read from, is in
"Condition vectors (RFC 0012 B7)" below.

## The shape effect, the floor's ambient and resilience, and the world_shaped frame (RFC 0012 proposal, S4)

Three additions, all reader-first. The game emits the `world_shaped` frame from
a `shape` effect (B9, #701, RFC 0012 proposal), while nothing on the game side
generates a floor's `ambient` or `resilience` yet. Only a rotation's `lean` (A9, #705, D-LEAN in ARCHITECTURE.md),
produced only behind `ISEKAI_ROTATION_MOVES`, generates a
floor's `ambient` or `resilience`; the oracle offers the model a `shape` effect
only while `ISEKAI_SHAPE_EFFECTS` is on (A7, #695, default off).
Existing floors, effects and events without the new keys are unchanged.

**The `shape` effect** (`effect.json#/$defs/shape_effect`, the fifth `form` in
`common.json#/$defs/effect_form`) is a typed change to a floor's terrain that
rides one of the thirteen verbs. It carries `form: "shape"`, the `verb` it
rides, the `damage_type` its written cells carry (required and never null,
reserved `dark` and `light` included), a `radius`, an `intensity` and a
`duration_ticks`. A shape carries no `when` and adds no verb and no
`verb.shape.*` target. RFC 0012 A7 (#695) prices and clamps it on the oracle
side; neither moves this contract:

- Clamps (`skills/clamps.py`), a subset of the bounds below with the same lower
  bounds: `radius` 1..6, `intensity` 1..60, `duration_ticks` 700..7000. A shape
  inside the contract and outside a clamp is refused with code `clamp`; past
  the contract bound it keeps S4's `shape_*_outside_*` code.
- Price (`skills/budget.py`): `20.0 * (intensity/100) * (radius/12)**2 *
  (duration_ticks/14000) * 0.8`, the same at every tier. Over budget, a shape
  is scaled toward `(1, 1, 700)` with each field rounded to an integer.
- A reserved `dark` or `light` shape is refused as `damage_type_disabled`, as a
  simple effect's is, whichever way either producer setting is.
- The balance sim never sees a shape, so it flags the verdict `unmodeled` with
  the name `"shape"` and the budget's price is the only gate on its power
  (D-NET in ARCHITECTURE.md).
- It is shown to the model only while `ISEKAI_SHAPE_EFFECTS` is on; off, the
  oracle's `UNEXPOSED_EFFECT_FORMS` holds it back and every prompt hash stands.
  The prices of `effect/13` to `effect/17` are pinned in the oracle's
  `tests/fixtures/budget/post_a7_resolutions.json`.

**A floor's `ambient` and `resilience`** (`floor.json`) are each optional and
never null, and independent of each other. `ambient` is `damage_type` and
`intensity` together (`$defs/ambient`); a partial object, `{}` and an extra key
are refused, and its type is one of the five, reserved `dark` and `light`
included, as a `resist` key is. `resilience` is one whole number, not a per-type
map, and 0 is legal and present, not the same as absent. What reads either is a
later ticket's.

The bounds, inclusive at both ends:

- `radius`: 1..12 tiles (`effect.json#/$defs/shape_radius_tiles`), not the
  pixels an aura's `radius` is in.
- `duration_ticks`: 700..14000 ticks (`effect.json#/$defs/shape_duration_ticks`),
  its own key and unit because `common.json#/$defs/duration` is `"instant"`,
  `"while"` or `{"turns": n}`, a count of the acting body's own turns. 700 is
  one turn.
- A shape's `intensity` and a floor's ambient `intensity`: 1..100
  (`common.json#/$defs/world_intensity`); 0 would be a second way to say absent.
- `resilience`: 0..100 (`common.json#/$defs/world_scale`).

`world_scale` is the one shared definition of the 0..100 scale, the same scale
as `floor.json`'s `attribute_score`, and `world_intensity` narrows it to 1..100,
so the shape, the ambient and the resilience cannot diverge. Each bound lives in
three places: the schema; the oracle's constants (`SHAPE_RADIUS_MIN`/`MAX` and
`SHAPE_DURATION_TICKS_MIN`/`MAX` in `contract/effect.py`, `WORLD_SCALE_MIN`/`MAX`
and `WORLD_INTENSITY_MIN` in `contract/common.py`, read by `contract/floor.py`);
and the game's constants (`ContractLoader.SHAPE_*`, `ContractFloorChecks.WORLD_*`).
`test_shape_effect.py` and `test_floor_ambient_resilience.py` hold the schema to
the oracle's copy, and fixtures at and one past each bound hold the game's copy
to the schema through the drift matrix.

Each bound has its own code on each side:

- Shape radius: oracle `shape_radius_outside_range`; game
  `<where>.radius: shape_radius_outside_range (1..12)`.
- Shape duration: oracle `shape_duration_outside_range`; game
  `<where>.duration_ticks: shape_duration_outside_range (700..14000)`.
- Shape intensity: oracle `shape_intensity_outside_scale`; game
  `<where>.intensity: shape_intensity_outside_scale (1..100)`.
- Ambient intensity: oracle `ambient_intensity_outside_scale`; game
  `<where>.ambient.intensity: ambient_intensity_outside_scale (1..100)`.
- Resilience: oracle `resilience_outside_scale`; game
  `<where>.resilience: resilience_outside_scale (0..100)`.

A non-integer, a null included, reads `<where>.<key>: expected an integer` in
the game; a null `ambient` reads `<where>.ambient: expected an object`. The three
shape codes are mapped by the skill validator through `SHAPE_ERROR_TYPES`, each
reported once at `effects.<i>.<key>`. The two floor codes are pydantic custom
error types in `contract/floor.py` only, the S2 precedent: a Skill cannot carry a
floor, so the skill validator has nothing to map. On the oracle the shape's and
the floor's integers are strict, because the oracle writes those documents and
the schema refuses a bool or a numeric string.

**The `world_shaped` frame** (`link_message.json#/$defs/world_shaped`) travels
game-to-oracle only. Only a `shape` effect emits it; ambient seeding does not.
It is not an Event (an Event is one resolved verb use and carries a `verb`), and
the frame never reaches credit or motif detection: no motif grammar can name a
frame, and the oracle logs it (`link_world_shaped_reported`), acks it, and
folds it into the run's record as a bounded count (RFC 0012 proposal D-LEAN).
Its payload:

- `actor`, the body whose effect it was.
- `floor` is the floor index the caster stands on, as the other floor-scoped
  frames use it.
- `damage_type`, the type the effect carried, named so it cannot be read as the
  envelope `type`.
- `cell_count` is the count of cells actually written, after any cap and after
  a failed roll, 0 legal, and not an attempted or requested count. It has no
  maximum.
- `t_ticks` is in the same unit as an Event's `t_ticks`, never `t_ms`.
- `epoch`, optional and never null, the sending game process's link epoch
  (#335), as on `death`.

The frame's integers are lax on the oracle: the game's `is_integer` accepts
`5.0`, and a strict field would close the socket on it. B9's "the event records
the roll" is satisfied by the shape effect's own verb Event (`ctx.red`), not by
this frame.

Rolling deploy:

- Order: the oracle on every instance, then installed game builds, before B9
  (#701), A2 (#690) or A9 (#705) write anything. An off-contract frame closes
  the socket with 1008, and the game's link buffer replays an unacked frame
  ahead of the next `hello`, so a game that sends `world_shaped` to an oracle
  that predates it re-closes forever. A game that predates the `shape` form
  rejects any `grant` frame whose skill carries one. An oracle that predates
  `ambient` or `resilience` refuses a stored floor carrying one
  (`extra="forbid"`), and an older game says `unexpected key`.
- The ordering note was a procedure, not a mechanism. On the link the
  mechanism now exists (#739): `hello.capabilities`, below, gates a `grant` or
  `offer` whose skill carries a shape on the game having listed
  `shape_effect`, and `world_shaped` on the oracle having listed
  `world_shaped`, both in code on both sides. B9 (#701) and A7 (#695) cite
  "Capabilities on hello" for their capability-gate acceptance line rather
  than building one; A9 (#705)'s is waived, below. A floor document's `ambient` and
  `resilience` are not on the link and stay a procedure.
- A9 (#705), the `lean` (D-LEAN in ARCHITECTURE.md):
  a `lean` emits nothing on the link: its only output is
  `ambient` and `resilience` keys on a stored floor document, fetched by the
  game over HTTP (`api/floors.py`, `X-Isekai-Token`), a path with no socket
  and no `hello` state, so the capability-gate acceptance line is waived
  here, as S4's README already classed floor-document fields ('A floor
  document's `ambient` and `resilience` are not on the link and stay a
  procedure') and as A2 shipped. No `hello` field is added. Deploy order: the
  oracle on every instance, then installed game builds, then
  `ISEKAI_ROTATION_MOVES` on. An older game rejects a whole floor carrying
  `ambient` (`unexpected key`; `game/floors/floor_loader.gd` validates a floor
  at its main load, line 324, and on refresh, line 206). A stored lean
  persists after the flag is turned off ('stored moves still apply'), and a
  flag-off rollback does not unship floors already carrying `ambient`, and
  installed game builds cannot be forced to upgrade: this is the operator's
  accepted consequence of waiving the capability-gate acceptance line for
  HTTP floor-document fields, and no new mechanism is added for it. An older
  oracle replica reading a stored lean fails safe (`turn.stored_moves`
  catches the `ValidationError`, logs `rotation_moves_unreadable` and returns
  `None`), and a mixed-version replica set is forbidden anyway.
- Stored floors are never edited, so there is no migration.

## A floor's defeat shares (RFC 0015 S2, proposal D-DEFEATPAY, not yet in ARCHITECTURE.md)

A floor may carry `pool_on_defeat`: its defeat shares, the fraction of each
pool's max a defeat refunds to the victor. It is an object of two keys, `body`
and `mana`, each a number from 0 to 1 inclusive, and both are required when the
object is present. `{}`, a partial object and an unknown key are refused, and
`0` is legal and present. The field is optional and never null: absent means
no refund, and that is the whole contract. The share tuning belongs to A3, not
to this contract, so no starting share value is written here.

The shares are paid, as their intent, from the same once-per-defeat ledger as
`heal_on_kill`. The game reads it in `DefeatRefund.pay` (`game/run/defeat_refund.gd`), called once
per defeat from `RunState._record_hostile_defeat`; the three bundled offline floors
carry the generator's non-boss pair. From A3 the oracle produces it
(`floors/curves.pool_on_defeat`, and the offline generator
`LocalFloorGenerator.pool_on_defeat`), and B2 reads it. (Proposal D-DEFEATPAY, not yet in ARCHITECTURE.md.)

Refusals:

- Oracle: a share off 0..1 is `defeat_share_outside_range` at the share's `loc`
  (`pool_on_defeat.body` or `pool_on_defeat.mana`). An unknown key is
  `extra_forbidden`, a null object or null share is `float_type` or the
  "omitted, not null" validator message, as for the other world blocks.
- Game: `<where>.pool_on_defeat.<body|mana>: defeat_share_outside_range (0..1)`.
  An unknown key and a null reuse the generic shape errors
  (`unexpected key`, `expected an object`, `expected a number`).

The 0..1 bound lives in three places: `schema/floor.json` (`$defs.pool_on_defeat`),
`oracle/isekai_oracle/contract/floor.py` (`DEFEAT_SHARE_MIN`/`MAX`) and
`game/autoload/contract_floor_checks.gd`. `test_floor_pool_on_defeat.py`, the
game's bounds test in `test_contract_world_shape.gd` and the CI matrix tie them.
The matrix is boolean only, so the distinct codes are asserted per side.

Rolling deploy (the same procedure as RFC 0012 S4 `resilience`): the oracle on
every instance first, because an older model rejects the field
(`extra="forbid"`); then game builds that carry this validator, because an
older game rejects the whole floor with `unexpected key`
(`game/floors/floor_loader.gd` calls `ContractLoader.validate` at lines 206 and
324); then the producer (A3); then the reader of the share (B2). The
capability-gate acceptance line is waived for this field, as it was for
`resilience` and `ambient`: a floor document is fetched over HTTP, not sent on
the link, so no `hello` field is added. Stored floors are never edited, and
fill-on-read never adds the field, so there is no migration. After A3 ships,
rolling the oracle back below this change refuses any stored floor carrying
the field (`extra="forbid"`), as A9 says of a stored lean. A3 is the producer:
this oracle build must be on every instance before any game build that reads
the field (B2), and once a generated floor is stored carrying `pool_on_defeat`,
rolling the oracle back below this build is unsafe, because a stored floor is
never edited and an older oracle's floor documents are `extra="forbid"`.

## Retiring `respawn_after_ticks`, and a persona's `kind` (RFC 0019 S1)

A floor's `respawn_after_ticks` is optional and never null: absent means the floor arms no left-floor timer. B1 (#1097) has removed the refill, so a reader reads and ignores a present value; no consumer may require it. A persona may carry `kind`, `adventurer` or `lost`, optional and never null; absent means written before the field. The game's wanderer roster reads it (RFC 0019 B2), and the oracle generates `lost` (RFC 0019 A2). A `lost` persona's record facts are its existing `rumors`.

Rolling deploy, reader-first. S1 stops no writer: the oracle (`floors/document.py`, the `floors/fill.py` stamp) and the game's offline mirror (`LocalFloorGenerator`, `game/floors/local/floor_*.json`) keep emitting `respawn_after_ticks`. The order is:

1. The oracle carrying these readers, on every instance. An older oracle refuses a stored floor carrying persona `kind` (`extra_forbidden`) or lacking `respawn_after_ticks` (`missing`).
2. Then every installed game build carrying S1 AND RFC 0019 B1 (#1097). An older game refuses a floor without `respawn_after_ticks` (`missing required key`) or with a persona `kind` (`unexpected key`). isekai is single-tenant (CLAUDE.md "Deployment model"), so in practice this means the operator's next client rebuild.
3. Only then the writer stop, #1125: the oracle writers and the offline mirror stop emitting `respawn_after_ticks`. #1125 must change `floors/fill.py` and `floors/document.py` together, because `fill.py` re-stamps the field on any stored read that lacks it. Fixture `valid/18_floor_without_respawn_after_ticks.json` passes both validators, but until #1125 the oracle would still add the field back to it on a stored read.

Refusals: oracle, a `kind` outside the set is a `literal_error` at `personas.<i>.kind`, and a null `kind` or null `respawn_after_ticks` is the "omitted, not null" validator message; game, `floor.personas[<i>].kind: <value> is not a legal value`, and `floor.respawn_after_ticks: expected an integer` (null) or `below 0.0` (negative). The capability gate is waived (a floor is fetched over HTTP, no `hello` field), and there is no migration. After a floor carrying `kind` is stored, rolling the oracle below this build is unsafe (stored floors are never edited).

The first writer of `kind` is RFC 0019 A2 (#1095), the lost return: a `death` close whose run cleared floor 10 stores one lost descriptor in `world_record.lost`, and the floor that run reached is generated with one persona carrying `kind: "lost"`.

- The gate. Every oracle and every installed game build carries S1 (#1093) and B1 (#1097) before this writer deploys. It is a play-time writer: it writes `kind: "lost"` the first time any run clears floor 10 after the deploy, a play event and not a deploy event. An older game refuses that floor at once (`unexpected key`, D-JOIN), and an older oracle refuses it too (`extra_forbidden`).
- There is no instance setting. S1 and B1 are on main, both readers this writer needs already ship, and the lost is default-on behavior. It is independent of the #1125 writer stop (step 3 above).
- Migration `e9c4a7b2d815` adds the nullable `world_record.lost` column with no data step. It is a hard cutover: migrate, then route traffic.
- Rollback: once a floor carrying her is stored, rolling the oracle below this build is unsafe (stored floors are never edited).
- A mixed-version replica set is forbidden, as for the moves and the lean: an older replica's `reset_world` would not clear `world_record.lost`, so a stale descriptor could place a ghost lost on a re-turned rotation.

RFC 0019 A3 (#1096, D-RUMORCARRY and D-WANDER as proposed, not yet in ARCHITECTURE.md) is the second writer of `kind`: every base adventurer and kin persona the oracle generates carries `kind: "adventurer"`. A persona that carries a `kind` is a wanderer (the game's `WandererRoster.is_wanderer`), and the oracle backfills a persona iff the game does not wander it, so a wanderer is never replaced. A persona without `kind` (stored before A3, or a backfill replacement) is static, and D-NPC still backfills it.

- The gate. Every installed game build carries S1 (#1093), B1 (#1097) AND B2 (#1098) before this writer deploys, and every oracle instance carries S1. A build with B1 but without B2 accepts `kind` and stands the adventurer as a static NPC, while the oracle now never backfills it, which breaks the invariant above. It is a play-time writer with the same deploy gate as A2: it stamps `kind: "adventurer"` on every floor generated after the deploy that holds an adventurer, so a play event and not a deploy event. There is no instance setting (A2's precedent); S1, B1 and B2 are on main.
- Rollback: rolling the oracle below S1 is unsafe once a floor carrying `kind` is stored (a refusal, as above). Rolling to the A2 build is readable, since `PersonaKind` already has `adventurer`, but it re-enables the backfill of a stamped adventurer, replacing it with a kind-less static persona: a behavior regression, not a refusal. Stored floors are never edited, so a stamped `kind` stays.
- Empty `rumors`. Rumors follow their carriers: a floor with no adventurer or kin generates none, so a floor's `rumors` may be `[]` (the schema requires the key, not an item), and every rotation-zero floor holds none. Record rumors (`about: player`) are minted only on the floor that carries the lost, and only she holds them. A stored floor keeps the rumors it was built with.

## Ranks, encounters, spends, speed and name on a spawn (RFC 0021 S1)

Proposals D-RANK, D-ENCOUNTER, D-SPEND, D-FLOORPOINTS and D-POINTWRITER, not yet
in ARCHITECTURE.md. A hostile `spawn` may carry five optional keys, and a floor
one. S1 accepts, checks and preserves them. The oracle writes them (A1,
`oracle/isekai_oracle/floors/encounters.py`) under `ISEKAI_FLOOR_POINTS`, which
is off by default; see "What the oracle writes" below. The game keeps all five on
the body, set on every peer before it enters the tree (B1). `rank` sets how hard the
body presses, its rare reaction rates and what its defeat pays, and `speed` is applied
as written, ranked or not. `spends` is applied as no number, because the spawn's other
values already hold what it bought; `big_blow` arms the body's big blow (D-BIGBLOW). No
rule reads `encounter` or `name`, and `name` is not shown until B4.

- `encounter` is a non-empty string, the id of the group the entry belongs to.
- `rank` is `grunt`, `heavy`, `rare` or `unique`, worth 1, 2, 3 and 3 points a
  body. `rank` and `encounter` appear together or not at all.
- `spends` lists what those points bought, each `might`, `speed`, `guard` or
  `big_blow`. It needs a `rank` and has at most as many entries as the rank's
  points; `speed` may appear at most twice and `big_blow` at most once, while
  `might` and `guard` may repeat within the points. It may be empty or leave
  points unspent.
- `speed` is a finite number above 0. It needs no `rank`, and nothing checks it
  against `spends`.
- `name` is 1 to 40 characters, the bound a persona's name has. Only a `unique`
  carries one, and it need not.
- `point_total`, on the floor, is a whole number of at least 0: the sum over
  ranked spawns of the rank's points times `count`. An unranked spawn counts
  nothing. `0` is present, not absent.

All six are optional and never null, and no reader infers a missing one. A spawn
that is not `hostile` may carry none of the five. A floor without the six dumps
byte-identically to one written before they existed.

The schema states every rule but two. JSON Schema cannot compute the sum, and it
cannot say that a number is finite, so only the two readers check those. A wrong
sum is therefore schema-valid, no fixture carries one, and both suites reach it
by changing a valid document.

Refusals:

- Oracle, on one field: a null is a `value_error` at that field (`... must be
  omitted, not null`), an unknown rank or spend a `literal_error`, a speed of 0
  or below `greater_than`, a speed that is not finite `finite_number`, an empty
  or over-long string `string_too_short` or `string_too_long`, and a
  `point_total` that is negative or not whole `greater_than_equal` or `int_type`.
- Oracle, between fields: a `value_error` at `spawns.<i>` whose message names the
  rule. A wrong sum is `point_total_mismatch` on the floor itself.
- Game, on one field: `<where>.rank: <value> is not a legal value`,
  `<where>.spends[<n>]: <value> is not a legal value`,
  `<where>.speed: expected a finite number above 0`, and the generic string,
  array and integer messages.
- Game, between fields: `<where>: <key> rides only a hostile spawn`,
  `<where>: rank and encounter appear together or not at all`,
  `<where>: spends needs a rank`, `<where>: name rides only a unique spawn`,
  `<where>.spends: <n> on a <rank>, worth <points>`,
  `<where>.spends: <spend> bought <n> times, at most <cap>` and
  `floor.point_total: point_total_mismatch (states <n>, spawns sum to <n>)`.

The oracle's model is strict about `point_total`, as it is about `resilience`:
it refuses `7.0`, which the schema and the game accept.

The points and caps live in three places: `schema/floor.json`, the oracle's
`contract/floor.py` (`RANK_POINTS`, `SPEND_CAPS`) and the game's
`ContractFloorChecks`. `test_floor_point_pool.py` and
`test_contract_floor_points.gd` each tie their side's copy to the schema's.

### What the oracle writes (RFC 0021 A1, A2)

With `ISEKAI_FLOOR_POINTS` on, a newly generated floor spends a pool of points
on encounters instead of placing one pack in each chamber:

- Every hostile spawn has `count` 1 and carries `encounter`
  (`encounter:<floor>:<n>`), `rank`, `spends` and `speed`. Each of its rank's
  points is spent. A `unique` also carries `name`.
- An encounter has one room to itself, and a miniboss event's room has none.
- `point_total` is present on every floor except a boss floor, which has no
  hostile spawn and omits the key. It is below the floor's pool, after any
  `roster_mix` shift, on a floor too deep for its rooms; the oracle logs the
  difference as `floor_points_unplaced`.
- `might` is already in `strike_power` and in `attributes.str`, `guard` in
  `attributes.con`, and `speed` in `speed`. A reader applies the numbers and
  never adds a spend a second time. `big_blow` is in no number: it is only in
  `spends`.
- A ranked spawn carries `attributes` even when `ISEKAI_SPAWN_ATTRIBUTES` is
  `false`: its spends are bought onto a neutral block, 50 in each. `resist` and
  `blow_type` still follow `ISEKAI_SPAWN_ATTRIBUTES`.
- A rotation's `roster_mix` scales the floor's pool by `1 + shift`, rounded half
  up, once, before anything is placed. Encounter caps, rooms and every `count`
  are unscaled, so the number of bodies need not follow the shift's direction.
- At floor `d` at most `d + 2` hostiles are heavy, rare or unique, and at most
  `1 + floor(d / 2)` of those are rare or unique, shift or no shift (#1330). A
  body past a ceiling is written as grunts of the same points in the same
  encounter. The ceilings limit generation. They are not a validity rule: a floor
  stored above them is valid, and a reader accepts it.

### The point pool parity vectors

`fixtures/point_pool/01_tables.json` holds the constants both runtimes spend a
pool with: the oracle in `oracle/isekai_oracle/floors/encounters.py`, and the
game's offline generator in `game/floors/local_encounters.gd` (B3). A flat
directory with no schema, like the stat block's, held to the oracle by
`test_point_pool_parity.py` and to the game by `test_local_encounters.gd`. The
offline generator and the bundled floors write the fields with no setting to
turn them off, and offline there is no `roster_mix` and no world's answer. Its
keys:

- `_reason` — annotation, stripped by the loaders.
- `pool_base`, `pool_per_floor` — the pool: `pool_base + pool_per_floor * floor`.
- `encounter_caps`, `encounter_cap_deep` — the most points in one encounter: the
  first row whose `last_floor` is not below the floor, else the deep cap.
- `chip_min_points`, `chip_pressure`, `chip_opposing_con` — the reserved first
  encounter: its least points, and the pressure it must reach against that `con`.
- `rare_grunts_min`, `rare_grunts_max` — the grunts beside a rare.
- `non_grunt_cap_base`, `rare_cap_base`, `rare_cap_floors` — a floor's ceilings:
  `non_grunt_cap_base + floor` heavies, rares and uniques, of which
  `rare_cap_base + floor / rare_cap_floors`, rounded down, are rares or uniques.
- `bias_weight` — what the floor's biased mix weighs; each other mix weighs 1.
- `unique_chance` — how often a rare is a unique.
- `plain_strike` — an untrained player's strike, `{str, power, factor}`. A
  floor's expected strike is
  `power * factor * gap(str, min(100, attribute base))`, rounded down.
- `rank_strikes`, `hp_margin` — a body's hp:
  `hp_margin[0] * rank_strikes * expected_strike / hp_margin[1]`, rounded down.
- `rank_points`, `spend_caps` — copies of the schema's tables; `spend_order` —
  the order a draw lists the spends in.
- `might_str`, `might_strike_power`, `speed_base`, `speed_step`, `guard_con` —
  what a spend buys; `grunt_con_margin` — how far a grunt's `con` may stand
  above the floor's attribute base; `neutral_attribute` — a body with no block.
- `by_floor` — worked `{floor, pool, cap, non_grunt_cap, rare_cap, strike_power,
  con_base, expected_strike, hp_max}` rows; `con_base` is the floor's attribute
  base, held to 100, so the last two stop falling at floor 54.
- `ceiling_vectors` — authored `{name, floor, ranks, members}` floors. `ranks` is
  each encounter's drawn ranks in placement order; `members` is the ordinals each
  holds under the ceilings, one at or past the drawn count being a new grunt.

The draws are not in it: Python's do not port.

### Deploy order (D-POINTWRITER)

Every game applies the fields before anything writes them:

1. S1, this build, on every oracle instance. An older oracle refuses a stored
   floor carrying any of the six (`extra_forbidden`).
2. Then B1, B2 and B4 on every installed game build. An older game refuses the
   whole floor (`unexpected key`). A game with S1 alone is not enough: it accepts
   the floor and ignores the fields, so a rare would play at a grunt's pressure
   and pay.
3. Only then `ISEKAI_FLOOR_POINTS=true` on the oracle (A1, which has shipped the
   setting default off). Off, generation is byte-identical to before.

Offline and co-op have no oracle to wait for. A host sends its floor document to
the peers that join it, so every peer needs B1, B2 and B4 before any host runs
B3, the offline generator that writes the fields.

What a stored floor keeps:

- A floor stored before the setting is on carries no rank and plays as it does
  today. No reader adds one, and there is no migration.
- Turning the setting off changes future floors only. A floor stored with ranks
  keeps them, because a stored floor is never edited.

The point past which a rollback is unsafe is the first stored floor that carries
a rank. After it, rolling an oracle back below S1 makes that floor unreadable
there, and rolling a game back below B2 either refuses the floor (below S1) or
plays it without its ranks. Turning the setting off first does not help, because
the floor is already stored.

No `hello` capability is added: a floor is fetched over HTTP, not sent on the
link, so the order above is a procedure the operator follows, not a mechanism.

## Time in effects (RFC 0012 A6, D-TICKS)

D-TICKS (ARCHITECTURE.md): an effect's time is
counted in the acting body's own turns, never in milliseconds.

- `duration` (`common.json#/$defs/duration`) is `"instant"`, `"while"` or
  `{"turns": n}`: `n` a whole number from 1 to 100, no other key, never null.
  A bare integer is no longer a duration. The last build read one as
  milliseconds, so it is refused on its type rather than read as turns.
- A chain's `window_turns` (`effect.json#/$defs/chain_effect`) replaces
  `window_ms`: a whole number, minimum 1, counted the same way. `window_ms` is
  now an unknown key.
- The oracle clamps inside those bounds (`skills/clamps.py`, tuning proposals):
  `window_turns` 1..3 (`CHAIN_WINDOW_TURNS_CLAMP`) and a duration's `turns`
  1..10 (`DURATION_TURNS_CLAMP`). The contract's own bound is the wider 1..100.
- Stored skills convert once, in migration `a6d3f9c1b724`, at 700 ms to the
  turn, rounded up with a minimum of one: `max(1, ceil(ms / 700))`. A stored
  `duration: 0` becomes `{"turns": 1}`, so it stays timed.
- The game says `1 turn` for one and `N turns` otherwise.

### One cutover, no overlap

This is not a reader-first change. Each side rejects the other's old shape: a
new game refuses every old-oracle skill carrying a chain or a numeric
`duration`, and an old game refuses every new-oracle skill carrying a chain or
a timed `duration`. There is no overlap window and none is intended. Rebuild
the game and restart the oracle together. An installed older build (an Android
playtest client included) rejects chain and timed skills until it is rebuilt:
the game's validator fails the document, `OracleLink.receive_frame` logs a
`push_error`, and the grant or offer frame is not applied. The game still acks
the next frame it does accept, and an ack is cumulative, so an installed build
that does not list `grant_report` still lets the oracle count a grant it never
applied as delivered, and the oracle will not resend it until it restarts. A
game that lists `grant_report` (#786) reports that refusal (`outcome`
`refused`, `reason` `frame_invalid`), the oracle keeps the grant owed and
resends it complete at the next `hello`, at most 3 hello dispatches, and then
marks it undeliverable with one WARNING; see "Grant reports (#786)". What
remains is narrow and applies only to a build that predates `grant_report`: a
`grant` frame carries one skill, an `offer` frame carries up to three
candidates (one stale candidate costs the whole offer), and `refresh` carries
no skill documents. That is accepted. The A6 cutover itself adds no capability
member; `grant_report` (#786) is a separate, later one.

## Capabilities on hello (RFC 0012 proposal)

`hello.capabilities` is what the sender can read. It is optional and never
null: an array of the closed enum `$defs/capability`, exactly `shape_effect`,
`world_shaped`, `mined_motif`, `skill_proficiency`, `grant_report`,
`offer_entries`, `offer_upgrade` and `skill_xp`, with `minItems: 1` and
`uniqueItems: true`.
Absent is the only way to advertise nothing; an empty list is refused rather
than read as a second spelling of absent.

- Each side lists what it can read, never what it sends, with one exception,
  `grant_report` (below). The game lists `shape_effect`: it can read a `grant`
  or `offer` whose skill carries a `shape`. The oracle lists `world_shaped`: it
  can read that frame.
- The game also lists `mined_motif` (#781): it can read a `grant` carrying
  `motif`, the document of the skill's mined trigger.
- The game also lists `skill_proficiency` (#784): it can read a `refresh`
  carrying `skills`.
- The game also lists `grant_report` (#786): it will send a `grant_report` for
  every `grant` it is sent. This is the one member that says what a side sends
  rather than what it reads, because the oracle cannot learn that a game
  reports from anything else. The oracle does not list it back, and
  `LinkCapabilities.REQUIRES` has no line for it: an oracle that predates the
  member refuses the whole `hello` with `capability_unknown`, so a report never
  reaches an oracle that cannot read it.
- `offer_entries` (RFC 0015 S4): the game validates it, so it can read an
  `offer` carrying `evolve` or `fuse`, and a `grant` carrying `retires`, and it
  may send an `offer_choice` naming `evolve_id` or `fuse_ids`. The game lists it
  on its hello: B6 (#985) renders the entries and #1015 advertises it. Like the
  other readers it is not listed back,
  and `LinkCapabilities.REQUIRES` has no line for it; see "Evolve and fuse on
  the level-up offer" below. Its `evolve`, `fuse`, `evolve_id` and `fuse_ids`
  are deprecated by RFC 0017 D-OFFERGEN and still accepted; its `retires` is
  not, because the pick of an upgrade candidate uses it.
- `offer_upgrade` (RFC 0017 S1, proposal D-OFFERGEN, not yet in
  ARCHITECTURE.md): an `offer` whose candidates carry `upgrade`, an evolution
  or a fusion of held skills. Both validators accept it from S1, and the game
  lists it from B1 (#1066), the build that renders an upgrade candidate. It is a
  member of its own, not a widening of `offer_entries`: a build that already
  lists `offer_entries` and predates S1 cannot read `upgrade` and refuses the
  whole `offer` frame that carries one, so the oracle could not tell it from a
  build that can. Not listed back, no `REQUIRES` line; see "An offer candidate
  can be an upgrade" below.
- `skill_xp` (RFC 0017 A2, proposal D-SKILLXP, not yet in ARCHITECTURE.md): a
  `refresh` carrying `skill_xp`, the skill XP its `actor`'s body has earned
  toward its next offer and what that offer costs. Both validators accept the
  field from A2, and the game lists the member from B1 (#1066), the build
  that reads it. It is a member of its own because a build that predates it
  refuses the whole `refresh` frame that carries the key, its vitals and slots
  included. Not listed back, no `REQUIRES` line; see "Skill XP on refresh"
  below.
- The schema is direction-agnostic, like `run` and `account`: a member listed
  by a side that cannot use it is legal and meaningless.
- Each refusal names one case. The oracle model draws its own pydantic error
  type per case (`capabilities_null`, `capabilities_not_a_list`,
  `capabilities_empty`, `capability_unknown`, `capability_duplicate`); the
  game's check gives one message per case under the same names. A malformed
  field closes the socket with 1008, like any off-contract frame.

Handshake rule: the oracle puts `capabilities` in its reply `hello` only if
the game's `hello` carried the field. A game that sends it has a reader for
it, so it can read the oracle's; a game from before the field sends nothing
and gets a hello byte-identical to before.

Enforcement, per socket and per link session:

- Oracle (`oracle/isekai_oracle/api/link_capabilities.py`). Each connection
  holds what its game declared; each `hello` replaces it, and a new connection
  starts with nothing declared. A grant whose skill carries a shape, to a game
  that did not declare `shape_effect`, is withheld: never recorded as
  dispatched, so it stays owed in Postgres and is re-evaluated by every later
  send and by the next `hello`'s resend, and the ack and resend bookkeeping,
  which walks only dispatched grants, never waits on it. An offer candidate
  carrying a shape is dropped from its `offer`; an offer left with no
  candidate, `evolve` or `fuse` goes out with `candidates: []` and
  `exhausted: true`. A candidate-only offer is unchanged; a game that did not
  list `offer_entries` gets `evolve` and `fuse` stripped and `exhausted`
  recomputed on what remains. Each refusal logs
  `link_capability_withheld` once per `(surface, skill_id)` per socket and
  never closes.
- Oracle, the grant's mined document (`GameCapabilities.filter_grants`). A
  grant carrying a document goes to a game that declared `mined_motif`. To a
  game whose hello was processed without it, the document is stripped and the
  grant is sent anyway (not withheld like a `shape` grant). On a socket whose
  hello has not been processed, the grant is held (not recorded as
  dispatched) until it is. Each is logged by `link_capability_withheld`,
  surfaces `grant_motif` and `grant_motif_held`.
- Oracle, a refresh's `skills` (`GameCapabilities.filter_proficiencies`). It
  goes only to a game that declared `skill_proficiency`; any other game, before
  its first `hello` included, gets the same refresh without the field, or no
  frame at all when nothing else rides it. The skill rows are still read, so
  each withheld skill is logged by `link_capability_withheld`, surface
  `skill_proficiency`, once per skill per socket.
- Oracle, a refresh's `skill_xp` (`GameCapabilities.filter_skill_xp`, RFC 0017
  A2). It goes only to a game that declared `skill_xp`; any other game, before
  its first `hello` included, gets the same refresh without the field, or no
  frame at all when nothing else rides it. The report is still read, so the
  withhold is logged by `link_capability_withheld`, surface `skill_xp`, once
  per socket, with an empty `skill_id` and the first actor withheld.
- Game (`game/net/link_capabilities.gd`, `OracleLink._flush`). The game's hello
  always lists `shape_effect`, `mined_motif`, `skill_proficiency`,
  `grant_report`, `offer_entries`, `offer_upgrade` and `skill_xp`, in that order
  (`LinkCapabilities.ADVERTISED`, fixture 194). `offer_upgrade` and `skill_xp`
  are listed from B1 (#1066, RFC 0017): that build renders an upgrade candidate
  and reads a refresh's `skill_xp`. The S1 and A2 builds validated both and
  listed neither. There is no `placed` member.
  The oracle's list is taken from its `hello` and
  forgotten whenever the socket opens, drops or shuts down. A frame whose
  required capability (`LinkCapabilities.REQUIRES`, today `world_shaped` to
  `world_shaped`) the oracle has not listed on this socket is not written at
  the one transmit point, so a fresh frame and a replayed one are gated alike;
  it is counted as covered, a later cumulative ack prunes it, and the skip is
  printed once per seq. That includes a `world_shaped` buffered before the
  oracle's `hello` arrives and one replayed on a reconnect ahead of the new
  `hello`: it is a report, not state, so it is lost rather than deferred, since
  deferring would stall the game's own `hello` queued behind the replay.

Rolling deploy (a reader-first boundary, taken once):

- Order: the oracle on every instance first, then installed game builds. An
  older game against a newer oracle is safe, because the oracle never sends
  the field unprompted. A newer game against an older oracle is the one break:
  the older oracle refuses the unknown key (`extra="forbid"`) and closes with
  1008, and the game rebuilds a fresh `hello` on every connect, so it
  close-loops rather than recovering by retrying. The order prevents it; the
  bootstrap cannot be gated by the field it introduces, so the order is an
  operator procedure.
- Rollback rule: once any game build that sends `hello.capabilities` is
  installed, rolling the oracle back below this capability build, or running a
  mixed-version replica set, is forbidden. Rollback to oracle build X is
  allowed only if no installed game build that sends `hello.capabilities` is
  newer than X.
- The `shape_effect` gate is live once A7 (#695) is enabled: with
  `ISEKAI_SHAPE_EFFECTS` on, the model can invent a shape skill, and a grant or
  offer carrying one reaches only a game that listed `shape_effect`. A7 adds no
  filter of its own; it relies on this one, and its tests run it with the
  setting on. The `world_shaped` gate is live from B9 (#701, RFC 0012
  proposal): the game emits the frame from a `shape` effect, and A9 (#705)
  reads what the oracle folds from it. Roll the B9 game build out only after
  every oracle instance runs the A8 (#699) build: the closed capability enum
  has no member for A8, so an oracle built between #739 and A8 passes the gate
  but loses the counts. Tests prove both gates.
- `mined_motif` (#781) is a second reader-first member, and the same order and
  rollback rule apply: a game build that lists it, against an oracle that
  predates it, is refused with `capability_unknown` (1008) and close-loops.
  There is no migration; `mined_motif.document` already holds the documents.
- `skill_proficiency` (#784) is a third reader-first member, and the same order
  and rollback rule apply: a game build that lists it, against an oracle that
  predates it, is refused with `capability_unknown` (1008) and close-loops.
  Once any installed game build lists it, rolling the oracle back below this
  build, or running a mixed-version replica set, is forbidden; rollback to
  oracle build X is allowed only if no installed game build that lists
  `skill_proficiency` is newer than X. There is no migration.
- `grant_report` (#786) is a fourth reader-first member, and the same order and
  rollback rule apply: a game build that lists it, against an oracle that
  predates it, is refused with `capability_unknown` (1008) and close-loops.
  Once any installed game build lists it, rolling the oracle back below this
  build, or running a mixed-version replica set, is forbidden; rollback to
  oracle build X is allowed only if no installed game build that lists
  `grant_report` is newer than X. There is no migration.
- `offer_entries` (RFC 0015 S4) is a fifth reader-first member, and the same
  order and rollback rule apply: a game build that lists it, against an oracle
  that predates it, is refused with `capability_unknown` (1008) and close-loops.
  A game build lists it from #1015, so the rollback constraint is live once such
  a build is installed. Once any installed game build lists it, rolling the
  oracle back below this build, or running a mixed-version replica set, is
  forbidden; rollback to oracle build X is allowed only if no
  installed game build that lists `offer_entries` is newer than X. There is no
  migration.
- `offer_upgrade` (RFC 0017 S1) is a sixth reader-first member, and the same
  order and rollback rule apply: a game build that lists it (B1), against an
  oracle that predates S1, is refused with `capability_unknown` (1008) and
  close-loops. S1 lists it nowhere, so the rollback constraint is live once a
  B1 build is installed. Once any installed game build lists it, rolling the
  oracle back below S1, or running a mixed-version replica set, is forbidden.
  There is no migration.
- `skill_xp` (RFC 0017 A2) is a seventh reader-first member, and the order is a
  procedure for the member itself, as for `offer_upgrade`: (1) migration
  `e4a9c2f81b36`, then the A2 oracle on every instance (migrate, then route
  traffic); (2) installed game builds, in any order, since the oracle sends
  `skill_xp` only to a build that lists it; (3) a game build lists `skill_xp`
  from B1 (#1066), which carries the reader. A2 itself does not make the game
  list it. B1 builds on A2 and A4 (the offer it renders is A4's), so a B1 build
  against an oracle that predates A2 is refused with `capability_unknown` (1008) and close-loops. The
  oracle never sends the field to a build that did not list the member, so an
  older installed build never sees a key it would reject. Rollback rule: once
  any installed game build lists `skill_xp`, rolling the oracle back below A2,
  or running a mixed-version replica set, is forbidden. Rolling back the
  migration drops stored skill XP, and an older oracle ignores the column.

Every later gated frame or form is then mechanical:

1. Add the enum member in three places: `link_message.json`'s
   `$defs/capability`, the oracle's `Capability` literal
   (`contract/link_capability.py`), and the game's `LINK_CAPABILITIES`
   (`contract_link_checks.gd`), with valid and invalid fixtures.
2. Ship the readers first: the side that reads the new member lists it on its
   `hello` (the oracle's `ORACLE_ADVERTISES`, the game's
   `LinkCapabilities.ADVERTISED`), on every instance and installed build,
   before anything emits it.
3. Then the emitter gates on the peer's advertisement: an oracle-sent form
   through `skill_needs` in `api/link_capabilities.py`, a game-sent frame
   through one line in `LinkCapabilities.REQUIRES`. A grant-level document
   rather than a skill-level need, as `mined_motif`'s `grant.motif` is, is
   gated in `GameCapabilities.filter_grants`; a refresh field is gated in
   `GameCapabilities.filter_proficiencies` or `filter_skill_xp`.

A reporting member such as `grant_report` is the exception to steps 2 and 3:
the game lists it to say what it will send, the oracle does not list it back,
and there is no `REQUIRES` line, because the declaration itself is the gate.

### The grant's mined motif (#781)

`fixtures/grant_motif/` is a flat directory beside the document types that no
matrix judges, because JSON Schema cannot compare `motif.id` with
`skill.trigger`: the schema accepts its one file and both validators refuse it
by name (`grant_motif_id_mismatch`). `01_id_mismatch.json` is a whole `grant`
link frame, `68_grant_with_mined_motif.json` with `motif.id` changed, and its
only other key is `_reason`, an annotation stripped by both loaders.

### Skill proficiency on refresh (#784)

`refresh.skills` is the oracle's absolute proficiency of the skills the
refresh's `actor` holds: a list of `{id, proficiency}` objects, each
`proficiency` a percent in [0, 100], with `minItems: 1` (absent is how a refresh
carries none, so an empty list is refused), never null, and requiring `actor`.
It is never a delta, so a re-send is harmless and a lost frame is healed by the
next push or the next `hello`. The game applies it update-only: it sets each
listed skill it holds, leaves a held skill whose id is absent as it is, ignores
an id it does not hold with a warning and never adds one (a `grant` does that),
and a refresh never removes a skill. It compares each figure exactly, with no
tolerance, so a drained skill's first tiny figure off zero is applied.

Each id appears at most once in the list. JSON Schema's `uniqueItems` compares
whole objects, so it cannot say this; both validators refuse a repeat by name
(`skills_duplicate_id`). `fixtures/skills_duplicate_id/` is therefore a flat
directory beside the document types that no matrix judges, like
`grant_motif/`: its one file, `01_duplicate_id.json`, is a whole `refresh` link
frame naming `skill:tide-step` twice, which the schema accepts and both
validators refuse.

The oracle pushes it in three cases:

- after a credited fire, when a skill's displayed percent moved or the skill
  left zero, riding that event's reply (merged into the growth refresh when
  growth is due too). The leaving-zero clause exists because the game pays with
  any skill above zero (D-SACRIFICE) and a drained skill re-earns 0.5 only
  after dozens of fires;
- after a `panel_resolved` paid with a skill, following its ack, for a body the
  socket's `hello` names;
- on a `hello`, for each actor the hello names.

On the game side, when a push changes a figure for a downed body, the game
re-runs its afford-or-die check for that body (authority only), so a body whose
last payable skill was drained dies through the nothing-left door.

`fixtures/proficiency_percent/01_vectors.json` is the shared rounding vector:
the displayed percent is half away from zero, Godot's `roundi` and the oracle's
`round_half_away_from_zero`, and both sides assert every case, as D-GAP holds
the gap curve.

### Skill XP on refresh (RFC 0017 A2, proposal D-SKILLXP, not yet in ARCHITECTURE.md)

`refresh.skill_xp` is one optional, never-null object `{earned, required}`,
oracle to game, growth on one body, so it requires `actor`. Both keys are
required and no other key is legal; it carries no `ordinal` and no
`deepest_floor`.

- `earned` is the skill XP the body has accrued in its open run, a whole number
  of at least 0. It is not capped at `required` and can exceed it while no
  resolved offer has consumed it (`192_refresh_skill_xp_earned_over_required.json`).
  The oracle never resets it (a resolved offer, picked or declined, consumes the
  `required` in force when it opened), and the contract states no maximum. A crossing earns only when it banks (RFC 0017 A1) and its motif is
  new to the body in this run or its score is strictly greater than the body's
  best for that motif in this run; a repeat earns nothing.
- `required` is the skill XP the body's next offer costs, a whole number of at
  least 1: `skill_xp_required` (`fixtures/skill_xp/`) at the body's stored offer
  ordinal (a resolved offer advances it by one), the run's deepest floor and the
  world seed. It moves with the run's deepest floor, so it can differ between
  two frames of one run, and the game reads the latest one.
- Absolute and never a delta. Absent means the body has no open run, not zero.
  A growth refresh for a player with an open run always carries it; with
  nothing else to send it goes alone only when `earned` is above zero.
- A game opens an offer when `earned` is at least `required` (B1, #1066).
- Sent only to a game that listed `skill_xp`; see "Capabilities on hello" above
  for the gate, the deploy order and the rollback rule.
- A resolved offer, picked or declined, consumes `earned` (RFC 0017 A4, #1140): the
  oracle stamps `{offer_id, required}` in the body's stored state when an offer's
  rows are first made, and the resolution subtracts that `required` (clamped at 0),
  advances the ordinal and clears the record, so the next frame carries the new
  `earned` and the `required` at the advanced ordinal. A replay, an abandoned or
  superseded offer, a refusal and an offer with no candidates consume nothing. The
  wire shape is unchanged. Deploy order: an oracle that predates this build reads a
  state carrying the stored offer as unreadable and freezes that body's skill XP
  for the rest of the run, so once an `offer` record has been written, rolling the
  oracle back below this build, or running a mixed-version replica set, is
  forbidden.

### What an ack covers (#786)

An `ack` is a cumulative received watermark, not an applied one. A game that
refuses a frame (it fails `link_message` validation, so
`OracleLink.receive_frame` logs a `push_error` and returns before
`note_inbound`) still acks the next frame it accepts, and that ack covers the
refused frame's seq. So an `ack` never says a `grant` took effect. For a game
that listed `grant_report` on its latest `hello`, the oracle therefore never
counts a grant delivered because of an `ack` or a `hello`'s `last_ack`; only an
`applied` `grant_report` from a connection that hosts the grant's actor does.
For any other game, a socket that has sent no `hello` yet included, the `ack`
keeps today's meaning.

### Grant reports (#786)

`grant_report` (game to oracle) says what the game did with one `grant` frame:
`{actor, skill_id, grant_seq, outcome}`, plus `reason` exactly when `outcome`
is `refused` (never null). `grant_seq` is the oracle's own outbound `seq` of
the grant frame, not an ack watermark. `outcome` is `applied` (the game holds
the skill, a resend of a held skill included) or `refused`, with `reason`
`frame_invalid` (the frame failed validation), `apply_failed` (defensive) or
`motif_refused` (the skill applied but the game refused the mined motif
document, so its trigger is unresolved). The game sends one per grant frame,
only when it listed `grant_report`, and the oracle acks it like any other
game-to-oracle frame.

Matching. The oracle matches a report on `(actor, skill_id, grant_seq)` against
the dispatch it is still waiting on. An `applied` report from a connection that
hosts the actor settles a complete grant. A degraded dispatch (a stripped
document, or a `mined:` trigger with no stored row) stays owed even when
applied. A `refused` report keeps the grant owed, and the next `hello` resends
it complete, with its document, never stripped. A report that matches nothing
(a replay, a superseded dispatch, an oracle restart), one from a socket that
never listed `grant_report`, and one from a connection that does not host the
actor each change nothing and are logged at INFO (`link_grant_report_ignored`).

The cap. A grant that stays owed for a failure (`motif_stripped`,
`motif_unresolved`, `refused`, or `unreported`, a capable game's grant with no
report) is tracked per `(actor, skill_id)` and resent at `hello`, never on an
event, a pick reply or a poll `ack`. The cap bounds hello dispatches to a connection that hosts
the actor to 3 (`MAX_DEGRADED_HELLOS`): the grant is sent 3 times in total when
its first dispatch is at a hello, and 4 times when its first dispatch was on an
event reply. The next hello does not send it: the oracle marks it
undeliverable, logs `link_grant_undeliverable` once at WARNING and increments
`link_grants_undeliverable_total`, once per grant per process. The
`GrantedSkill` row stays stored, and no other grant is held behind it. An
undeliverable grant whose reason is `motif_stripped` or `motif_unresolved` is
sent again, complete, if its document later resolves; a `refused` or
`unreported` one is not sent again until the oracle restarts, because nothing
in a hello identifies a game build. A restart clears the tracking and resends
everything as a first dispatch, which is safe because the game applies a grant
idempotently by skill id.

Residuals. A grant dispatched before the socket's first `hello` has declared
nothing, so an `ack` settles it as before; in production that window is one
reconnect replay of buffered events. A game that predates `grant_report` keeps
today's behavior and its refusals stay uncounted. A reconnect replays unacked
reports ahead of the new `hello`; the oracle ignores them as `undeclared` and
the hello's resend is reported again, which costs one idempotent resend.

Prerequisite. Hello resend and ack release are limited to the actors a socket
hosts (#849, merged; see the paragraph on grant resend near the top of this
file), which is what makes the cap count only dispatches to a socket that can
answer.

### An offer candidate can be an upgrade (RFC 0017 S1, proposal D-OFFERGEN, not yet in ARCHITECTURE.md)

An `offer` candidate (`$defs/offer_candidate`) is a Skill with one optional
addition, `upgrade`: `{"kind": "evolve" | "fuse", "parents": [...]}`. Without
it the candidate is a new skill, exactly as before. With it the candidate is an
evolution or a fusion of held skills, generated, validated and balance-checked
like any other candidate.

- **Shape.** Both keys are required and neither is ever null; `upgrade` itself
  is optional and never null, and an unknown key is refused. An `evolve` names
  one parent, the skill it evolves from (the last id of the candidate's
  `lineage`); a `fuse` names an `[elder_id, younger_id]` pair, elder first, two
  distinct ids (`fuse_pair`, the last two ids of its `lineage`). Neither
  validator compares `parents` with the candidate's `id` or `lineage`, nor
  says they are held: qualification is the oracle's, recomputed at pick time.
- **Why a def of its own.** `skill.json` is closed (`additionalProperties:
  false`), and a `grant`'s skill, a stored skill and the model's reply are all
  Skill and none may carry `upgrade`. So `offer_candidate` restates skill's ten
  properties as `skill.json#/properties/<k>` references plus `upgrade`, with
  the same `required` list, and parity tests on both sides pin it to
  `skill.json`. `grant.skill` stays `skill.json`, so a grant refuses `upgrade`
  (`190_grant_skill_with_upgrade.json`). The oracle model is
  `link_offer.OfferCandidate`, a `Skill` subclass; the game's check is
  `ContractOfferChecks.validate_candidate`.
- **The pick** is an ordinary `offer_choice` `skill_id`; nothing is added on
  the pick side. Nothing is removed when the offer is sent or shown. An evolve
  upgrade pick replaces its parent: the `grant` that answers it carries
  `retires` with exactly that one id (`171_grant_retires_evolve_parent.json`). A
  fuse upgrade pick replaces both parents, `retires` carrying the pair, as a
  fuse does today. Retirement is atomic with the grant.
- **`exhausted`** still means no candidate (and, while they are accepted, no
  bare entry). An upgrade is a candidate, so it shares the cap of three and an
  upgrade-only offer has `exhausted: false`.
- **The passive mid-fight evolution route replaces its parent** since RFC 0017
  A4 (#1064, the operator's resolution R1): the grant carries a one-id
  `retires`, the shape of fixture 171, and is withheld, never stripped, from a
  game that did not list `offer_entries`. Fixture 171's `_reason` text said
  otherwise and B1 (#1066) updated it; fixture 04 carries no `_reason`, so it is
  the plain no-`retires` grant and needed no edit.
- **Capability.** `upgrade` is gated by its own member, `offer_upgrade`, not by
  widening `offer_entries`: a build that already lists `offer_entries` and
  predates S1 refuses the whole `offer` frame carrying an `upgrade`, so the
  oracle could not tell the two apart. Because the answering grant carries
  `retires`, which only a game that listed `offer_entries` is sent, A4 emits an
  `upgrade` only to a game that listed both `offer_upgrade` and
  `offer_entries`. The schema does not couple the two members on the hello.
- **An older game build.** A pre-B1 game, including every build that already
  lists `offer_entries`, never lists `offer_upgrade`, so it is never sent an
  `upgrade`. If one reached such a build anyway (an oracle that ignored the
  gate), the build validates strictly and refuses the whole offer frame
  (`unexpected key upgrade`): no ack, no `offer_received`, the oracle never
  learns, the menu falls to the canned upgrades at `LISTENING_DEADLINE_MS` (60
  s, `game/run/run_level_up.gd`), and the plain candidates of that offer are
  lost too.
- **Who does what.** A4 emits and gates in `filter_candidates`; B1 lists and
  renders; S1 emits and lists nothing. The oracle's `ORACLE_ADVERTISES` never
  lists `offer_upgrade` (the oracle never reads an `offer`), and the game's
  `LinkCapabilities.ADVERTISED` lists it from B1 (#1066).

Deploy order:

1. S1 on every oracle instance and installed game build: validators and the
   new enum member on both sides, nothing emitting or listing. Safe in any
   order; the standing rule is oracle first.
2. B1 game build, which lists `offer_upgrade`. It must follow step 1 on every
   oracle instance: a game that lists `offer_upgrade` against an oracle that
   predates S1 is refused with `capability_unknown` (1008) and close-loops.
3. A4 oracle emits `upgrade`, gated per candidate by `filter_candidates` on the
   socket's declared capabilities (shipped, RFC 0017 A4). No operator ordering
   between B1 and A4 is needed: a build that cannot read `upgrade` never lists
   the member.

Rollback rule: once any installed game build lists `offer_upgrade`, rolling the
oracle back below S1, or running a mixed-version replica set, is forbidden (the
older oracle refuses the hello). The live hazard is a game rolled back below B1
after A4 has emitted: that build stops listing `offer_upgrade` on its next
`hello`, so A4's per-candidate filter must withhold upgrades at send time,
including a stored offer re-sent after a reconnect. A pick already queued as an
upgrade is the same procedure as a reverted `offer_entries` build: the oracle
has retired the parents and still owes the child, which is withheld until a
build that lists `offer_entries` connects. An older oracle never reads an
`offer`, so no oracle-side answer is needed.

A4 hand-off notes, resolved by RFC 0017 A4:

- A one-id `grant.retires` is legal on the wire, and the oracle's send path
  `link_connection._declares_offer_entries` now asks the capability filter
  with one id as an evolve entry and two as a fuse pair.
- The "both `offer_upgrade` and `offer_entries`" emission rule is
  `GameCapabilities.reads_upgrades`. It gates the offer at request time (a
  socket that does not read upgrades gets the pre-A4 shape), at send time
  (`filter_candidates` drops an upgrade candidate, surface `offer_upgrade`,
  `needs` the first member missing), and at pick time (a `skill_id` pick of an
  upgrade from such a socket is refused as `not_declared`).

The bare `evolve`/`fuse` entries and the `evolve_id`/`fuse_ids` fields are
deprecated, not removed. A4 sends them only to a socket that does not read
upgrades, and a legacy bare `evolve_id` pick still keeps its parent (R4).
Removal is a follow-up ticket, filed once A4 and B1 land.

### Evolve and fuse on the level-up offer (RFC 0015 S4, proposals D-EVOLVEPICK and D-FUSE, not yet in ARCHITECTURE.md)

Deprecated, not removed (RFC 0017 D-OFFERGEN): an `upgrade` candidate replaces
the bare `evolve` and `fuse` entries and the `evolve_id` and `fuse_ids` picks
below. Both validators still accept them and the oracle still sends them to a
game that listed `offer_entries` but not `offer_upgrade`; since A4 a game that
lists both gets upgrade candidates instead, and B1 stops reading them. `grant.retires` is not deprecated.

The level-up menu may offer a held skill to evolve and a held pair to fuse
beside the candidates. S4 is the contract and the readers. A4 is the oracle
emitting `evolve` and acting on an `evolve_id` pick; A5 is the oracle emitting
`fuse` and `retires` and acting on a `fuse_ids` pick. B6 (#985) renders an
evolve-only or fuse-only offer, and emission has no setting to hold it back:
what limits it is the capability filter. A game that has not declared
`offer_entries` is sent no entry (and an `exhausted` recomputed from what is
left), and this game declares it (#1015).

The game lists `offer_entries` on its hello: B6 renders the entries and #1015
advertises the capability, so evolve and fuse entries reach it. For any game
that does not list it, the oracle's filter
(`GameCapabilities.filter_candidates`) still strips `evolve` and `fuse` and
recomputes `exhausted`.

**The offer.** `offer` gains two optional keys, absent and never null, omitted
when empty (an empty list is refused). `evolve` is a list of qualifying held
skill ids with no repeat; `fuse` is a list of pairs `[elder_id, younger_id]`,
elder first, each exactly two distinct ids, with no repeated pair (the same
pair in reverse order is not a repeat). Each list holds at most three entries,
the candidates cap (`MAX_OFFER_CANDIDATES`; the game's constant matches).
Qualification, a usage gate on proficiency for `evolve` and a count for `fuse`,
is the oracle's tuning, not the contract's. An offer carrying neither key is the
frame it always was.

**`exhausted`.** It is true exactly when `candidates`, `evolve` and `fuse` are
all empty or absent. An offer with no candidate but an entry is valid with
`candidates: []` and `exhausted: false` (`candidates` stays required). The
oracle holds the rule in one function, `link_offer.offer_exhausted`; the schema
states it as two `if`/`then` clauses and the game's validator as one check. The
game's canned fallback (`run_level_up.gd`) is B6's.

**The pick.** `offer_choice` is exactly one of four outcomes: `skill_id` (a
candidate), `evolve_id` (one listed `evolve` skill), `fuse_ids` (`[elder_id,
younger_id]`, one listed pair) or `declined`. None or two is refused on both
sides. `declined: false` beside a pick key is redundant and stays valid, since
the game sends it today; `declined: false` alone names nothing and is refused.
The pick of `evolve_id` carries the skill itself, so the second choice of
D-EVOLVEPICK is the player's, made in the menu.

**Where the entries live, and refusal.** The oracle emits `evolve` for up to
three held skills at or above its usage gate, strongest first, and keeps a
small bounded in-process record of the `evolve` entries it issued for each
`offer_id`: set when the offer is marked ready, consumed whole by the first
accepted evolve pick. Eligibility is still recomputed at pick time, from the
same definition the offer listed from; the record only binds the pick to an
issued offer, so a pick for an offer that was never issued, was already
consumed, or whose entry was not listed is refused. A refusal is the logged
no-op (`offer_choice_unknown_skill`) and the game's canned fallback, never an
error frame. The record is not persisted: one oracle process serves one world
(D-WHEEL), and a restart loses it, so a pick in flight across a restart takes
the canned fallback. Choosing an entry is the one pick, and the unchosen
candidates are retired as the existing `losers` loop retires them. The child is
granted and the parent is kept and stamped `evolved_at`, as the pre-A4 passive
route did (since RFC 0017 A4 the passive route replaces its parent; this legacy
pick does not, R4). A4 adds no table and no migration. A5 (RFC 0015, proposal D-FUSE) emits
`fuse` and acts on a `fuse_ids` pick the same way: the pick is bound to the same
issued record, so a pick for an offer that was never issued, was already consumed,
or whose pair was not listed is refused, and the record is lost on a restart
exactly as for an evolve. A5 adds one table (`skill_pair_count`) and one nullable
column (`invention_job.second_parent_skill_id`) on the oracle side, and no contract
fixture or schema. The pair's count is incremented from the credited events only,
by three signals (the fired skills of one resolution, an infused type, a chain link
read from the persisted event window), and an offer lists a pair at its gate
(`FUSE_PAIR_COUNT`, tuning). The refusal log `offer_choice_unknown_skill` carries
`skill_id`, which is `None` for an evolve or fuse pick, and names the pick:
`evolve_id` or `fuse_ids`, and a `reason` (`no_such_skill`, `not_hosted`,
`withheld_actor`, `not_qualifying` or `not_issued`; a fuse pick adds `not_declared`,
for a game that did not declare `offer_entries`). A fuse entry's key in
`link_capability_withheld` is the composite `"elder+younger"` string, carried
in that log's `skill_id` field.

**Two parents in `lineage`.** An evolved skill's `lineage` is its parent's own
`lineage` then the parent's id. A fused skill's is the elder parent's own
`lineage`, then the elder's id, then the younger's id: the last two ids are the
two parents, elder then younger. `skill.json` caps nothing, so two parents
already validate; only its description changed, and the invention prompt does
not move (descriptions are stripped from the model's schema and `lineage` is
pipeline-owned). `skill/valid/02_with_lineage.json` holds two ids of ancestry,
and the fused child embedded in `link_message/valid/138_grant_retires_both_parents.json`
holds two held parents. The readers that take the last `lineage` id as the sole
parent are A5's and B6's to adapt, and S4 edits none of them:
`skill_service.py:186`, `invention/service.py:917,1129,1486`,
`link_connection.py:214`, `export_calls.py:280`, `evaluation.py:486`, the
viewer's `store.ts:86` and the game's `skill_readout.gd:136-142`. A5 adapted
the oracle's: the lineage tree places a fused child under both parents (from the
granted job row), the job and the export carry an explicit budget depth, and
`link_connection.py:214` needed no change (a fused child's lineage is non-empty).
The viewer's and the game's readers are adapted by #1008: the viewer's
`store.ts` reads a live fuse structurally from the lineage tail, places the
fused child under both parents and drops both retired parents, as the reseeded
tree does; the game's `skill_readout.gd` reads a fuse as the pair fused and
names both parents in its notice.

**The owed grant rides the poll `ack` (#1014).** An evolve or fuse pick queues
a model job and its reply is only the `ack`; the child is granted when the job
lands, after that reply has gone. While its menu waits the game sends nothing
but a poll `ack`, so an `ack` now also carries any grant owed to a hosted actor,
once, after the `offer` and `offer_status` frames it already drained, in that
order. The `ack`'s watermark is applied before the grant is sent, so it cannot
settle the grant it caused. A replayed `ack` sends nothing: a dispatched grant
is confirmed only by a later ack covering its seq, and a grant the game has not
declared `offer_entries` for is still withheld. No contract, capability or
schema change: the grant is an ordinary `grant` frame, and an older oracle
delivers it on the next `event` or `hello`.

**Retiring the parents: `grant.retires`.** A refresh's `skills` is update-only
and never removes (#784), and the only removals today (`death`'s keep list) are
derived from a `death` frame, so the link had no way to take a skill away. An
evolve picked through a bare `evolve` entry keeps its parent: the child is
granted, the parent is kept and stamped `evolved_at` (R4). Since RFC 0017 A4 the
passive mid-fight evolution replaces its parent through a one-id `retires`. The pick of an evolve upgrade candidate (RFC 0017 S1, "An
offer candidate can be an upgrade" above) replaces its parent instead, through a
one-id `retires`. A fuse replaces both parents, and `grant` carries
that: an optional `retires`, absent and never null, of one or two unique skill
ids the game removes from `actor`'s ledger with the grant. It rides the grant
because that is the one frame that already carries the child and is resent until
reported, so the removal is atomic with the arrival and idempotent on a resend
(an id the actor does not hold is ignored). B6 applies the grant first, then
removes the listed ids, and never removes the child: the contract refuses a
`retires` naming the grant's own `skill.id` (`grant_retires_self`). JSON Schema
cannot compare two fields, so `fixtures/grant_retires_self/` is a third flat
directory beside `grant_motif/` and `skills_duplicate_id/`, whose one file,
`01_names_the_child.json`, is a whole `grant` frame the schema accepts and both
validators refuse by name. A game without the member never receives a fuse
entry, so it never owes a fuse grant; one that received `retires` anyway would
refuse the whole frame as an unknown key and report `frame_invalid`. A producer
of `retires` (A5) must withhold the grant from a game that has not declared
`offer_entries`, never strip the field: stripping would leave the parents
orphaned in the ledger. A5 is that producer and builds the filter: the oracle
derives `retires` from the granted fusion job on every send, so a `hello` resend
carries it every time, and `send_grants` withholds the grant (it is never recorded
as dispatched, so it stays owed) from a game that did not declare the member. The
withhold is logged as the capability filter's own `link_capability_withheld` line,
once per socket per pair. Procedure, not mechanism: a game that reconnects from a
build that no longer declares `offer_entries` after a fuse or evolve was picked keeps the
parents and is never sent the child. The oracle has already deleted the
parents and still owes the child, which stays withheld (never stripped) until a
build that declares `offer_entries` connects. The same capability is read at pick
time, so a fuse pick from a game that did not declare it is refused before anything
is deleted. The game now declares `offer_entries` (#1015), so a fuse's `retires`
grant reaches it; the oracle still withholds that grant from any build that does
not declare it. Reverting the game build after any fuse pick therefore leaves the
fused child withheld: the oracle has already deleted both parents and still owes
the child, which is delivered only once a build that declares `offer_entries`
connects. A game revert is not a safe way to disable the feature, and no switch,
setting or flag exists for it, so the live evolve and fuse round trip is the gate
before a build that lists the member ships.

**Deploy.** The member is gated and reader-first like the earlier ones: the
oracle on every instance first, then game builds. A game that lists
`offer_entries` against an older oracle is refused with `capability_unknown`
(1008) and close-loops. The rollback rule is the one above, and there is no
migration. `GameCapabilities.filter_candidates` strips `evolve` and `fuse` for
a game that did not list the member, logs `link_capability_withheld` once per
entry per socket (surface `offer_entries`), and recomputes `exhausted` on what
remains, so an offer left with only entries goes out exhausted.

### Placed attributes (RFC 0017 S3, proposal D-PLACED, not yet in ARCHITECTURE.md)

RFC 0017 (`docs/rfcs/0017-the-one-door.md`, S3) proposes that a player can
spend the points a level-up awards on an attribute. The decision text is
inlined here so a reader without the RFC can follow it. This is a proposal, not
a standing id: D-PLACED is not in ARCHITECTURE.md yet. S3 is the contract seam
only. The layer is derived from use, plus the points the player places, on a
separate layer beside the use-derived one. A later oracle-proposed placement
writes the same layer. The summing on the neutral scale, the per-attribute cap,
and decay at the use-derived rate are A3's (#1063), and the oracle now applies
them.

Fields and direction:

- `refresh.placed`, oracle to game. An optional, never-null object beside
  `attributes`, not nested in `vitals`. It names all six attributes together
  (`dex`, `str`, `wis`, `cha`, `con`, `lck`), each a whole number from 0 to the
  ceiling. It reports the placed layer alone; absent means no placed layer, not
  all zero. It requires `actor` (`dependentRequired`), as the other growth
  keys do.
- `placement`, game to oracle, a new frame type. `actor` names the body, as
  every link frame does (the ticket's "body" is not a second spelling).
  `attribute` is one of the six. `points` is a whole number from 1 to the
  ceiling. `level_up_ordinal` is which of the body's level-ups awarded the
  points, counting from 1, as `downing_ordinal` does. `epoch` is optional
  and never null: the sending game process's own link epoch (#335), as on
  `death`. Absent means a game from before the field.

The ceiling is 20, an E1 placeholder (E1, #989, sets the real value). It is not
a product ruling. It has three mirrors, one value: the schema's `placed_points`
maximum and the placement `points` maximum, `link_placed.PLACED_CEILING` on the
oracle, and `ContractAttributeChecks.PLACED_CEILING` on the game. A retune
edits all of them in one change. The two game message tokens
(`placement_points_outside_range` and `placed_outside_range`) carry no number,
so a retune does not touch them.

What S3 refuses, and what A3 owns:

- S3 refuses what one frame can show: a `points` past the ceiling, a `points`
  of 0 or less, an unknown attribute, a `level_up_ordinal` below 1, a fractional
  value, a `placed` value past the ceiling or below 0, a `placed` missing an
  attribute or carrying an extra one, a `placed` that is null, and a `placed`
  without an `actor`.
- A3 refuses what needs oracle state: the cumulative per-attribute total over
  the ceiling (`over_ceiling`) and points past the body's unspent balance
  (`past_unspent`, body-wide: one level-up's award per ordinal up to the
  highest claimed this life, minus everything spent this life on any of the
  six). It also refuses a non-player sender (`not_a_player`) and a placement
  whose body ended between its read and its write (`body_moved`). Refusal
  reasons are logged by the oracle (`placement_refused`) and never sent on
  the wire: the game learns of a refusal only from the absolute `refresh` the
  oracle pushes after every placement's ack, applied, refused or replayed.
  Ordinals are per life and not strictly increasing: a late or out-of-order
  ordinal is accepted while the balance allows it. A resent frame (same
  content, `seq` and `epoch`) is a duplicate and applies nothing.

Deploy order, per field. The order is S3 (both halves), then the A3 oracle,
then the B2 game. B2 (#1067) lists A3 (#1063) under Dependencies, and A3 depends
on S3, so the ticket graph enforces it. The A3 oracle stays a stated
precondition for any game build that sends `placement`.

- `refresh.placed` flows oracle to game. `ContractLinkChecks` rejects unknown
  keys, so a game build carrying S3's validator must ship before any oracle
  that sets `placed`.
- `placement` flows game to oracle. `LINK_MESSAGE_ADAPTER` is a closed
  discriminated union, so an older oracle closes the socket with 1008 on an
  unknown `type`, and a game's fresh `hello` then close-loops. S3's oracle must
  be on every instance before any game build that sends `placement`.
- From A3 the oracle applies `placement`. A `placement` that reaches an
  S3-only oracle is still logged and dropped as `link_unexpected_frame`, which
  is why A3 must be on every instance before B2 sends one. A death zeroes the
  body's unspent balance and decays its placed points on all six attributes
  at the use-derived rate (the proficiency a vital pool loses, through the
  neutral scale's slope); placed points carry over a death, decayed, and a
  keep-nothing death's next body starts with no layer (absent `placed`).
- `placement.epoch` flows game to oracle, reader-first, as `death.epoch` did
  (#335). The A3 oracle must be on every instance before any game build that
  stamps `epoch` on a `placement`: an older oracle refuses the unknown key
  (`extra="forbid"`) and closes 1008, and the game's `LinkBuffer` replays an
  unacked frame ahead of the next `hello`, so a game that stamps it against an
  older oracle close-loops. An absent `epoch` keeps the old replay key, so a
  game from before the field works against this oracle. There is no
  `hello.capabilities` member and no gate, for the reason given below for the
  frame itself. Rollback: do not roll the oracle below this build once a game
  build that stamps `epoch` is installed.
- B2 (#1067) places the points on the build screen, outside a fight; with no
  oracle the screen shows the numbers and says placing needs the game server,
  and nothing is applied locally. It does the three things this frame asked of
  it:
  - `epoch` is stamped on every `placement`, the game process's own link epoch
    and the same value on every resend, as `death` does, so a restarted game
    whose `seq` restarts at 1 does not alias an earlier placement.
  - Buffered `placement` frames and the in-flight record for a body are dropped
    when the body dies or leaves, and a layer read before the death is acked is
    ignored (the oracle acks the death only after applying it), so a frame
    resent after a rebirth in the same game process cannot be applied to the new
    life: the epoch names a process, not a life.
  - A reborn body is a fresh layer: its layer is cleared at the death settle,
    and the first layer it reports afterwards is adopted as its baseline with no
    spend.

  `level_up_ordinal` is each body's own count of level-ups since its own last
  death, kept per body on the authority (`RunState.attribute_points`,
  `{ordinal, unspent}`); the game clears that entry in the per-body death settle
  (`GameOverFlow._settle_one_death`) and when the body leaves. The game's
  run-wide `level` resets only with the run (a solo death ends it); in co-op it
  continues when one body dies and is reborn in place.

  The game sends one point per `placement` and moves its own ledger only by
  observed growth of the `placed` layer a refresh reports, never at send time:
  a refusal is silent on the wire, so the game cannot tell it from a lost
  answer, and a point cannot be refunded. A second `placement` for a body is
  therefore refused until the outcome of the earlier one is seen: while the
  frame is unacked, and after an ack until the answering refresh arrives or a
  short bound ends. The oracle leg has a wall-clock bound before the ack (10 s)
  and a shorter one after it (1 s), and a refresh that arrives later still
  reconciles by growth since the stored layer.
- Rollout: the A3 oracle must be on every instance before this game build,
  which is the first to send `placement`.
- Rollback: do not roll the oracle below S3 once a game build that sends
  `placement` is installed. Do not roll a game build below S3 once an oracle
  that sets `placed` is live.

There is no `hello.capabilities` member for this frame type, and no gate. The
`body_max_bonus` field is the no-flag precedent. The nearest frame-type
precedent, `world_shaped`, is capability-gated, and `placement` is not, because
the sequence S3, A3, B2 is held by B2's dependency on A3, so no sender can
be built out of sequence. A flag would only guard a sender that cannot be sequenced.

## Shipped data

Two directories beside the schema hold data both processes read rather than
documents they exchange (`marks/` is a third, below). `motifs/shipped.json` is exported from the oracle's
motif YAML and drift-tested there (D-MOTIF). `origins/shipped.json` is the First
Loan's offer (RFC 0003 D-LOAN): six leanings, plus six borrowed rites that are
whole Skill documents and are validated as such by both sides. Neither is a
fixture, so neither is judged by the matrix below on its own —
`fixtures/skill/valid/05_lent.json` is one lent rite copied in so the authored
shape is judged by both validators. `marks/shipped.json` is the verb marks (see
"Verb marks" below), and `fixtures/marks/valid/01_shipped.json` is a byte copy
of it for the same reason.

`game/contract/` is the bundled runtime mirror of the payload an exported game
needs. Keep it synchronized with `scripts/sync-game-contract.sh`; CI diffs it.

## Verb marks (RFC 0018 S1, proposal D-MARKS, not yet in ARCHITECTURE.md)

`marks/shipped.json` holds the mark drawn for each of the thirteen verbs, the
two modifier marks and a fallback, as data; `schema/marks.json` is its schema.
**A mark is drawn from this data by every client and is never an image.** The
document is `{verbs, modifiers, fallback}`:

- `verbs` holds exactly one mark for each key of `common.json#/$defs/verb`, and
  no other key. JSON Schema cannot key an object by an enum, so the schema lists
  the thirteen out and a test in each suite pins them to `common.json`.
- `modifiers` holds exactly `count` and `condition`, the two marks that qualify
  a verb mark. The set is closed.
- `fallback` is the mark drawn for a verb a client cannot place. It is not a
  fourteenth verb mark and none of the other fifteen marks is it. P1 drew no
  fallback; the question-mark figure here is S1's, one array to redraw (the
  document, its fixture copy and the bundled mirror).

A mark is an array of at least one stroke, painted in order. A stroke is one of
three kinds, a closed set, each object closed to its own keys:

- `line`: `{kind, points}`, a polyline of at least two `[x, y]` points.
- `arc`: `{kind, center, radius, from, to}`, swept linearly from `from` to `to`.
- `dot`: `{kind, center, radius}`, a filled dot.

Units: the unit box, x right and y down, so a mark scales to any size. Angles
are degrees measured from +x with y pointing down, as Godot's `draw_arc` reads
them, in [-360, 360]; an arc from 90 to -90 passes through 0, the right-hand
half. A stroke carries no width and no ink: those belong to the renderer, so a
`width` key is refused. The computed marks (jump, soothe) are baked as polylines
sampled to four decimals, so no client re-derives a curve.

The unit-square rule has two parts and each is enforced in a different place.
Every defining number is in [0, 1] (a radius is above 0 and at most 0.5), and the
schema, the oracle's model and the game's validator each refuse a number outside
it, a boolean or a string. The stricter part, that a circle's whole extent
(`center ± radius`) stays inside the box, compares two fields, which JSON Schema
cannot, and enforcing it in only the two hand-written validators would let the
schema and the model disagree on a fixture. So it is held by a test over
`marks/shipped.json` on each side (`test_marks.py`, `test_contract_marks.gd`),
and no fixture violates it.

`fixtures/marks/` is judged by the existing matrix like any document type, so
the `contract` job needs no new step. `valid/01_shipped.json` is a byte copy of
`marks/shipped.json` (the precedent is `fixtures/skill/valid/05_lent.json`), a
test on each side asserts the two are identical, and so the matrix judging the
fixture judges the document. `_`-prefixed keys are annotations and are stripped
before validating, as everywhere. `marks/shipped.json` is also in the bundled
runtime mirror, so an exported client reads it without a checkout. S1 adds no
reader: the renderer is a later ticket (B1), and the marks are read-only data
until it lands. Nothing is on the link, so there is no capability member and no
deploy order beyond the usual one: the document is new, no stored document
carries it and no older build reads it.

## The death-to-refresh pair (#587)

`fixtures/death_to_refresh/` holds two scenarios of one bought slot, from the
death the game reports to the refresh the oracle answers with:
`01_buy_refused.json` (the skills not kept are worth less than the price, so
the oracle refuses with `slot_unaffordable` and `held` stays 2) and
`02_buy_accepted.json` (they cover it, so `held` rises to 3). The game learns
which happened only from `held` (RFC 0011 A2, #567): it forgets the
ids named at index `held` or later (`SkillLedger.trim_keep`), which mirrors the
oracle's own fallback (`decide_keep`'s `named[:slots]`) rather than reading a
kept set off the wire. The pair pins the two sides together.

Each file is one scenario, and its keys are declared here rather than by a
schema:

- `_reason` — annotation, stripped by both loaders.
- `skills` — `{id: proficiency}`, every skill the body holds, in grant order.
- `body` — `{slots, unlocked, last_seen_floor}`, the body before the death.
- `death` — the whole `death` link frame the game sends. It carries
  `overkill` and `verb` like every death fixture and every death the game
  sends (RFC 0013 S1 and B2, the `death` paragraphs above).
- `refresh` — the whole `refresh` link frame the oracle sends after the ack.
- `kept` — the ids the oracle kept, in named order. It is the one stated
  expectation both sides assert; neither recomputes it from `named` and
  `held`, which would repeat the rule under test.

The pair is evidence pinning today's behavior, not the rule. The rule is D-KEEP
(RFC 0011 A2) and the `death` paragraph above.

No matrix judges the directory. It is not a document type and has no schema;
both matrices walk the document types' `valid` and `invalid` directories only,
and `scripts/sync-game-contract.sh` does not copy it into `game/contract/`. Each
side's validators still judge the two embedded frames, in three readers:

- `oracle/isekai_oracle/tests/unit/domain/test_skill_keep_golden.py` —
  `decide_keep` keeps exactly `kept` and reports exactly the refresh's `held`.
- `TestGoldenDeathToRefresh` in
  `oracle/isekai_oracle/tests/integration/test_link_slots.py` — the real link
  answers the death with exactly the scenario's refresh payload and leaves
  exactly `kept`, each at its prior proficiency.
- `game/tests/test_slot_refusal_golden.gd` — delivers the refresh and asserts
  both what `trim_keep` alone leaves and the settled ledger after
  `SkillLedger.keep_only`: each is the oracle's `kept`.

Both sides name the two files rather than globbing, and each has a guard test
that the directory holds exactly those two. A retune of `SLOT_PRICE_*`, a change
to `decide_keep`'s refusal rule, or a change to `SkillLedger.trim_keep` updates
this directory in the same change.

This pair is the one slot-price golden: its refreshes carry `next_price` as
literals (40.0 in `01_buy_refused.json`, 80.0 in `02_buy_accepted.json`) that
`TestGoldenDeathToRefresh` holds the real link to, and
`test_skill_keep_golden.py` pins `decide_keep`'s price to
`slot_price(scenario.slots)` over the same scenarios.
`fixtures/link_message/valid/54_refresh_with_slots.json` is a shape example,
not a price golden: its 40 shows where `slots` sits in a refresh and the types
of its keys, and nothing ties it to `slot_price`, so a retune of `SLOT_PRICE_*`
edits this directory and does not need to edit fixture 54.

## The gap curve vectors (RFC 0012 A1, D-GAP)

`fixtures/gap_curve/01_vectors.json` holds the golden points of the one gap
curve: the logistic of `(actor - opposition) / scale`, which perception,
interaction and shaping share (RFC 0012 D-GAP). Like the death-to-refresh pair
it is a flat directory with no schema, and its keys are declared here:

- `_reason` — annotation, stripped by the loaders.
- `scale` — the `GAP_SCALE` the values were generated at. The oracle's test
  fails if this differs from `balance/gap.py`, so a retune cannot pass against
  stale vectors.
- `tolerance` — the bound a twin must meet, `1e-9`: transcendentals differ in
  the last bits between libms.
- `decimals` — how far each expected `gap` was rounded, `12`.
- `vectors` — `{actor, opposition, gap}` objects, one per line, attributes as
  floats on the 0..100 scale. Equal pairs expect exactly 0.5, and every pair is
  present in both orderings.

"Returns the vectors exactly" means within `tolerance`. The oracle is stricter:
it holds every value to `1e-12` and asserts a pair and its reverse to sum to
exactly 1.0. A twin asserts each vector within `tolerance` and may not clamp
its inputs.

No matrix judges the directory and `scripts/sync-game-contract.sh` does not
copy it into `game/contract/`; a reader takes it from the dev tree. Its readers:

- `oracle/isekai_oracle/tests/unit/balance/test_gap.py`
  (`TestGoldenVectors`) — every value, the pairing, and the directory holding
  exactly this one file.
- `game/tests/test_gap_curve.gd` — `GapCurve.gap` (`game/combat/gap_curve.gd`)
  against every vector within `tolerance`, `scale` equal to `GapCurve.GAP_SCALE`,
  the directory holding exactly this one file, the neutral pin (an equal pair at
  `ActorAttributes.NEUTRAL`, and `gap(NEUTRAL, 0.0)` against the `{50.0, 0.0}`
  row), and the curve's invariants. It reads the dev tree through
  `ContractLoader.contract_dir()`.

A retune of `GAP_SCALE` regenerates this file in the same change.

## Applying a spawn's stat block (RFC 0012 B3)

The game applies a block where a document carries one, on the authority, after
the body's spawn returns: `Arena._apply_spawn_toughness` for each hostile spawn
and `FloorSpawner._spawn_boss` for the boss, both through
`ActorAttributes.apply_spawn_block`. A spawn's `attributes` replace the body's
one attribute store (`Actor.attributes`) whole, as floats, and its `resist`
replaces `Actor.resist`; a key the document leaves out writes nothing, so a
body without a block keeps `{}` and `{}` and reads `ActorAttributes.NEUTRAL`
for every attribute and 0 for every type. Applying is never gated: a carried
block lands whichever switch produced it. It emits no event and logs nothing.

- Hostiles and the boss only. A persona's block and her neutral spawn's are
  not read: `NPCSquare` has no consumer for either, and which of the two
  governs is left to the ticket that adds one. Miniboss events carry neither.
- `enemy_square.tscn` replicates `attributes` and `resist` always-mode, the
  `hp_max`/`will_max` route, so a remote client and a late joiner (D-JOIN)
  read the server's values. Nothing yet reads `resist` in combat: B4 (#700),
  typed strikes, is its first reader.
- The game's offline mirror, `LocalFloorGenerator`, derives blocks for the
  floors it generates (3 to 10 in play) only under the `--spawn-attributes` launch switch (parsed key
  `spawn_attributes`, `GameBootstrap.SPAWN_ATTRIBUTES_KEY`). It is off by
  default, unlike the oracle's `ISEKAI_SPAWN_ATTRIBUTES`, which now ships on. Off,
  no body carries `resist` or `blow_type` and the boss has no block, but every
  ranked hostile still carries `attributes`: its spends bought onto a neutral
  block (RFC 0021 B3). The bundled floors 0 to 2 author theirs the same way and
  the switch never touches them. It is host only: a client never loads a floor,
  and under `--oracle` the oracle's own setting governs.
- On, the mirror is deterministic from the seed: each body draws from its own
  stream, a hostile's keyed on its encounter and its place in it
  (`spawn-attributes:<encounter>:<member>`) and the boss's on its room
  (`boss-attributes:<room>`), so a block shifts no draw the floor already makes
  (D-FLOOR). Switch on and off give the same rooms, ranks, spends, hp and count.
  The draws do not equal the oracle's: only the tables and constants port.

## The stat block parity vectors (RFC 0012 B3)

`fixtures/stat_block/01_tables.json` holds the constants and tables the oracle
derives a hostile's and the boss's block from (`floors/curves.py`,
`floors/stat_block.py`) and the game's offline mirror re-types
(`game/floors/local_floor_generator.gd`). A flat directory with no schema, like
the gap curve's; its keys:

- `_reason` — annotation, stripped by the loaders.
- `attribute_order` — the six attributes in draw order, the contract's
  `ATTRIBUTES` and the game's `ActorAttributes.ATTRIBUTE_KEYS` and
  `ContractFloorChecks.ATTRIBUTE_KEYS`.
- `base`, `per_floor`, `fodder_floor_max`, `boss_lift` — the attribute curve:
  `base + per_floor * max(0, floor - fodder_floor_max)`, plus `boss_lift` for
  a boss.
- `jitter` — each value is drawn within this many points either side of base
  plus bias; `bias_max` — the largest single bias.
- `scale_min`, `scale_max` — the clamp, the contract's attribute scale.
- `bias_by_archetype` — the per-archetype lean, each entry summing to zero.
- `resist_by_archetype` — the static resistance table, damage type to value;
  an archetype left out carries no `resist` key.
- `blow_type_by_archetype` — the static blow type table (RFC 0014 A2), hostile
  archetype to damage type; an archetype left out carries no `blow_type` key.
  The game's twin is `LocalFloorGenerator.BLOW_TYPE_BY_ARCHETYPE`, held to
  this table by `game/tests/test_local_floor_stat_block.gd`; B5 reads the key on
  the game as `EnemySquare.blow_type`, so deploy the oracle first.
- `base_by_floor` — worked `{floor, hostile_base, boss_base}` rows.

No matrix judges the directory and `scripts/sync-game-contract.sh` does not
copy it; a reader takes it from the dev tree. Its readers:

- `oracle/isekai_oracle/tests/unit/floors/test_stat_block_parity.py` — every
  entry equal to the oracle's constants (it prints the expected JSON on a
  mismatch, which is how the file is regenerated), the directory holding
  exactly this one file, and every sampled block inside the envelope the file
  alone describes; `tests/integration/test_floor_service.py`
  (`TestStatBlocks`) holds a gate-on `generate_floor`'s stored blocks to the
  same envelope.
- `game/tests/test_local_floor_stat_block.gd` — the mirror's constants, tables
  and base rows equal to the file, the key order and scale everywhere, and
  every mirrored block inside the file's envelope. It reads the dev tree
  through `ContractLoader.contract_dir()`.

A retune edits this file, the oracle and `local_floor_generator.gd` in the same
change.

## The defeat-share parity vectors (RFC 0015 A3)

`contract/fixtures/pool_on_defeat/01_vectors.json` carries `_reason`,
`non_boss` and `boss` (each `{"body", "mana"}`), `boss_floor_interval` and
`vectors` (rows `{"floor", "body", "mana"}` for floors 0 to 10, 15 and 20). The
boss pair is an E1 (#989) placeholder, not a product ruling. Non-boss floors,
fodder included, take `non_boss`; a floor with `is_boss_floor` takes `boss`.

Its readers: `oracle/isekai_oracle/tests/unit/floors/test_pool_on_defeat_parity.py`,
which prints the expected JSON on a mismatch, and
`game/tests/test_local_floor_pool_on_defeat.gd`, which reads it through
`ContractFixtures.pool_on_defeat_vectors`. No matrix judges the directory and
`scripts/sync-game-contract.sh` does not copy it; a reader takes it from the dev
tree. A retune edits `curves.POOL_ON_DEFEAT_*`, `LocalFloorGenerator.POOL_ON_DEFEAT_*`
and regenerates this file in the same change.

## The armed cap vectors (RFC 0016 S1, proposal D-ARMCAP, not yet in ARCHITECTURE.md)

`contract/fixtures/armed_cap/01_vectors.json` carries `_reason`, `base` (2),
`step` (5) and `vectors` (rows `{"level", "cap"}`, integers only, no tolerance).
The curve is `cap = base + floor((level - 1) / step)`, so level 5 is still 2 and
the cap steps up at levels 6, 11 and 16. Both twins assert exact equality. A
level below one is refused: the oracle raises `ValueError`, the game
`push_error`s and answers the level-one cap.

Its readers: `oracle/isekai_oracle/tests/unit/domain/test_armed_cap.py`, and
`game/tests/test_armed_cap.gd`, which reads it through
`ContractFixtures.armed_cap_vectors`. No matrix judges the directory and
`scripts/sync-game-contract.sh` does not copy it; a reader takes it from the dev
tree. A retune edits `domain/armed_cap.py`, `game/run/armed_cap.gd` and this file
in the same change.

## The skill XP vectors (RFC 0017 S2, proposal D-SKILLXP, not yet in ARCHITECTURE.md)

`contract/fixtures/skill_xp/01_vectors.json` carries `_reason`, the constants
`flat_floors` (10), `base_required` (5), `inflate_percent` (20),
`jitter_floors_per_step` (2) and `max_input` (2147483647), `hash_vectors` (rows
`{"seed", "ordinal", "hash"}`) and `vectors` (rows `{"seed", "ordinal",
"deepest_floor", "base", "jitter", "required"}`), integers only, no tolerance.
Every number is a starting value, tuning, for the operator's E1 report and A2
(#1062); none is a product ruling.

`skill_xp_required(ordinal, deepest_floor, seed) = base + jitter` is the skill XP
one offer costs, a per-offer cost and not a cumulative total (the consumer accrues
and resets). Unit assumption: a newly banked pattern is one skill XP and a typical
run banks about one a floor, so a five XP offer opens near floor 5 (after the
miniboss) and near floor 10 (after the boss). The ordinal does not scale the cost;
it varies the jitter. D-SKILLXP's "earned inflates too" half is the earn side, which
A2 builds and this curve does not.

- `base = 5 + (5 * over * 20) // 100` with `over = max(0, deepest_floor - 10)`: flat
  at 5 through floor 10, then one more a floor (floor 11 is 6, floor 20 is 15).
- `width = over // 2`, the half-width of the jitter band; zero through floor 10.
- `jitter = jitter_hash(seed, ordinal) % (2 * width + 1) - width`. The floor only
  sets the band's width; the jitter is a pure function of seed and ordinal, and two
  seeds give two different jitters at the same floor and ordinal (the vectors carry
  seeds 1 and 2025).
- `required >= 1` always, since `width` is under half of `base`.

`jitter_hash` is integer-only so both runtimes agree bit for bit; Python's `random`
is not portable to Godot. It is FNV-1a over eight bytes, the four little-endian
bytes of `seed` then of `ordinal`: `v = 2166136261`, and for each byte
`v = ((v ^ ((x >> (8 * i)) & 0xFF)) * 16777619) & 0x7FFFFFFF` (the mask applies to
the product), then `v ^= v >> 15`. The product stays under 2^57, so GDScript's int64
never overflows. `seed`, `ordinal` and `deepest_floor` above 2147483647 are
refused, so unbounded Python and int64 GDScript agree on every accepted input.
Ordinal below 1, a deepest floor below 0 and a seed below 0 are refused as well:
the oracle raises `ValueError` (a `bool` too), the game `push_error`s and answers
`base_required`.

Its readers: `oracle/isekai_oracle/tests/unit/domain/test_skill_xp.py`, and
`game/tests/test_skill_xp.gd`, which reads it through
`ContractFixtures.skill_xp_vectors`. No matrix judges the directory and
`scripts/sync-game-contract.sh` does not copy it; a reader takes it from the dev
tree. A retune edits `domain/skill_xp.py`, `game/run/skill_xp.gd` and this file in
the same change. On the oracle, A2 consumes `skill_xp_required` (accrual and the
refresh report); the game twin has no caller in B1 either, since the oracle
supplies `required` on the refresh and the game computes no threshold.

## The held cap vectors (RFC 0017 S2, proposal D-HELDCAP, not yet in ARCHITECTURE.md)

`contract/fixtures/held_cap/01_vectors.json` carries `_reason`, `base` (3),
`flat_floors` (10), `step_floors` (10) and `vectors` (rows `{"floor", "cap"}`,
integers only, no tolerance). The curve is
`cap = base + ceil(max(0, floor - flat_floors) / step_floors)`, so the cap is 3 for
floors 0 to 10, 4 for floors 11 to 20, and one more every ten floors after. Every
number is a starting value, tuning. What a body that fused holds at the floor-10
edge is the consumer's business, not this curve's. A floor below zero is refused:
the oracle raises `ValueError` (a `bool` too), the game `push_error`s and answers
the base cap. The word "slot" stays D-KEEP's and never names the held cap.

Its readers: `oracle/isekai_oracle/tests/unit/domain/test_held_cap.py`, and
`game/tests/test_held_cap.gd`, through `ContractFixtures.held_cap_vectors`. Read
from the dev tree like `skill_xp`. A retune edits `domain/held_cap.py`,
`game/run/held_cap.gd` and this file in the same change. No consumer calls it yet.

## The upgrade share vectors (RFC 0017 S2, proposal D-HELDCAP, not yet in ARCHITECTURE.md)

`contract/fixtures/upgrade_share/01_vectors.json` carries `_reason`, `tolerance`
(1e-9), `decimals` (12) and `vectors` (rows `{"held", "cap", "share"}`), the key
names `gap_curve` uses. `upgrade_share(held, cap) = held / cap`: linear in
`held / held_cap`, 0.0 with nothing held, exactly 1.0 at the cap (IEEE `x / x`),
and a body over its cap saturates at exactly 1.0. Each row's `share` is rounded to
12 decimals. The oracle asserts every row to within the tolerance, and the rows at
`held == cap` and `held == 0` for exact equality; the game's twin asserts within
the tolerance (`is_equal_approx`) and the same two kinds of row exactly. The share is
never rounded to an integer, so `round_half_away_from_zero` is not used. The linear
shape is a starting value, tuning. "At least one upgrade when one is available" is a
consumer rule, not part of this curve. A negative `held` or a `cap` below one is
refused: the oracle raises `ValueError` (a `bool` too), the game `push_error`s and
answers 1.0, a body of unknown size treated as full, which leans the offer to
upgrades only.

Its readers: `oracle/isekai_oracle/tests/unit/domain/test_upgrade_share.py`, and
`game/tests/test_upgrade_share.gd`, through `ContractFixtures.upgrade_share_vectors`.
Read from the dev tree like `skill_xp`. A retune edits `domain/upgrade_share.py`,
`game/run/upgrade_share.gd` and this file in the same change. No consumer calls it
yet.

## Floor opening vectors (#864)

`fixtures/floor_openings/` holds the cases both sides hold a floor's openings
to: what a room graph may not contain, and what a built floor's doors and
corridors may not do. The oracle owns the graph and the game owns its
embedding (`game/floors/floor_builder.gd`), and Python's `random` is not
bit-portable to Godot, so the two generators never draw the same floor; parity
is the same predicate and the same offender strings over these shared cases. A
flat directory with no schema, like the stat block's. Every file carries
`_reason`, an annotation, and `cases`.

`01_edge_audit.json`, graph cases `{id, rooms, edges, offenders}`: `rooms` is
the room id list and `offenders` what the edge audit reports for it, in
document order. An offender is `code@subject`, an edge's subject `a>b` as
listed and a room's its id. The codes:

- `edge_unknown_room` — an endpoint is not in `rooms`.
- `edge_self_loop` — an edge `[x, x]`.
- `tree_prefix_not_parent_first` — edge `k` below `rooms - 1` is not
  `[x, rooms[k + 1]]` with `x` among `rooms[0..k]`. The oracle writes each tree
  edge `(parent, newcomer)` and `FloorBuilder` rebuilds the spanning tree from
  that order in one pass.
- `edge_duplicate` — the unordered pair was already listed, the tree prefix
  included.
- `room_unreachable` — a breadth-first walk from `rooms[0]` over every edge
  misses the room.

Per edge the checks run in that order (unknown, self loop, tree prefix,
duplicate) and an edge flagged by one is not flagged again;
`room_unreachable` comes last, in room order.

`02_embedding_regressions.json`, whole documents
`{id, provenance, rooms, edges, edge_offenders, opening_offenders, skipped_edges?}`:

- `rooms` is `[{id, w, h, kind}]`, real sizes, since `FloorBuilder` embeds
  them.
- `provenance` is `{generator, floor, seed, rotation, state}`. `state` is
  `pre-fix output` (the generator drew a duplicate edge, kept as drawn),
  `post-fix output` (the same floor with the duplicate dropped) or
  `current output` (no duplicate drawn).
- `edge_offenders` is the edge audit's result for the document.
- `opening_offenders` is what the game's opening audit reports for the built
  floor, one `edge=(a,b) rooms=(...) code=C` line per offence. The game-only
  codes: `tree_edge_unrouted` (one of the first `rooms - 1` edges has no
  corridor; a loop edge with none was skipped, which is allowed),
  `door_gap_missing` (a door names a wall with no gap), `door_leads_nowhere`
  (no corridor touches the strip just outside a door's gap, and no room with a
  doored facing wall stands there), `path_hits_wall` (a 24 px box swept along a
  drawn corridor's path meets a wall), `path_floating` (part of the path is over
  neither a room nor the corridor's own segments) and `endpoint_not_in_room`.
- `skipped_edges`, optional, is exactly the set of loop edges, as listed, that
  `FloorBuilder` draws no corridor for: a loop corridor whose preferred elbow a
  body cannot walk is skipped, with no door cut and no other elbow tried.
  Absent means it is not asserted.

No matrix judges the directory and `scripts/sync-game-contract.sh` does not
copy it; a reader takes it from the dev tree. Its readers:

- `oracle/isekai_oracle/tests/unit/floors/test_layout_edge_audit.py`, through
  `tests/helpers/floor_edges.py` — every case's edge offenders, the directory
  holding exactly these two files, and every `current output` or
  `post-fix output` document still equal to `generate_layout` plus
  `room_size` (it prints the expected JSON on a mismatch, which is how a
  document is regenerated). It ignores `opening_offenders` and
  `skipped_edges`.
- `game/tests/test_floor_openings.gd`, through `game/tests/floor_fixtures.gd`
  — every case's edge offenders, and for `02` the built floor's opening
  offenders and skipped loop edges. It reads the dev tree through
  `ContractLoader.contract_dir()`.

A change to either audit edits both readers and this directory in the same
change.

## Condition vectors (RFC 0012 B7)

`fixtures/condition_vectors/01_vectors.json` holds the golden cases of the
shared Condition tree that a motif's `where` and an effect's `when` both speak.
Like the gap curve it is a flat directory with no schema, and its keys are
declared here:

- `_reason` — annotation, stripped by the loaders.
- `cases` — one object per line: `id`, unique; `placement`; `condition`, a
  condition tree; `ctx`, the flat mapping it is evaluated over; `expect`, the
  verdict; and, on the rows that are a shipped motif's `where`, `motif`, that
  motif's id.

Every expected value is derived by hand from the grammar, never copied from
either evaluator's output (D-SPLIT).

`placement` is `where` for a case reading `red`, `social_break`,
`infused_type`, `streak`, `met_by`, `pressure` or `opening`, `when` for
one reading a world field (`terrain`, `last_damage_type`,
`opponents_in_reach`) and `both` for one reading event fields only. Each case is
legal in its placement, and both readers check it.

`ctx` is one flat mapping, and a key that is missing is absent. The oracle's
evaluator (`oracle/isekai_oracle/motifs/conditions.py`) reads it whole: its one
mapping equals the game's event ctx union its world. The game splits it, world
fields to the world mapping and every other key, `red` and `social_break`
included, to the event ctx, because `MotifMatcher.evaluate_condition` takes the
two separately. That split is a game-runtime API. A5 (#694, D-NET in
ARCHITECTURE.md) needs no oracle-side split: the balance
sim's evaluator reads a round context carrying only the five modeled event
fields, never a world key, so a world leaf there is absent and false under
every op, as these rows pin. A world leaf reads only the world source in the
game; any oracle evaluator that later models world fields must do the same. The game's partition test
pins that game-only behaviour on purpose: a world key in the event ctx never
satisfies a world leaf. No row depends on it, since the rows' `ctx` is flat.

An absent datum makes its leaf false under every op, `ne` included. `all`,
`any` and `not` stay plain boolean over it, so `not` over an absent leaf is
true: with no world overlay, `not terrain eq heat` is TRUE. `ne` and `not eq`
are therefore not interchangeable on an absent datum: `terrain ne heat` is false
there and `not terrain eq heat` is true. The rows `absent_world_ne_is_false` and
`absent_world_not_eq_is_true` pin the pair, adjacent. A present null is not
absent: `target_will_pct ne 10` is true when the ctx holds `null` and false when
it lacks the key.

The game's production caller of `EffectInterpreter.effective_spec` passes the
world `WorldReader.read` builds (RFC 0012 B10; see "Hazards and terrain reads"
below). A world field with no datum is an absent key, so its leaf is false and
its effect is skipped, silently; `opponents_in_reach` is never populated.

Malformed actuals, such as a boolean under a numeric field, where Python's
`True == 1` and GDScript disagree, are left out on purpose: no typed producer
emits them.

No matrix judges the directory and `scripts/sync-game-contract.sh` does not
copy it into `game/contract/`; a reader takes it from the dev tree. Its readers:

- `oracle/isekai_oracle/tests/unit/motifs/test_condition_vectors.py`, through
  `condition_vectors()` in `tests/helpers/contract_fixtures.py`: every verdict
  over the unsplit `ctx`, each case's placement refusal, placement against the
  leaves, field and op coverage against `contract/common.py`'s enums, and the
  directory holding exactly this one file.
- `game/tests/test_condition_vectors.gd`, through
  `ContractFixtures.condition_vectors` and `ContractFixtures.split_ctx`
  (`game/tests/contract_fixtures.gd`): every verdict, each case validated in its
  placement by `ContractLoader.validate`, field and op coverage against
  `ContractConditionChecks.FIELD_RULES`, the absent rows, the `ne` / `not eq`
  pair, the event/world partition, and the directory holding exactly this one
  file.
- `game/tests/test_motif_matcher.gd`: each `motif` row's condition equals that
  shipped motif's `where`, and the motif fires on the row's `ctx` exactly when
  the row expects true.
- `oracle/isekai_oracle/tests/unit/balance/test_modeled.py`: every row reading
  only the balance sim's modeled fields whose `ctx` carries each field it reads
  (50 of the 53 such rows; the three absent-datum `target_will_pct` rows are
  left out, since a round context always carries every modeled field), through
  `modeled.evaluate_round` over a round context built from the row's `ctx`.

## Typed strikes and resistance (RFC 0012 B4)

D-TYPE is in ARCHITECTURE.md (RFC 0012). B4 (#700) is the
game's reader of a strike's type and of a hostile's `resist` (S2, B3).

The Event gains one optional top-level field, `resist_applied`: the target's
resistance to the strike's type that scaled its HP damage, a number in the
resistance range -1 to 1 (the same range `floor.json` holds a `resist` entry
to). The damage was multiplied by `1 - resist_applied`. It is never null, it
requires `damage_type` (`dependentRequired`, which the oracle model and the
game validator each write out by hand), and it never appears in `ctx`.

- `damage_type` is stamped on a strike event whenever the strike carried an
  enabled type, whatever the outcome, as `skills_fired` is.
- `resist_applied` is stamped only on a strike that landed (outcome
  `success`). A dodge, a jump or crouch the shape misses, a parry and a gate
  refusal are all `fail`, and none of them computes a resistance.
- The value is the clamped figure the damage multiplier used:
  `clamp(resist.get(type, 0), -1, 1)`. One function (`Attack.resist_for`)
  computes it for both, so the event cannot report a figure the damage did
  not use. It is `0` when the target's table names no entry for the type. The
  clamp is the identity for contract-valid data; it stops a hand-set table
  from ever healing.
- An untyped strike is byte-identical to before: no key added, the key order
  unchanged, and the damage line not multiplied at all.
- `dark` and `light` (`DISABLED_DAMAGE_TYPES`) have no engine effect yet. The
  game neutralises them first (`Attack.engine_type`), so a strike typed with
  one reads no resistance, takes the untyped damage, and its event carries
  neither key.
- A type scales HP damage only; will damage is never typed. This is an RFC
  0012 proposal, not yet in ARCHITECTURE.md, matching the oracle's sim (only
  `verb.strike.power` is typed there, and social will damage never reads
  `enemy_resist`). A typed effect on `verb.persuade.power` or any other target
  stays schema-valid and engine-inert. The wider design, social damage on the
  gap curve and a will resistance axis, is #744's.
- No damage rounding exists to reuse: `Actor.take_damage` takes the float as
  it is, so a typed strike's damage stays an unrounded float. Damage taken
  adds no exhaustion (D-EXHAUST).

Composition order on the strike path: i-frames, then height, then parry, each a
`fail` before any damage or resistance is read; then, on a blow that lands, the
folded power, times the block column if the target is blocking, times
`2 * gap(attacker str, target con)` through the opposition table, times
`1 - resist` if the strike is typed. The type comes only from
the authority's `SkillLedger`, never from a client's aim (D-AUTH).

### The strike typing vectors

`fixtures/strike_typing/01_vectors.json` is the parity point the two readers
are held to. Like the gap curve it is a flat directory with no schema, and its
keys are declared here:

- `_reason` — annotation, stripped by the loaders.
- `disabled` — the disabled types, `["dark", "light"]`. Each side asserts its
  own constant against it.
- `type_cases` — `{id, effects, expect_type}`: `effects` are simple effects in
  submission order, each `{target, op, value, when, damage_type?}` (`when` is
  `null` or a Condition; `duration` is omitted, and the oracle's loader fills
  it), and `expect_type` is the type the strike carries or `null`.
- `multiplier_cases` — `{id, damage_type?, resist, expect_multiplier}`: a
  strike's type (absent is untyped) against a target's table.

The typing rule: only a simple effect (no `form`) on `verb.strike.power`
carrying a `damage_type` counts, whatever its op or sign, and whether or not
its `when` holds; the last one in order wins; a typed effect on any other
target is inert. The type is the raw one, `dark` included; neutralising a
disabled type is the multiplier route's business. Every expected multiplier is
exact in binary.

Two differences between the readers, both outside what the rows can express:

1. The oracle's sim types one candidate skill in isolation. The game counts
   only the skills that actually fired on the resolution (trigger matched,
   mana affordable), and across several fired skills `SkillLedger.skills_for`
   order decides: the last non-empty type wins.
2. Neither `scale_toward_neutral` nor proficiency scaling touches the type;
   they scale the power fold only.

No matrix judges the directory and `scripts/sync-game-contract.sh` does not
copy it into `game/contract/`; a reader takes it from the dev tree. Its readers:

- `oracle/isekai_oracle/tests/unit/balance/test_strike_typing_vectors.py`,
  through `strike_typing_vectors()` in `tests/helpers/contract_fixtures.py`
  (effects built by `make_simple`, arenas by `stats.arena_for`): every row
  against `stats.strike_damage_type` and `stats.strike_damage_multiplier`,
  `disabled` against `common.DISABLED_DAMAGE_TYPES`, and the directory holding
  exactly this one file.
- `game/tests/test_strike_typing_vectors.gd`, through
  `ContractFixtures.strike_typing_vectors`: every type row against
  `EffectInterpreter.strike_damage_type`, every multiplier row through
  `Attack.engine_type`, `Attack.from_shape` and `Attack.damage_multiplier` (the
  route the strike path takes, so `dark` reaches 1 as production reaches it),
  `disabled` against `Attack.DISABLED_TYPES`, and the directory holding exactly
  this one file.

### Deploy order

The oracle ships to every instance first, then game builds. `Event` is
`extra="forbid"` and the game validator rejects unknown keys, so a game build
that emits `resist_applied` to an older oracle gets the event refused, and
`oracle/CLAUDE.md` records that such a refusal can close-loop the link (the
capabilities paragraph). Rolling the oracle back below this build while a game
build that sends `resist_applied` is installed is the same refusal. Exposure
is confined to a development server that set the opt-in: typed skills exist
only behind `ISEKAI_TYPED_EFFECTS`, which `validate_config` refuses by default
and never in production.

### The body pool (RFC 0015 S1)

RFC 0015 (`docs/rfcs/0015-the-body-and-the-pour.md`) proposes a second pool
beside mana. The decision text is inlined here so a reader without the RFC can
follow it. These are proposals, not standing ids: none is in ARCHITECTURE.md
yet.

- D-POOLS (proposal, RFC 0015): every actor has a body pool and a mana pool.
  Each of the Thirteen costs body in combat; mana pays only for infusion, a
  fired skill's `costs.mana`, restoration and shape. Mana does not regenerate
  in combat; body refills slowly (D-BODYFILL). A red roll is rolled against the pool the verb was short in. This
  supersedes D-MANA's single pool.
- D-GROWPOOL (proposal, RFC 0015): the dexterity bonus that feeds `mana_max`
  moves to `body_max`, and mana spent in combat and survived feeds `mana_max`.
  Both are delivered in the refresh frame's `vitals` object.

Fields, all optional and never null, following the `calm_bonus` pattern:

- `ctx.body_pct`, the body pool's share, negative in the red as `mana_pct` is.
- `ctx.red.pool`, `body` or `mana`. Absent means `mana`.
- `vitals.body_max_bonus`, a bonus over the base body pool. Absent is 0.
- `resource.body.max`, a target that reuses mana's `max` clamp.

"Absent means mana" is a reading rule for consumers of a recorded event. It is
not applied inside conditions. `eq` and `ne` on `red` compare the whole object,
so a recorded event whose `red` has no `pool` does not equal a condition value
`{..., "pool": "mana"}`. A condition that must match a mana roll names
`pool: "mana"` and matches only events that carry it.

`body_pct` is deliberately not legal in a motif `where` or an effect `when` in
S1. The game's `when` context (`verb_controller.gd`, `build_ctx`) carries no
`body_pct` until B1, so a condition on it would silently never hold. S3 adds its
own legal fields. The `red` condition's value gained `pool`, restating
`ctx.red`. This is the first event-context field deliberately not legal in
either placement, which is why the PR proposes a D-READ rewording.

Deploy order, per field:

- `body_pct` and `red.pool` flow game to oracle. The oracle's `EventCtx` and
  `RedRoll` are `extra="forbid"`, so the oracle ships first, then game builds.
  A game emitting either to an older oracle is refused, and the refusal can
  close-loop the link.
- `vitals.body_max_bonus` flows oracle to game. `ContractChecks.shape` rejects
  unknown keys, so a game build carrying the validator must ship before any
  oracle that sets it.
- `resource.body.max` flows both ways, because the model may emit it into a
  skill that is granted to the game. The game's schema mirror (the 64-entry
  enum) ships before any oracle build that exposes it. This build is the first
  exposure, because the derived schema is built from `sorted(TARGET_PATHS)`.
- Installed older game builds. A game build without S1's validator refuses a
  document carrying `resource.body.max`, because its enum has 63 entries. "One
  cutover, no overlap" (lines 753-765) records what follows: the validator
  fails the document, `OracleLink.receive_frame` logs a `push_error`, the grant
  frame is not applied, and a build that predates `grant_report` still lets
  the oracle count that grant as delivered, so the grant is lost. There is no
  `hello.capabilities` gate and no oracle-side withhold of `resource.body.max`:
  the repo is single-tenant and the game builds are the operator's own, so the
  reader-first order (a game build with the validator ships before the oracle
  that emits) is the control.
- Between S1 and B1 the game's `_applies` drops a model-authored
  `resource.body.max` effect.

The enum count now reads 64.

### Infusion, fallback and streak on the event (RFC 0015 S3)

RFC 0015 also proposes three facts the authority stamps on a resolved verb.
These are proposals, not standing ids: none is in ARCHITECTURE.md yet, as
D-PCT was not when it first shipped.

- D-INFUSE (proposal, RFC 0015): a verb may be infused with a damage type,
  paid in mana.
- D-FALLBACK (proposal, RFC 0015): a verb the body cannot cover may be paid
  wholly in mana, at a markup on its price, instead of rolling red.
- D-MOMENTUM (proposal, RFC 0015): repeating the same verb builds a streak that
  discounts its body cost (B4).

Fields, all optional on `event.json`'s ctx, absent and never null:

- `ctx.infused_type`, a `damage_type`. On an infused strike it equals the
  event's top-level `damage_type`; on an infused social verb it carries the
  rider's type. That is the authority's rule; the schema does not enforce it.
- `ctx.fallback`, `const true`, present only when the fallback paid. `false`
  is refused: omission is the only way to say it did not pay.
- `ctx.streak`, a non-negative integer: how many consecutive prior decisions
  of the same verb this body made before the current one. The first is 0. The
  contract sets no cap; the discount's cap is B4's. It is stamped on every
  verb-decision event, before the cost is paid, by the authority, and never
  written by a client. The oracle is strict (`Field(strict=True)`: `1.0` and
  `true` are refused); the game's `integer` check accepts a whole-valued float
  such as `5.0`, so the B4 stamper must write an int.

`infused_type` and `streak` are `resolution_condition_field`s: legal in a motif
`where`, refused in an effect `when` (`condition_resolution_field_in_when`).
`fallback` is in neither placement; a leaf naming it is an unknown field. An
absent field matches no operator, `ne` included, so `streak ne 0` is false on
an event without a streak and `not (streak ne 0)` is true
(`condition_vectors/01_vectors.json`).

The game stamps `infused_type` and `fallback` (RFC 0015 B3) and `streak`
(RFC 0015 B4). The rules B4 applies, which the oracle does not yet twin:

- `streak` is the count of prior consecutive same-verb decisions this body
  took: the first is 0, the sixth is 5. It is stamped on every decision Event,
  the verbs in `TurnBasedCombat.TURN_ACTIONS`. Parry, sprint, sneak and crouch
  carry none, and neither count nor reset the run; nor do a board step, a pass,
  will damage or zero damage.
- The run resets on a different verb, on a miss, and on HP damage taken. A miss
  is `outcome` `fail` and nothing else; `partial` advances the run as `success`
  does. A reset applies to the next decision: the missed or hit decision still
  stamps its prior streak and pays its discounted cost.
- The momentum discount is `min(0.4, 0.1 * streak)` off the verb's body cost,
  applied after the verb modifier (D-VERBMOD) and the skill fold. It touches
  body cost only: the infusion share, a skill's `costs.mana` and the fallback
  price are undiscounted.
- The streak is authority-side and not replicated. An `aim.streak` a client
  sends is never read.

The rules B3 applies, which the oracle does not yet twin:

- An infused verb is priced as a unit: the body pays the verb's cost and mana
  pays half the authored cost as the infusion. The infusion is taken from the
  undiscounted spec, so no momentum discount shrinks it.
- The fallback is priced on the undiscounted unit too (B4): `markup * (cost +
  infusion)` reads the cost before any momentum discount, so a body out of body
  cannot spam one verb for cheaper mana. Only the body-pool gate, the red roll
  and the body charge read the discounted cost.
- The fallback markup runs from 2.0, at a mana pool no bigger than the body
  pool, down to 1.25, at a mana pool twice the body pool, linear between. An
  infused verb's fallback is `markup * (cost + infusion)`, all in mana, and
  `fallback` is stamped only when that charge happened.
- A red roll is rolled against the pool the verb was short in. An infused verb
  whose body cost is payable but whose infusion mana is not rolls against
  `mana` (`red.pool` is `mana`) and stays infused; otherwise the roll is
  against `body`. An infused verb is never silently demoted to the plain verb.
- The client names the type in the request's `aim` under `infusion`. The
  authority honours it only when the verb is infusable and the acting body's
  own skill ledger holds the type; anything else resolves the plain verb.

Deploy order: the fields flow game to oracle, and `EventCtx` is
`extra="forbid"`, so the oracle ships on every instance before any game build
that stamps them. There is no `hello.capabilities` member, following the body
pool above.

Rollback rule: `ActorEventWindow.events` stores ctx JSON, and
`services/actor_window_service.py` re-validates each stored event with
`Event.model_validate` when it loads a window. The mining job is a second
stored-event consumer: `services/mining_service.py` runs `Event.model_validate`
on `job.window_json`. Rolling the oracle back below S3 after any event carrying
a field is stored therefore fails window load and mining, not only a frame.
Before such a rollback, require 0 rows from:

```
SELECT count(*) FROM actor_event_window
WHERE jsonb_path_exists(events, '$[*].ctx ? (exists(@.infused_type) || exists(@.fallback) || exists(@.streak))');
```

The game stamps `infused_type`, `fallback` and `streak` now (B4 made the
`streak` term live), so the check is live for all three.

### The clash on the event (RFC 0020 S2)

RFC 0020's D-CLASHFIELDS is a proposal, not yet in ARCHITECTURE.md: a strike's
Event names, in flat fields, how the struck body met the blow. Fields, all
optional on `event.json`'s ctx, absent and never null:

- `ctx.met_by`, a `common.json#/$defs/met_by`: `none`, `block`, `dodge` or
  `counter`. `counter` is the reaction; `parry`, the verb whose cost it pays, is
  refused.
- `ctx.pressure`, a finite number at or above 0 with no maximum: how hard the
  striker was pressed when a counter met its blow. The oracle is strict (a
  string or a boolean is refused; an integer is a number).
- `ctx.opening`, `const true`, present only when the blow spent an opening.
  `false` is refused: omission is the only way to say none was spent.

The schema has no cross-field rule. That `pressure` rides only with a counter is
the authority's rule, as `infused_type` equalling `damage_type` is.

All three are `resolution_condition_field`s: legal in a motif `where`, refused in
an effect `when` (`condition_resolution_field_in_when`).

The game stamps them on the striker's Event as the strike resolves (B5, #1227):

- `met_by` on every strike a reaction was drawn for, `none` when the draw came up
  empty.
- `pressure` beside a `met_by` of `counter`, whatever the counter then cost.
- `opening` when the blow spent one, with a `met_by` of `none`: nothing is drawn
  against an opened body.
- None of the three otherwise: a strike that never reached the body, a strike on a
  player, and a body that could not react (staggered, broken, shocked, unaware,
  already spent or unable to pay). The reacting body's own Event never carries them.

The models see none of them. `UNEXPOSED_WHERE_FIELDS` leaves them out of the
mining excerpt, and `skill_output_schema` leaves the `MetBy` definition out of
the skill schema, so no prompt hash moves. A mined motif therefore cannot read a
clash until a later ticket exposes the fields.

Deploy order: the fields flow game to oracle, and `EventCtx` is
`extra="forbid"`, so the oracle ships on every instance before any game build
that stamps them (B5). There is no `hello.capabilities` member, following the
infusion fields above.

Rollback rule: stored windows and mining jobs re-validate their events, as the
section above records, so rolling the oracle back below RFC 0020 S2 after any
event carrying a field is stored fails window load and mining. Before such a
rollback, require 0 rows from:

```
SELECT count(*) FROM actor_event_window
WHERE jsonb_path_exists(events, '$[*].ctx ? (exists(@.met_by) || exists(@.pressure) || exists(@.opening))');
```

## The strike opposition vectors (RFC 0013 A2, proposal D-OPPOSE)

`fixtures/strike_opposition/01_vectors.json` is the parity point for what a
landed plain strike's HP damage is multiplied by for opposition:
`factor * gap(attacker's governing attribute, target's opposing attribute)`,
the opposing attribute read from the opposition table above. D-OPPOSE is an
RFC 0013 proposal, not yet in ARCHITECTURE.md. It is a new file rather than an
extension of the gap curve or strike typing vectors, so the RFC 0012 vectors
stay byte-stable. Like them it is a flat directory with no schema, and its keys
are declared here:

- `_reason` — annotation, stripped by the loaders.
- `factor` — the multiplier's factor, `2.0`, so an even fight is exactly 1.
  Tuning, not contract; each side asserts its own constant against it
  (`fight.STRIKE_OPPOSITION_FACTOR` in the oracle).
- `governing` and `opposing` — `"str"` and `"con"`, the table row the rows
  read. Each side asserts its table and its strike's governing attribute
  against them.
- `tolerance` — the bound a twin must meet, `1e-9`, as for the gap curve.
- `decimals` — `12`, the gap curve's rounding, which these rows carry.
- `opposition_cases` — `{id, attacker_str, target_con, expect_multiplier}`.
  `target_con` may be `null` here, and only here: a target with no attribute
  block, whose multiplier is exactly 1. Never read a null as a `con` of 0.
- `combined_cases` — `{id, attacker_str, target_con, damage_type, resist,
  expect_multiplier}`: the opposition multiplier composed with the strike
  typing multiplier (`1 - resist` for the strike's type, exactly 1 for a
  disabled type). `target_con` is always a number, `resist` the scalar resist
  the target's table names for `damage_type`, and `expect_multiplier` the
  product the HP damage is scaled by.

Every value is hand-derived as `factor` times a row of
`fixtures/gap_curve/01_vectors.json` (times the typed multiplier for a
combined row), never copied from either reader's output (D-SPLIT). Because the
gap rows are rounded to 12 decimals, each multiplier is within `1e-12` of the
true product. The pairing rule: every opposition row with a non-null
`target_con` has a reverse row (its `attacker_str` is the row's `target_con`
and its `target_con` the row's `attacker_str`), and the two multipliers sum to
2.0; an equal row is its own reverse (1.0 + 1.0). Equal rows and the no-block
row expect exactly 1.0.

No matrix judges the directory and `scripts/sync-game-contract.sh` does not
copy it into `game/contract/`; a reader takes it from the dev tree. A retune of
the factor regenerates this file in the same change. Its readers:

- `oracle/isekai_oracle/tests/unit/balance/test_strike_opposition_vectors.py`,
  through `strike_opposition_vectors()` in `tests/helpers/contract_fixtures.py`
  (arenas built by `tests/helpers/effects.py`'s `opposed_arena`, a null
  `target_con` as `enemy_attributes=None`): every opposition row against
  `fight.strike_opposition_multiplier` within `1e-12` (exactly, for a row of
  1.0), the pairing rule on the file and on the sim (exactly 2.0), every
  combined row against `strike_opposition_multiplier *
  stats.strike_damage_multiplier` within `tolerance`, `factor`, `governing`
  and `opposing` against the sim and the table, and the directory holding
  exactly this one file.
- The game's twin is B1 (#798), landed. It does not read this file: its
  `game/tests/test_strike_opposition.gd` derives the multiplier from
  `fixtures/gap_curve/01_vectors.json` times the factor. Pinning this file on
  the game side is still to do, and adds no copy of it.

## The rider table and its vectors (RFC 0014 S1)

RFC 0014 proposals D-RIDERTABLE, D-RIDERSCALE and D-RIDERSTACK are not yet in
ARCHITECTURE.md (C1 restates them). A typed blow, or a typed hazard tick,
attaches a rider to the body it lands on.

**The table.** `common.json#/$defs/rider` is the one rider table, keyed by
`damage_type`. It has three rows: `heat` is an `attr` rider on `con`, `chill`
an `attr` rider on `dex`, `shock` a `delay`. `dark` and `light` have no row.
It is a `const` and no document validates against it, so it is pinned by
`oracle/isekai_oracle/tests/unit/contract/test_rider_table.py` and
`game/tests/test_rider_table.gd`, not by any schema check. Adding a row or
changing a row's kind or attribute is a contract change. Retuning a magnitude
is not.

The oracle prices a typed effect from this table (RFC 0014 A1): it reads only
the keys, through `oracle/isekai_oracle/contract/rider.py`, so an effect whose
`damage_type` has a row is charged a flat rider surcharge and flags its balance
verdict `"rider"`. The magnitudes stay out of the oracle.

**Starting values.** The magnitudes are starting values that E1 retunes, not
contract. `heat` and `chill` carry `base_delta` 3.0 and `turns` 3, anchored to
the attribute clamp `ATTR_ADD_MIN` -5.0 and `ATTR_ADD_MAX` 10.0
(`game/actors/stat_modifiers.gd:51-52`). `shock` carries `base_delay` 350
ticks, half of `TimelineClock.BASE_INTERVAL_TICKS` 700
(`game/combat/timeline_clock.gd:11`).

**Strength.** A bare non-negative float. Where it comes from (a strike's final
multiplier, a hazard's intensity figure) is B1's and B2's and is not encoded
here.

**Formula.** An `attr` rider's delta is `-(base_delta * strength)`, unrounded,
and its turns are the row's `turns`, not scaled. A `delay` rider's ticks are
`roundi(base_delay * strength)`, an integer, rounded half away from zero as
Godot's `roundi` does. Python's `round` rounds half to even, so `round(0.5)` is
0, not 1; a reader in Python must not use it. A rider attaches only when
strength is greater than 0, and a delay that rounds to 0 ticks is no rider.
The vectors state the unclamped figure and each reader applies its own bound
(the game's rider path clamps an attribute delta at `StatModifiers.ATTR_ADD_MIN`,
-5.0).

**Keys.** `rider_vectors/01_vectors.json` holds `_reason`, `magnitudes`,
`strength_cases`, `refresh_cases` and `coexist_cases`.

- `strength_cases` are `{id, type, strength, expect}`, `expect` being null,
  `{kind: "attr", attribute, delta, turns}` or `{kind: "delay", ticks}`.
- `refresh_cases` are `{id, type, existing: {strength, remaining_turns},
  incoming: {strength}, expect: {strength, remaining_turns}}`, attr types only.
  The same-type rule is: keep the larger strength, reset remaining turns to the
  row's `turns`, whichever strength was larger. `remaining_turns` is counted in
  the body's own turns (D-TICKS), not wall time. `shock` has no refresh: its
  delay applies once per landed blow and nothing persists.
- `coexist_cases` are `{id, held, incoming: {type, strength}, expect}` with
  rows `{type, strength, remaining_turns}`. Different types coexist as two
  rows. The order of the rows (held order kept, a new type appended) is
  illustrative: a reader that stores riders keyed by type is not wrong, and C1
  may restate it.

Every strength is dyadic so every value is exact in binary: no tolerance, no
decimals. Values are hand-derived from the formula, never copied from a
reader's output (D-SPLIT).

**What a reader that does not know the table does.** One rule: no row, no
rider, never an error. It covers an older build that lacks the table and a type
with no row (`dark`, `light`, a future type). There is no wire field
(D-RIDERREPLAY: no Event or condition field), so there is no deploy order, no
capability flag and no reader-first constraint. Contrast "Attributes and
resistance on hostiles (RFC 0012 S2)", whose rolling deploy is reader-first
because a floor document carries the new keys.

**The directory.** No matrix judges the directory and
`scripts/sync-game-contract.sh` does not copy it into `game/contract/`; a
reader takes it from the dev tree. The two pin tests hold that the directory
holds exactly this one file and that the header keys are the documented ones;
the game's `test_blow_rider.gd` (B1) drives `BlowRider` through every case,
and B3's delay rows too: `shock_half_away` (strength 0.75, 262.5 ticks, which
rounds to 263 where Python's `round` would give 262) pins the rounding. The
formula's reader is B1 and B3 (game); A1 (oracle) reads only the table's keys,
never this file (`contract/rider.py`). A retune of a magnitude regenerates this
file in the same change.

The game's `SHOCK_MAX_PENDING_TICKS` (1400, twice `BASE_INTERVAL_TICKS`) is the
reader's own bound on how far past now a stack of delays can push a hostile's
`next_at`, not a vector. A delay applies to hostiles only until #959 designs
the player's.

## The clash table and its vectors (RFC 0020 S2)

RFC 0020's D-ODDS is a proposal, not yet in ARCHITECTURE.md: a struck body's
chance to react is a base rate times twice the gap curve, held to a ceiling.

**The table.** `common.json#/$defs/clash` is the one clash table: which
attributes each reaction is read off. It is keyed by the reaction (every
`met_by` member but `none`), and each row names two keys of `floor.json`'s
`attribute_block`: `target`, the struck body's, and `striker`, the attribute of
the body that struck it. Its rows are `dodge` `dex` against `dex`, `block` `con`
against `str`, and `counter` `str` against `dex`. It is a table of its own, not
rows of the opposition table, which is damage. It is a `const` and no document
validates against it, so it is pinned by
`oracle/isekai_oracle/tests/unit/contract/test_clash_table.py` and
`game/tests/test_clash_contract.gd`, not by any schema check. The pairs are
contract; the base rates, the factor and the ceiling are tuning, and the table
holds none of them.

Its accessors are `isekai_oracle.contract.clash.clash_table()` and
`ContractLoader.clash_table()`. The first is read by the sim's twin,
`isekai_oracle.balance.clash` (A2, #1226), and the second by the game's `Clash`
(B5, #1227).

**The vectors.** `fixtures/clash_vectors/01_vectors.json` is a flat directory
with no schema, and its keys are declared here:

- `_reason`: annotation, stripped by the loaders.
- `factor` and `ceiling`: `2.0` and `0.9`, tuning; each reader asserts its own
  constant against them.
- `order`: the draw order, `dodge`, `block`, `counter`.
- `tolerance` and `decimals`: `1e-9` and `12`, the gap curve's.
- `chance_cases`: `{id, base_rates, target, striker, expect}`. `target` holds
  the struck body's `dex`, `con` and `str`, `striker` the striker's `dex` and
  `str`. Each chance in `expect` is `min(base_rate * factor * gap, ceiling)`,
  the gap taken at the row's pair, and `none` is what the three leave of 1. The
  base rates are inputs, not an archetype's.
- `pick_cases`: `{id, odds, sample, expect}`. The outcome is the first reaction
  in `order` whose running total exceeds `sample`, else `none`. The odds are
  binary-exact, so a sample on a boundary is exact.

Every chance is derived by hand from a row of `fixtures/gap_curve/01_vectors.json`,
never copied from either reader's output (D-SPLIT). `target_pairs` and
`striker_pairs` tell a swapped attribute or a swapped side from the right pair,
which `equals` cannot. The pick is pinned by sample and not by seed, because the
two runtimes' generators differ; the game's seeded draws stay in
`game/tests/fixtures/clash_vectors.json`.

No matrix judges the directory and `scripts/sync-game-contract.sh` does not copy
it into `game/contract/`; a reader takes it from the dev tree. Its readers are
the two pin suites above and
`oracle/isekai_oracle/tests/unit/balance/test_clash.py`, through
`clash_vectors()` in `tests/helpers/contract_fixtures.py` and
`ContractFixtures.clash_vectors`: the game's holds `Clash.chance`, `Clash.pick`
and its three constants to the file, `test_clash.py` holds the sim's chances,
pick and constants to it, and the oracle's pin suite checks that the rows tell a
wrong pair from the right one. A retune of the factor or the ceiling edits this
file in the same change.

## Hazards and terrain reads (RFC 0012 B10)

D-OVERLAY, D-READ, D-TYPE and D-GAP are in ARCHITECTURE.md (RFC 0012).
B10 (#703) is the game's reader of the floor overlay (B8, B9):
it populates the `world` mapping a skill's `when` reads, and it makes a typed
cell hurt. No schema, fixture, vocabulary or prompt hash changes.

What populates the world mapping (`WorldReader.read`, one static read the
authority, a peer and the suites share):

- `terrain`: the type of the live overlay cell under the acting body, else of
  the floor's `ambient`. Present only when there is one, and only for a type the
  engine acts on: `Attack.engine_type` neutralises `dark`, `light` and anything
  outside the contract's set, as it does for a strike, so `terrain eq dark` is
  false. No arena, no overlay, an expired cell with no baseline: absent.
- `last_damage_type`: the `damage_type` of the acting body's own previous verb
  Event, read before the current Event replaces it. An untyped Event clears it,
  a respawn clears it, a floor change does not. It is not "the last damage
  taken": a hazard hit emits no Event and never sets it. Authority-held, not
  replicated.
- `opponents_in_reach`: deliberately never populated. "Reach" is undefined for
  it, and defining it would set a D-READ semantic the oracle's balance sim prices
  as unmodelled, so a `when` on it is false by design.

Hazards (`HazardTick`): once per turn-consuming decision (`Arena.on_turn_consumed`,
after the run clock advances), every targetable body standing on a heat, chill
or shock cell takes `HAZARD_BASE_DAMAGE * gap(intensity, NEUTRAL) * (1 - resist)`
HP, with no rounding; damage taken adds no exhaustion (D-EXHAUST).
`HAZARD_BASE_DAMAGE` is 10.0, a tuning proposal. The floor's `resilience` is not
an input (it already bounded a shaped cell when it was written), and i-frames,
height, parry and block do not apply. A body with a non-empty `persona_id` is
never taken below 1 HP by a hazard. Authority only; a hazard emits no Event, so
the event stream and its replay are unchanged by it.

A hazard's attribution is `hazard:<type>`, for example `hazard:heat`. A player's
`downed` frame may carry it as `downed_by` and its `death` frame as `killer`; any
non-empty string is legal there, so no schema change. `LocalRecord.killer_kind`
reads it as the existing `enemy` kind, as the oracle's `killer_label` reads any
unrecognised id. A hazard kill of a hostile pays the same run-wide XP as any
defeat, once, and heals nobody, since no player landed it.

## The CI fixture matrix

Both sides judge every golden fixture under a document-type directory and write
a verdict matrix. CI's
`contract` job downloads the two matrices and fails the build if they disagree
— drift between the two validators is a test failure, not a mystery.

### Shape

Each matrix is a flat JSON object keyed by `<type>/<valid|invalid>/<filename>`.
Keys match exactly on both sides; only the verdict field name differs.

Oracle — `oracle/contract-results.json`, written by
`isekai_oracle.contract.dump_matrix`:

```json
{
  "event/valid/01_strike_hit.json": { "schema_valid": true },
  "motif/invalid/01_sequence_missing_steps.json": { "schema_valid": false }
}
```

Game — `game/reports/contract-results.json`, written by
`game/contract_matrix_dump.gd`:

```json
{
  "event/valid/01_strike_hit.json": { "valid": true },
  "motif/invalid/01_sequence_missing_steps.json": { "valid": false }
}
```

### Why the field names differ

Deliberately. From `contract/scripts/diff_fixture_matrix.py`:

> The field names differ on purpose -- the oracle reports `schema_valid` and
> the game reports `valid` -- so a copy-paste that hands the same file to both
> arguments cannot silently compare a matrix to itself.

`contract_matrix_dump.gd` states the same contract from the game's side. Do not
"tidy" these into one name: the mismatch is the only thing standing between a
fat-fingered CI argument and a drift check that passes by comparing a file to
itself. `_load()` raises on a missing field, so the wrong file is a hard error
rather than a green build.

### No `errors` array

Neither side emits the validation errors behind a verdict, only the boolean.
That is sufficient here because the diff names the offending fixture by key —
`event/valid/01_strike_hit.json: oracle=True game=False` — which is enough to
reproduce locally against either validator. Adding error text would couple the
matrix to two different error vocabularies without improving the failure's
actionability.

### Proving CI actually catches drift

The drift check is itself covered by `contract/scripts/test_diff_fixture_matrix.py`,
which the `contract` job runs before the diff. To confirm the end-to-end wiring
on a real PR:

1. On a scratch commit, flip one verdict — e.g. move a fixture between
   `valid/` and `invalid/` without renaming it, so exactly one side changes its
   mind.
2. Push and confirm the `contract` job fails, naming that fixture in its
   `oracle=... game=...` line.
3. Revert the scratch commit before merge.
