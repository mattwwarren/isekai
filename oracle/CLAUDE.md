# isekai-oracle

Python half of isekai (異世界): Godot simulates, the oracle thinks (D-SPLIT).
Generated from fastapi-template via Copier — see `.copier-answers.yml` for
generation parameters, but this is a real, hand-edited service, not a
template checkout.

Read the repo root [`CLAUDE.md`](../CLAUDE.md) and
[`ARCHITECTURE.md`](../ARCHITECTURE.md) before designing anything here; every
`D-*` id below traces to [RFC 0001](../docs/rfcs/0001-skill-engine-and-sandbox.md).

## What this owns

- Motif detection (`motifs/` — compiler, engine, evaluators, tracker) — D-MOTIF
- Usage credit and proficiency (`domain/credit.py` pure math, `services/credit_service.py`) — D-CREDIT.
  An attribute reaches the game and the invention prompt on the neutral scale
  (`vitals.attribute_on_neutral_scale`: the untrained baseline, ~1.7
  proficiency, reports as `contract.floor.ATTRIBUTE_NEUTRAL` 50; 0 stays 0, 100
  stays 100), because hostiles' blocks and the gap curve are centred on 50,
  plus the placed layer (RFC 0017 A3, one placed point is one neutral-scale
  unit, clamped at 100; see "The placed layer" below). Pools that
  read their own `vital_credit` rows (`body_max_bonus`, `mana_max_bonus`, RFC 0015 A2) and
  are earned above the untrained baseline. A death floors every vital kind at
  that baseline.
- Validation (`contract/validate.py`, `skills/validator.py`) — D-GEN
- Power budget and clamps (`skills/budget.py`, `skills/clamps.py`) — D-BUDGET. The
  budget nets signed effects: a per-target good-direction table
  (`budget.GOOD_DIRECTION`) marks an effect that moves its target the bad way
  as a drawback, which credits its own price back against the buffs, floored at
  zero; an overrun scales the buff side only — D-NET (ARCHITECTURE.md).
  A `when` is priced by its hold fraction `f`, the share of
  baseline rounds it holds in (`balance.check.hold_fraction`, max over
  `HOLD_POLICIES`, at the validator's `difficulty_tier`): a measured condition
  spends `max(f, HOLD_FRACTION_FLOOR)` and credits `f`; an unmeasured one (an
  unmodeled field, any world field, a condition no shipped bot holds) spends
  full and credits nothing. `power_total`/`resolve_budget` require `tier`.
  An effect that carries a rider (a simple or shape effect whose `damage_type`
  has a row in `common.json#/$defs/rider`, `contract.rider.carries_rider`) adds
  a flat `budget.RIDER_SURCHARGE` (0.3, tuning) to the total, once per effect,
  in a term of its own: no per-effect price, credit or scaling reads the type
  (RFC 0014 A1, proposal D-RIDERPRICE, not yet in ARCHITECTURE.md).
  This makes `skills` import `balance`; nothing in `balance` imports `skills`
  (`test_modeled` holds it in a fresh interpreter)
- Balance simulation (`balance/` — modeled, stats, policies, fight, check) —
  D-SIM. The player stat block and telegraph table are a deliberate copy of
  `game/resources/*.gd`; D-SPLIT keeps the runtimes independent, so retuning
  either side means retuning both. The sim evaluates a `when` per round over
  the five fields its state varies (`balance/modeled.py`); a modeled `when` no
  shipped bot ever holds at the gate tier, and every unmodeled one, is applied
  always and flags the verdict `unmodeled`, and so does a shape effect, which
  the sim never sees (it names the verdict with the sentinel `"shape"`), and an
  effect that carries a rider, which the sim never models (the sentinel
  `"rider"`, `balance.modeled.RIDER_UNMODELED`, RFC 0014 A1) —
  D-NET (ARCHITECTURE.md). The hold fractions are
  cached per process; a sim retune regenerates `EXPECTED_HOLD_FRACTIONS` in
  `tests/unit/skills/test_budget_recorded_fixtures.py`. The sim has two pools
  (RFC 0015 A1, proposal D-POOLS, not yet in ARCHITECTURE.md): body
  (`resource.body.max`, 150) pays every verb's cost, and mana (100) pays only a
  fired skill's `costs.mana`, through `stats.Arena.skill_mana_cost`, which no
  production caller sets, so `check_balance` never charges mana and a
  `mana_pct` gate or a `resource.mana.max` effect is inert in a skill-less
  fight. A red rolls against the pool the verb was short in, body first, and
  reads that pool's deficit; one exhaustion answers both. Every round ends with
  a slow body refill (`fight._refill_body`, D-BODYFILL): 6 per second
  (`stats.BODY_REGEN_PER_SECOND`) over `stats.ROUND_MS` (700, one turn), 4.2 a
  round, mirroring the game's in-fight rate; mana never refills. The pre-split
  verdict of every recorded fixture is frozen in
  `tests/fixtures/balance/pre_pools_verdicts.json`, and the rows that moved are
  `NAMED_MOVES` in `tests/unit/balance/test_recorded_verdicts.py`. A landed strike's HP
  damage is multiplied by `fight.STRIKE_OPPOSITION_FACTOR` (2.0) times
  `gap(arena.attributes['str'], arena.enemy_attributes['con'])`, the opposing
  attribute read through `opposition.opposing_attribute`
  (`fight.strike_opposition_multiplier`, RFC 0013 A2, proposal D-OPPOSE, not
  yet in ARCHITECTURE.md), before the typed multiplier. It is exactly 1.0 for
  an arena with no `enemy_attributes` (the default, `None`), and no production
  caller builds one yet, so opposition moves no verdict (proposal
  D-RECORDGATE). Its golden vectors are
  `contract/fixtures/strike_opposition/`; a factor retune edits them in the
  same change.
- The clash in the sim (`balance/clash.py`, imported directly, not re-exported) —
  RFC 0020 A2, proposals D-CLASH, D-ODDS, D-REACT and D-OPENING, not yet in
  ARCHITECTURE.md. The twin of `game/combat/clash.gd`: a strike that lands may be
  dodged or countered (no damage) or blocked (0.7 of it). The draw order is the
  game's: the hit roll, then an opening is spent (no draw), then the enemy must not
  have reacted since its own last attack (no draw), then one sample walks dodge,
  block, counter. A dodge that resolved and avoided the blow opens the next two
  player decisions; one that failed its red roll opens nothing. The enemy names no
  archetype (`stats.Arena.enemy_archetype` is `""` in every production arena), so it
  reacts at `DEFAULT_BASE_RATES`, 0.05 each. Its body pool is not modeled, so it can
  always afford to react, and a counter costs the striker nothing, because one
  non-boss body's pressure never passes `turned`. A shock's delay, which stops a game
  body reacting (`Clash._may_react`, #1227), is not modeled either. This moved verdicts: the skill-less
  `dodge_strike` win rate fell at every tier (`test_calibration.py`) and
  `NAMED_MOVES` changed. The pairs come from the contract and the odds are held to
  `contract/fixtures/clash_vectors/`; the base rates, the block column and the
  opening's length are held to the game's files by `tests/unit/balance/test_clash.py`,
  so a retune of any edits both sides.
- The armed stack (RFC 0016 A1, proposal D-STACK and D-ARMCAP, not yet in ARCHITECTURE.md):
  `balance.check.check_stack` fights a candidate with the held skills a body could arm beside it
  (effects concatenated, held first, one `fight.simulate` against a cached shared baseline) and
  `invention/stack.py` picks them (`select_stack`: the strongest `armed_cap(level) - 1` held skills
  by `budget.power_total` at the crossing's tier, the candidate counting toward the cap, so
  `stack_size` is at most `armed_cap(level)`) and records the verdict on `invention_job`
  (`stack_code`, `stack_delta`, `stack_size`, `stack_unmodeled`; never read to gate, and never
  `balance_code`). Pricing is awaited as the last act of `offer_service._collect`, through
  `offer_service._price_stacks`, after `mark_offer_ready`, so the offer's ready-time is unchanged.
  There is no detached task, registry, switch or dedicated drain: the collection stays in
  `_COLLECTING` until pricing returns, so a repeat request joins it and `drain_offers` covers it.
  One stack sim at a time per process (`stack._stack_gate`, width 1) and no session open across it.
  Cancellation is not shielded: no writer task, no `asyncio.shield`. A cancelled collection frees the
  gate while the sim's worker thread, which a cancel cannot interrupt, may still be finishing; nothing
  it returns is written. Only an `offered` candidate with a crossing is priced; a candidate demoted at
  the offer deadline keeps NULL columns, as does a crossing grant, a failed pricing (`offer_stack_failed`)
  and a collection cancelled mid-simulation or mid-write (`offer_stack_lost`, re-raised unchanged). A
  cancel before COMMIT is sent writes nothing; a cancel inside or just after COMMIT may leave the row
  written, and `offer_stack_lost` can then name a job that was priced (accepted, nothing gates on the
  columns). A repeat `request_offer` after the collection finished re-prices an unpriced row. `ARCHITECTURE.md` is untouched (C1 owns it).
  Tests pin it off (`stack_pricing_off`, autouse in `tests/conftest.py`);
  `stack_pricing_on` opts in.
- The gap curve (`balance/gap.py`, imported directly, not re-exported) — RFC 0012
  D-GAP. Its golden vectors are `contract/fixtures/gap_curve/`; a `GAP_SCALE`
  retune edits them in the same change.
- Invention — RFC-scoped (A5/A6): recorded and live model clients, provenance
  logging, and job persistence in `invention/`; `floors/persona_source.py`
  ships only `RecordedPersonaSource`, and a persona's live line is a job
  (`services/generation_job_service.py`, RFC 0010 S3), not a second source.
  A motif crossing no longer enqueues an invention job: a player's or the
  boss's crossing on an ordinary floor banks one `crossing_bank` row and grants
  nothing, and on a boss or miniboss floor (`curves.is_test_floor`) it banks
  nothing (RFC 0017 A1, D-ONEDOOR and D-TESTFLOOR, proposals, not yet in
  ARCHITECTURE.md; see "The crossing bank" below)
- Floors (`floors/` — layout, roster, rumors, service, store, fill, writers,
  document_migration, document) — D-FLOOR
- Personas (`floors/personas.py`, `floors/persona_source.py`) — D-NPC
- Persistence (`models/`, `db/`, `alembic/`)

## What this never does

- Never runs on the frame hot path (D-SPLIT) — Godot owns real-time state.
- Never talks to Godot over the network except the one raw WebSocket at
  `GET /worlds/{world}/link` (`api/link.py`, C1 of RFC 0001) and the two HTTP
  floor routes; no Socket.IO server exists in this tree, and D-LINK's "keep
  Socket.IO for browsers" is satisfied by adding none until the tree viewer
  needs one.

## Deployment model

One oracle process serves one world, and the database holds only that world
(D-WHEEL: "A world is the oracle instance's one world"). `settings.world_id`
(`ISEKAI_WORLD_ID`, default `world-1`) names it, and `core/worlds.py`'s
`require_known_world` and the link in `api/link.py` refuse any other name. There
are no tenants. The template's `core/tenants`, `api/organizations` and
`api/memberships` remain, but `TenantIsolationMiddleware` is not installed in
`main.py`, the game routes are exempt from it, and the only tables with an
`organization_id` are the template's `document` and `membership`. So:

- A migration runs over the whole database by design; `a6d3f9c1b724` and
  `b3f1e6d20a47` scan whole tables and update by row id, and the later ones
  take an operator actor allowlist, never a tenant. An operator's actor
  allowlist or dry run in a migration is a data-safety control, not a tenant
  scope.
- A setting that changes generated floors, `ISEKAI_SPAWN_ATTRIBUTES` and
  `ISEKAI_FLOOR_POINTS` above all, is a per-process deployment switch, not a
  per-tenant rollout.
- Per-tenant gating, tenant allowlists and tenant-scoped shadow modes are not
  applicable. A finding that asks for one is settled by citing this section.
  Dry runs, audit rows and rollback paths that do not depend on a tenant still
  apply.
- The mixed-version risk is between the game build and the oracle build. The
  reader-first deploy order covers it: the oracle on every instance first,
  then installed game builds (`contract/README.md`, "Capabilities on hello",
  "Rolling deploy"; "Floors" below).

Two Settings entries, `ISEKAI_TYPED_EFFECTS` and `ISEKAI_SHAPE_EFFECTS`, still
say to keep the flag off in production "until tenant routing" or "tenant-scoped
rollout" is enforced. That is a standing condition on those two dev-only flags,
unchanged here, and it does not make tenant gating a requirement for any other
change.

## Module map

- `api/` — FastAPI routers (admin, documents, floors, health, link, memberships, organizations, ping, users)
- `balance/` — stat-level Monte Carlo: modeled, stats, policies, fight, check — D-SIM; `gap.py`, the one gap curve — RFC 0012 D-GAP; `clash.py`, the clash's odds and draw, `game/combat/clash.gd`'s twin — RFC 0020 A2; `check.check_stack`, the armed stack's verdict — RFC 0016 A1, with `invention/stack.py` (which held skills, the width-1 sim gate, the row write); `offer_service._price_stacks`, awaited by `_collect`
- `contract/` — mirrors the root `contract/` JSON Schema (common, effect, event, floor, motif, skill, validate)
- `core/` — template-derived infra: config, auth, permissions, tenants, logging, metrics, middleware, pagination, storage
- `db/` — base, session, retry
- `domain/` — pure-function domain math with no I/O (`credit.py`) — D-CREDIT; `run_record.py`, the run's record as facts and folds, and `PreviousRun`, that record as the next rotation reads it — RFC 0010 D-MEMORY; `rounding.py`, the half-away-from-zero rounding both runtimes agree on (the depth curves and the displayed proficiency percent, #784); `armed_cap.py`, the armed count's fixed curve on run level, imported directly — RFC 0016 D-ARMCAP, proposal, not yet in ARCHITECTURE.md; its golden vectors are `contract/fixtures/armed_cap/`; `skill_xp.py`, `held_cap.py` and `upgrade_share.py`, the skill XP an offer costs (and, in `skill_xp.py`, what a crossing earns, `skill_xp_earned`), the held cap and the upgrade share, each imported directly — RFC 0017 D-SKILLXP / D-HELDCAP, proposals, not yet in ARCHITECTURE.md, starting values, tuning; their golden vectors are `contract/fixtures/skill_xp/`, `held_cap/` and `upgrade_share/`; `skill_xp_track.py`, one body's skill XP state in its run folded from banked crossings — RFC 0017 A2; `placed.py`, the placed attribute layer's math (the refusal check, the body-wide unspent balance, the sum onto the neutral scale, the death decay; `POINTS_PER_LEVEL_UP` is an E1 placeholder) — RFC 0017 A3, proposal D-PLACED, not yet in ARCHITECTURE.md
- `floors/` — floor generation, personas, rumors, depth curves — D-FLOOR, D-NPC; `store.py`, the one reader of a stored floor row, with and without its row lock; `fill.py`, fill-on-read (`read_floor`), the in-memory fill of the contract fields a stored document predates; `document_migration.py`, the operator command's audited write of that fill and its rollback; `writers.py`, the three writers that may change a stored document after it is first served; `rotation_moves.py`, the rotation grammar's validator (budget, lineage, refusal codes), its `world_record.moves` codec and one floor's view of the moves — RFC 0010 A5, D-GROW; `answer.py`, the world's answer derived from a dead run's weighted kills and its decay — RFC 0013 A4; `lost.py`, the lost persona's descriptor (`StoredLost`), her name and epithet, minted from the run that turned the wheel — RFC 0019 A2; `turn.py`, the world's rotation and the turn a `death` close runs — RFC 0010 D-WHEEL — and `previous_run`, the run that turned the wheel to a rotation, read from its `world_rotation` audit row, served by the partial expression index `ix_activity_log_world_rotation` (#596); `rumors.py`'s `mint_record_rumors`, that run's record as `about: player` rumors, minted only for the lost persona's floor and `lost.facts` of them (`count`), told only by her — RFC 0010 D-MEMORY, RFC 0019 A3; `stat_block.py`, the attribute block and resistance a generated hostile, boss or persona carries under `ISEKAI_SPAWN_ATTRIBUTES` — RFC 0012 A2 — the world's answer raised onto a hostile's and the boss's (`apply_answer`) — RFC 0013 A5 — and the blow type a tabled hostile archetype's spawn carries (`BLOW_TYPE_BY_ARCHETYPE`, `blow_type_for`) — RFC 0014 A2; `encounters.py`, the point pool a floor spends on ranked encounters under `ISEKAI_FLOOR_POINTS`, in place of the roster's packs — RFC 0021 A1
- `models/` — SQLModel tables; `crossing_bank.py`, one banked crossing per row — RFC 0017 A1; `run.py`'s `skill_xp`, each body's skill XP in its run — RFC 0017 A2; `placed_attribute.py`, one attribute of a body's placed layer per row — RFC 0017 A3
- `motifs/` — compiler, conditions, engine, evaluators, loader, tracker — D-MOTIF; `run_summary.py`, the run's record as one bounded prompt section; `selection.py`, which motifs a level-up offer invents from (held motifs excluded, one per primary verb, then by rank, #773); `window.py`, the turn trim and the persisted window's mining floor (`MINING_WINDOW_EVENTS`, a mineable body's newest own events, #773)
- `services/` — membership, motif tracker, organization, user, credit, link services, `crossing_bank_service` (writes the bank rows and owns `crossing_banked` and `crossing_bank_skipped_test_floor` — RFC 0017 A1), `ingested_event_service` (`claim_events`, the one claim on the `ingested_event` replay ledger every frame and event fold takes — RFC 0017 A3), `skill_xp_service` (accrues skill XP after the bank commit, reports it for the refresh, and opens and consumes a resolved offer's XP, owns the `skill_xp_*` log events — RFC 0017 A2, A4), `rite_bank_service` (the bravest's banked rite: the bank marker, the rite shown as a card at delivery, the guarded consume at resolution, owns `offer_rite_shown`, `offer_rite_consumed` and `offer_rite_not_granted` — RFC 0017 A5), `placed_service` (applies a `placement` and decays the placed layer at death, owns `placement_applied`, `placement_refused`, `placement_replayed` and the `placement` and `placed_decay` audit rows — RFC 0017 A3), retention (operator prune command, #210), `kind_boundary` (the `generation_job` and `model_call` kinds this build decodes, one source for the redrive filter, the startup guard and the rollback command `kind_boundary_cli`, #597), `run_service` (bind, close and fold the run — RFC 0010 D-RUN; `fold_shaped` counts a `world_shaped` frame under a claim taken after the run lock — RFC 0012 proposal A8; `fold_kill` weighs a player's kill from a `death` frame the same way — RFC 0013 A3), `generation_job_service` (the shared `generation_job` table's runner and one handler per kind: persona lines — RFC 0010 S3, floor names — A3, the account from above — A4, the rotation grammar's moves — A5, floor five's taunt prepared on entering floor 4 or 5 so that `taunt_service` can release it on the besting frame's own reply — D-TAUNT, #1256)
- `skills/` — budget, clamps, validator — D-BUDGET, D-GEN
- `tests/` — conftest.py + unit/, integration/, fixtures/, helpers/, mocks/

## Gate commands

Run from `oracle/`:

```
uv run ruff check
uv run ruff format --check
uv run mypy --strict isekai_oracle
uv run pytest
```

`pytest` spins up a real Postgres via the docker-compose harness at
`tests/docker-compose.yml` through `pytest-docker` — not SQLite, not mocks —
and enforces a 90% coverage gate (`--cov-fail-under=90` in `pyproject.toml`).

Leaked harness containers (#900). `docker_services` runs `down -v` only after
its `yield`, and only when the worker refcount reaches 0, so a run that never
gets there leaves its postgres container, network and anonymous volume up: a
SIGTERM or SIGKILL of the controller, a setup command that raises, or an xdist
worker that crashes and never decrements the refcount. Each run's compose
project is `pytest_pytest-<n>_<8 hex>`, unique per run, and its container
carries `dev.isekai.harness=oracle-pytest` and
`dev.isekai.harness-owner=host/pid/start/pidns/boot_id/pgid`, naming the pytest
controller and its process group. The first worker of the next DB-using run sweeps before its own
`up`
(`isekai_oracle/tests/helpers/docker_sweep.py`): it removes, with their
network, only harness-labelled `pytest_*` containers of service `postgres`
whose owner is proven dead, meaning the same host, boot id and pid namespace
as this run, and a pid that is gone or now belongs to a process with a
different start time, with the owner's process group also gone. A live or
unverifiable group is spared because an xdist worker may still be using it.
Anything it cannot prove is spared and stays until removed by hand: another
host, another pid namespace, an earlier boot, no `/proc`, a live owner, and
every container from before this change (no harness label).

- Audit trail: `harness_sweep_removed` (INFO; `project`, `container_ids`,
  `container_names`, `owner`, `reason` `pid_gone`/`pid_reused`,
  `networks_removed`), `harness_sweep_spared` (DEBUG), `harness_sweep_skipped`
  (INFO; `disabled`, `remote_docker_host`, `no_docker_cli`),
  `harness_sweep_failed` (WARNING; `step`, `error_class`, `detail`). The
  sweep fails open: a docker error is logged and the run goes on. Any removal
  also raises one `harness_sweep_removed: <projects>` warning, which shows in
  the pytest warnings summary, xdist included. The INFO lines show live with
  `-n 0 -o log_cli=true -o log_cli_level=INFO`, or in a failing test's
  captured setup log. Cleanup is opt-in: set `ISEKAI_HARNESS_SWEEP=1` to enable
  it. Unset or other
  values log `harness_sweep_skipped` with reason `disabled`, which is useful on
  a shared or forwarded daemon or in a sandbox with its own pid namespace. A
  `DOCKER_HOST` that is not `unix://` skips it too.
- Telling live from stale by hand: read the owner label
  (`docker inspect --format '{{index .Config.Labels "dev.isekai.harness-owner"}}' <name>`)
  and run `kill -0 <pid>` and `kill -0 -<pgid>` only when its host, boot id
  (`/proc/sys/kernel/random/boot_id`) and pid namespace
  (`readlink /proc/self/ns/pid`) match yours. Both the controller pid and its
  process group must be gone. A container from before this
  change has no owner label: it is stale when no pytest process is running and
  it is older than a typical run.
- Safe to remove by hand: a stale `pytest_*` project, as
  `docker rm -f -v <container>` then `docker network rm <project>_default`.
  Never remove `isekai-oracle-postgres`: `scripts/db-up.sh` and
  `scripts/loop-test.sh` share it, and the sweep never selects it.

## Floors

A boss floor's roster places no hostile spawn, so the boss is its only hostile
body, and a miniboss event's room is vacated (`roster.vacate_rooms`, a
post-step run before any `roster_mix` shift) while every other chamber keeps
its pack (D-CADENCE as amended by #1043). Every chamber still makes its one
archetype draw, so no other pack's archetype or block moves; neutral spawns are
untouched. The offline mirror in `game/floors/local_floor_generator.gd` also
places no hostile on a boss floor or in a miniboss event's room, but it always
spends a point pool (below), so any other chamber there may stand empty. Stored floors keep the packs they were built with.

The defeat shares (RFC 0015 A3, proposal D-DEFEATPAY, not yet in ARCHITECTURE.md)
are generated by `curves.pool_on_defeat`, from the two named constants
`POOL_ON_DEFEAT_NON_BOSS` and `POOL_ON_DEFEAT_BOSS` (two tiers; the boss pair is
an E1 placeholder), mirrored in `game/floors/local_floor_generator.gd` and held by
`contract/fixtures/pool_on_defeat/01_vectors.json`. A stored floor is never given
the field: `fill.py` does not backfill it, so absent means no refund. Reader-first:
this build on every instance before any game build reads the field (B2).

A stored floor document is immutable. `floors/service.py` never regenerates
one: `generate_floor` returns the stored row when it exists (even under a
different seed), and `read_floor` (`floors/fill.py`) fills in only the
contract fields a stored document predates, leaving every field already present
byte-identical. The player may be standing in these rooms — regenerating would
move them.

Three writers (`floors/writers.py`) may change a stored document after it is
first served, and each moves only what it names. `apply_backfill` retires a
killed static persona and adds the replacement and its spawn; it raises
`ValueError` for a wanderer (a persona carrying a `kind`, RFC 0019 A3, below). `apply_persona_text`
(RFC 0010 S3) rewrites one persona's `text` and sets its `source` to `model`,
never the count and never `source: recorded` (absent means recorded).
`apply_floor_name` (RFC 0010 A3) sets the document's one `name` field and
nothing else, once: a floor that already has a name is left as it is, and a
floor the previous run never reached has none. The jobs that call these two are
enqueued by `generate_floor`'s winning insert under the same
`GenerationOptions.persona_jobs` gate (`None` follows `ORACLE_MODEL_MODE=live`),
the floor-name job only from rotation one and only for a floor the previous run
touched, so a floor's persona lines and name can change after it is first
served. A read-modify-write of a floor document takes its row lock through
`floors.store.read_record_for_update`, which refreshes the row with
`populate_existing=True`: sessions use `expire_on_commit=False`, and `FOR
UPDATE` alone does not refresh a row a session already holds in its identity
map. A floor-migration rollback (`rollback_floor_migration` in
`floors/document_migration.py`) refuses, with `RuntimeError("floor document
changed after migration; refusing unsafe rollback")`, on any floor whose stored
document no longer equals the audited `after` — so it is refused, failing safe,
on a floor whose personas were rewritten or that was named after the migration,
as it already was after a backfill.

Adding a `GenerationJobKind` is a rolling-deployment boundary. Drain workers
that predate the kind before enabling the producer gate. Once a row of the new
kind exists, rollback to a worker that cannot decode the kind is forbidden. A
worker that boots beside such a row leaves it alone (the redrive restarts only
the kinds it decodes) and logs `unknown_row_kinds_present` once at ERROR; before
rolling back, run the rollback check under Management commands, which reads the
kinds from the enums, not from a list written here. `ModelCallKind` is the same
boundary.

A floor document gaining optional fields is a boundary of the same kind. An
oracle that predates `attributes`/`resist` on a spawn, persona or boss (RFC 0012
S2) refuses a stored floor carrying one (`extra="forbid"`), and so does an
installed older game build (`unexpected key`); ship this build everywhere
before anything writes a block. `contract/README.md` "Attributes and resistance
on hostiles" records the hazard.

RFC 0019 S1 is a boundary of the same kind: an oracle that predates persona `kind` refuses a stored floor carrying one, and an older game build refuses it too. `contract/README.md` "Retiring `respawn_after_ticks`, and a persona's `kind`" records the deploy order and the writer stop (#1125).

RFC 0012 proposal S4 adds the same kind of boundary three times: a floor's
optional `ambient` and `resilience`, the `shape` effect form, and the
game-to-oracle `world_shaped` link frame. The game now emits the frame from a
`shape` effect (B9, #701, RFC 0012 proposal). Only a
rotation's `lean` (A9, #705, D-LEAN in ARCHITECTURE.md;
see the rotation grammar below) generates a floor's `ambient`
or `resilience`, through `build_remembered_floor_document`'s moves; plain
`build_floor_document`, fill-on-read, the floor migration and the writers
never name either floor key. A8: the oracle folds
it into the run's record as a bounded count (RFC 0012 proposal D-LEAN); see
"What a run shaped" below. A7 (#695) lets the model invent a shape, but only
behind `ISEKAI_SHAPE_EFFECTS` (default off; see Settings). The order is the
oracle on every instance, then installed game builds, before B9 (#701), A2
(#690) or A9 (#705) write anything. That order is a procedure, not a
mechanism: nothing stops an out-of-order writer, so the tickets that first emit
`world_shaped` or grant a shape skill (B9, A7 #695, A9) own a capability gate;
A7 relies on #739's, below, and adds none. A9's lean writes only floor-document
fields over HTTP, so its gate is waived by procedure; see "A lean's rolling
deploy" under the rotation grammar below.
Stored floors are never edited, so there is no migration. `contract/README.md`
"The shape effect, the floor's ambient and resilience, and the world_shaped
frame" records the hazard in full.

On the link that capability gate now exists (#739, RFC 0012 proposal):
`hello.capabilities`, what each side can read, with `api/link_capabilities.py`
as the oracle's half. A `LinkConnection` holds what its game declared on its
latest hello; `send_grants` withholds, and `send_offers` drops, any skill
carrying a `shape` (`skill_needs`) unless that game declared `shape_effect`
(the `mined_motif` member below gates a grant's document, not the grant).
A withheld grant is never recorded as dispatched, so it stays owed and every
later send re-evaluates it; an offer left with no candidates, `evolve` or
`fuse` goes out exhausted (a candidate-only offer is unchanged). Each refusal logs `link_capability_withheld` at INFO, once per
`(surface, skill_id)` per socket, and never closes. The oracle lists
`world_shaped` in its reply hello only when the game's hello carried the
field, so an older game gets the hello it always got. The deploy order is the
oracle on every instance, then installed game builds: a game that sends the
field to an oracle that predates it is refused with 1008 and, rebuilding a
fresh hello on every connect, close-loops. Rollback rule, an operator
procedure because the bootstrap cannot be gated by the field it introduces:
once any game build that sends `hello.capabilities` is installed, rolling the
oracle back below this capability build, or running a mixed-version replica
set, is forbidden; rollback to oracle build X is allowed only if no installed
game build that sends `hello.capabilities` is newer than X. A7 and B9 cite
`contract/README.md` "Capabilities on hello" for their gate; A9's is waived
(its lean is not on the link).
#781 adds a second member, `mined_motif`, a grant-level document rather than
a skill-level need: `link_service._grants` resolves the stored document of
each `mined:` trigger from `mined_motif` in one query
(`motifs/loader.resolve_mined_motifs`) and carries it in `OwedGrant`, and
`send_grants` adds a `motif` key, dumped by `motifs/export.motif_document`,
only when the filtered grant still carries one. A `mined:` trigger with no
active row, a row that no longer compiles, or a document naming another id
sends the grant without it and logs `link_grant_motif_unresolved` at WARNING
(`motif_id`, `actor`, `skill_id`). `GameCapabilities.filter_grants` strips the
document for a game whose hello did not list `mined_motif` (surface
`grant_motif`) and holds the grant, never recording it as dispatched, on a
socket with no hello yet (surface `grant_motif_held`). Resolution runs before
the filter, so a grant that stays owed is resolved again on each send. A
stripped grant, and one sent without a document because its row did not
resolve, stays owed: it is tracked per `(actor, skill_id)`
(`ActorDelivery.attempts`, reasons `motif_stripped` and `motif_unresolved`), an
ack settles its seq but not the skill, and a hello resends it complete once the
document can go whole. After 3 hello dispatches (`MAX_DEGRADED_HELLOS`: 3 sends
in total when the first dispatch is at a hello, 4 when it was on an event
reply) it is marked undeliverable, with one `link_grant_undeliverable` WARNING
and one `link_grants_undeliverable_total` increment; the `GrantedSkill` row
stays stored. The deploy order is the same, the oracle on every instance and
then installed game builds, under the same rollback rule. #786 adds a fourth
member, `grant_report`, declared by the game and never advertised back: for a
game that lists it an ack never makes a grant delivered, only an `applied`
`grant_report` from a connection that hosts the actor does. A `refused` report
(`frame_invalid`, `apply_failed`, `motif_refused`) keeps the grant owed and
resent complete (`link_grant_refused` WARNING, `link_grant_reports_total`), a
grant with no report is flagged `unreported`, and refused and unreported grants
share the same cap. Same reader-first order and rollback rule.
#784 adds a third member, `skill_proficiency`: a `refresh` may carry
`skills`, the absolute `{id, proficiency}` set of the skills its `actor`
holds (at least one entry, never null, ids unique, `skills_duplicate_id`),
which the game applies update-only. A credited fire marks its actor due
(`link_service.pending_actor_skills`, claimed per socket by the actors it
hosts) when `domain/rounding.round_half_away_from_zero` of the figure moved
or the skill left zero (`SkillProficiencyDelta.proficiency_before`); the
reply drain merges it into a due growth refresh or sends it alone
(`send_actor_skills`). A `panel_resolved` paid with a skill is followed,
after its ack, by a push for a body the socket's hello names; that push
swallows any non-disconnect failure, rolls back, logs
`link_skills_push_skipped` and re-marks the actor due. Every hello sends each
named actor's figures (`send_hello_vitals`, `skills=True`), so a hello costs
one more `granted_skill` read per hello actor.
`GameCapabilities.filter_proficiencies` withholds the field from a game that
did not list the member, before its first hello included, and logs `link_capability_withheld`
(surface `skill_proficiency`) once per skill per socket; the rows are still
read so each skill can be logged. Every refresh makes the game re-fetch its
floor when the floor matches, so a live push costs at most one re-fetch per
displayed-percent step, plus one each time a skill leaves zero. A sacrificed
row clamps at 0.0, so a second payment in the game's one-round-trip window
(before the push lands) costs nothing more. Same reader-first order and
rollback rule: once any installed game build lists `skill_proficiency`,
rolling the oracle back below this build, or running a mixed-version
replica set, is forbidden.
RFC 0015 S4 adds a sixth member, `offer_entries`, declared by the game and
never advertised back. It gates an offer's `evolve` and `fuse`, a pick's
`evolve_id` and `fuse_ids`, and a grant's `retires` (proposals D-EVOLVEPICK and
D-FUSE, not yet in ARCHITECTURE.md). `GameCapabilities.filter_candidates`
returns a `FilteredOffer`: it strips the entries for a game that did not list
the member (surface `offer_entries`, once per socket, a fuse logged under the
composite `"elder+younger"` in `skill_id`) and recomputes `exhausted` through
`link_offer.offer_exhausted`, the one definition (no candidate, no `evolve`, no
`fuse`). A4 emits `evolve`, through `mark_offer_ready(...,
entries=OfferEntries(...))`: `_collect` always lists up to three held skills at
or above `skill_progress.EVOLVE_USAGE_GATE` (25.0), strongest first. Emission
has no setting. The capability filter is what withholds it from a game that has
not declared `offer_entries`; the game declares it from B6 and #1015. An
`evolve_id` pick reaches `resolve_offer_choice` as `skill_id=None` with an
`EntryPick`; it is vetted (read-only), claimed against the entries
issued on that offer, then the candidates are retired and the successor is
queued through the passive route's own `evolved_at` claim: the child is
granted, the parent kept. That keep is the legacy bare pick's only (RFC 0017 A4,
R4): the passive route's child now replaces its parent, and an upgrade candidate's
pick retires its parents (see "The offer built from the bank" below). The issued record is a bounded in-process map in
`link_service` (`MAX_ISSUED_OFFERS`, oldest evicted as
`link_offer_entries_dropped`), whole offer consumed by the first accepted pick
and lost on restart (the pick then takes the game's canned fallback), with
eligibility still recomputed at pick time. Any refusal is the existing
`offer_choice_unknown_skill` no-op, its log naming `evolve_id` or `fuse_ids` and a
`reason`. Same reader-first order and rollback rule.
RFC 0017 A2 adds `skill_xp`, the eighth member of the closed enum, declared by
the game from B1 (#1066) and never advertised back: a `refresh` may carry
`skill_xp {earned, required}` (see "Skill XP" below), and
`GameCapabilities.filter_skill_xp` withholds it from a game that did not list
the member, before its first hello included (surface `skill_xp`, once per
socket, empty `skill_id`). Same reader-first order and rollback rule, plus
migration `e4a9c2f81b36` first; `contract/README.md` "Capabilities on hello"
records the deploy order.

RFC 0015 A5 (proposal D-FUSE) fills the other half. `fuse` is emitted: `_collect`
lists up to three pairs of held skills whose pair count has reached
`skill_progress.FUSE_PAIR_COUNT` (5, an E1 starting value), from the one definition
`skill_pair_service.fusable_pairs`, and records them in the same issued record.
The counts live in `skill_pair_count`, one row per unordered pair in canonical
elder-first order (`granted_at`, then id), incremented in `link_service.ingest_events`
for the *credited* events only (a replayed frame cannot count twice) by three
signals, each counted once per event (`domain/skill_pairs.py`): both ids in
`skills_fired`, an event's `ctx.infused_type` against a held skill carrying a simple
effect of that type, and a chain skill whose `from` event sits in the persisted
`ActorEventWindow` within its `window_turns` (the game does not apply chains until
B5, so only the first two count in a real run today). A pair is not counted, listed
or fusable when either skill is in the other's lineage or both share a `motif_id`
(a fire credits every skill of one motif), when an unfinished job names either, or
when the elder's trigger is a retired mined motif (the child inherits it; no fresh id
is minted). The pair counter folded at ingest is best-effort: a failure logs
`skill_pair_record_failed` and skips the batch's counts, and never aborts the batch
that carries the credit and the grants; only a failed commit rolls the session back.
A `fuse_ids` pick is vetted (reads only), claimed against the issued record, then
`invention_service.enqueue_fusion` locks both parents sorted by id and queues one job
with `parent_skill_id` the elder, the new nullable `second_parent_skill_id` the younger
and no `offer_id`. A pick is refused as `not_declared` when its socket's game did not
list `offer_entries`: the issued record is made before the capability filter, so a game
that never saw the entry still has one. The job is budgeted at `skills.budget.fusion_basis`,
the `(tier, depth)` of the parent with the larger `compute_budget`, carried as an explicit
`_Ancestry.budget_depth` (and `JudgeContext.budget_depth` in the evaluation), because
the fused skill's lineage, `[*elder.lineage, elder.id, younger.id]`, is two longer than the
elder's and the plain formula would out-spend both parents. `_grant` deletes both parents,
their pair counts and writes one `skill_fusion_retirement` audit row in the grant's own
transaction; a parent gone by then fails the job (`FusionParentGoneError`), and a rejected,
failed or bound-cut fusion changes neither parent. A producer of `retires`: `OwedGrant.retires`
is derived from the granted job row on every `_grants` call, so a `hello` resend carries it every
time, and `send_grants` withholds, never strips, that grant from a game that did not declare
`offer_entries`: the oracle has already deleted the parents, so a game that reconnects from a
build that no longer declares the member after a fuse or an evolve was picked keeps the parents and is not
sent the fused child until a build that declares it connects. The export of a *successful*
fusion reads "lineage not recorded" (both parents are gone, as for an evolve whose parent
died); only failed and rejected fusions re-judge at the fusion basis. `skill_pair_count` is lock
rank 6a (`db/LOCK_ORDER.md`). Two ceilings bind later edits: `invention.service._work` sits at
the lint caps (complexity 10, 12 branches, 50 statements) and any net-positive edit to it
fails the gate (`_resolve_ancestry` and `_Ancestry` exist to keep it net-zero), and
`ingest_events` is at complexity 10, so the pair step there is a plain call.

What a run shaped (RFC 0012 proposal A8, #699): a `world_shaped` frame from a
`player:` actor with `cell_count > 0` adds one count to the open run's record
under an optional top-level `shaped` key, `{"<floor>": {damage_type: n}}`,
left out while nothing was shaped, so `empty_record()`, `RECORD_VERSION` and
every stored row are unchanged and no migration exists. It keeps the
`MAX_SHAPED_FLOORS` (64) shallowest floors by numeric order and saturates each
count at `MAX_SHAPED_COUNT` (99,999); cells, ticks and the actor are never
stored, and a shaping makes no `floors` entry, so `touched` and `has_facts`
ignore it. The count is idempotent: `run_service.fold_shaped` claims the
frame's replay key in `ingested_event` after locking the run row, in the
fold's own transaction, and a lost claim rolls back and logs
`run_shaped_replayed`. A9 (#705) reads it through `run_record.shaped_counts`
(`rotation_moves.record_shaped_floors`) and renders it with
`motifs/run_summary.shaped_section(..., heading=False)`, called only by the
rotation job (`services/generation_job_service.py`); see the rotation grammar
below.
Rolling deploy: an oracle that predates A8 drops `shaped` on its next fold
write while the claim row survives, so a lost count is never retried; the game
emits `world_shaped` from B9 (#701, RFC 0012 proposal), and B9's deploy must
follow every oracle instance's upgrade to A8.

What killed the dead (RFC 0013 A3, #800, D-KILLS, not yet in ARCHITECTURE.md;
its restatement is the RFC's ticket at `docs/rfcs/0013-the-mist-and-the-answer.md:334`):
a `death` frame whose killer is a `player:` body and whose victim is not
(`run_record.kill_facts`; hostiles, the boss, personas and the bravest all
count) adds `min(overkill, KILL_OVERKILL_CAP)` (5.0, tuning) to the open run's
record under an optional top-level `weighted_kills` key,
`{"<floor>": {"verbs": {verb: w}, "types": {damage_type: w}}}`, under the
killing verb and, when the blow was typed, its damage type. Kills by an enemy,
an NPC, a follower (an `npc:` body) or a hazard (`hazard:<type>`) add nothing,
nor does a player's death, and a frame without `overkill` or `verb` (a game
from before RFC 0013) is no figure. Weights add as integer milli-units
(`KILL_WEIGHT_SCALE`), so the fold is order independent and an overkill is
quantised to 0.001; each saturates at `MAX_KILL_WEIGHT` (99,999.0) and the
`MAX_KILL_FLOORS` (20) shallowest floors are kept, sized to the headroom
`MAX_RECORD_CHARS` leaves (raising that bound is a cross-runtime change to
`game/run/local_record.gd`). Like `shaped`, the key is left out until the
first counted kill, so `empty_record()`, `RECORD_VERSION` and every stored row
are unchanged and no migration exists, and a kill makes no `floors` entry, so
`touched`, `has_facts` and every D-MEMORY rendering are byte-unchanged; A4
reads it through `run_record.weighted_kills`. The weight is idempotent:
`run_service.fold_kill` claims the frame's `"death_kill"` replay key in
`ingested_event` after locking the run row, in a second fold of its own beside
`fold_death`'s unclaimed persona and bravest facts, and a lost claim rolls
back and logs `run_kill_replayed` (`actor` is the killer, `victim` the body
that fell). Rolling deploy: an oracle that predates A3 drops `weighted_kills`
on its next fold write while the claim row survives, so a lost weight is never
retried; ship this build to every oracle instance before any game build with
B2 (#799) sends the figures.

RFC 0012 A6 (#686, D-TICKS in ARCHITECTURE.md) is a hard
cutover, not a reader-first boundary. A simple effect's `duration` is
`"instant"`, `"while"` or `{"turns": n}` and a chain's `window_ms` is
`window_turns`, each in the acting body's own turns. Migration `a6d3f9c1b724`
converts every stored skill and every `offered` invention candidate
(`max(1, ceil(ms / 700))`); its downgrade refuses while any stored document
carries the turn form. Restart the oracle and rebuild the game together; an
older build rejects the other side's chain and timed skills, and a frame the
game rejects is not applied (for a game that does not list `grant_report` the
game's next ack is cumulative and can still cover it, so the oracle may count
the grant delivered until it restarts; a game that lists it reports the
refusal and the oracle resends).
`contract/README.md` "Time in effects" records it.

Only generation writes a block (RFC 0012 A2, `floors/stat_block.py`), and only
unless `ISEKAI_SPAWN_ATTRIBUTES` is `false` (default on; see Settings). Each body's block
is keyed on that body: a hostile on its room (`spawn-attributes`), the boss on
its room (`boss-attributes`), a persona on her id (`persona-attributes`), and
her neutral spawn copies hers (`personas.spawn_for`). None of those streams is
a module's shared one or the existing `boss`/`persona` stream, so, absent the
world's answer, a gate-on floor is the gate-off floor plus its blocks, byte for
byte; under an answer (RFC 0013 A5, "The world's answer" below) every chamber's
archetype is redrawn by a weighted draw, so that equality no longer holds. The
answer is a post-step on a hostile's and the boss's block
(`stat_block.apply_answer`), after the six keyed draws, so it shifts no stream;
personas never take it. Resistance is a
static archetype table over `heat`, `chill` and `shock`; `dark` and `light` are
never derived, and an untabled archetype (every persona) carries no `resist`
key. The gate is read once per build, at `generate_floor` and at the backfill
job (`MintContext.stat_blocks`); fill-on-read, the floor migration, the three
writers and every validator never derive a block and never read the gate, so a
stored floor without one keeps none, and `apply_backfill` writes whatever block
the drafted replacement holds. The game twin (B3, #696) lives in
`game/floors/local_floor_generator.gd`: it re-types the bias and resist tables
and the curve constants (`curves.ATTRIBUTE_BASE`, `ATTRIBUTE_PER_FLOOR`,
`BOSS_ATTRIBUTE_LIFT`), gated like the producer by the game's
`--spawn-attributes` launch switch, which is independent of the oracle's
setting and stays default off (off, a ranked hostile's points are bought onto a
neutral block and nothing carries `resist` or `blow_type`), so the two defaults
now differ. Its parity vectors are
`contract/fixtures/stat_block/01_tables.json`, held to this side's constants by
`tests/unit/floors/test_stat_block_parity.py`. Python's `randint` is still not
bit-portable to Godot, so the draws do not port: only the tables and constants
do. The oracle gate ships on (RFC 0013 A1, proposal D-SPAWNATTR, not yet in
ARCHITECTURE.md); the mirror gate is independent and stays off.

Rolling deploy: shipping the gate on makes an ordinary oracle deploy cross the
reader-first boundary above. Before deploying this build, every installed game
build must be S2 (#728) or later, or the deploy must set
`ISEKAI_SPAWN_ATTRIBUTES=false`. The setting is per-process, so a mixed-replica
rollout is itself a rolling change, and startup logs its value once at INFO on
every replica. A stored floor is never edited, so turning the gate off again,
or rolling back to a pre-S2 oracle, does not remove a block already written:
that floor is unreadable there (the floor route answers 503). `apply_backfill` can add a block-carrying
replacement to a floor generated before A2, so an old floor can carry one too.
A hostile spawn of a tabled archetype also carries `blow_type` (RFC 0014 A2,
proposal D-BLOWTYPE, not yet in ARCHITECTURE.md), a static lookup beside the
resist table (`stat_block.BLOW_TYPE_BY_ARCHETYPE`: `censer-bearer` heat,
`stitched-choir` shock) set in `roster._hostile_spawn` under the same gate, drawing
nothing. It is a second boundary of the same kind: every installed game build
must be RFC 0014 S2 (#943) or later before this build deploys with the gate
on, or the deploy sets `ISEKAI_SPAWN_ATTRIBUTES=false`, which also drops
attributes and resist. A persona, her neutral spawn and the boss never carry
it, and neither does an untabled archetype. Before rolling back below S2 or
RFC 0014 S2, check whether any `floor_record.document` carries `attributes`,
`resist` or (on a spawn) `blow_type`, and require 0 rows:

```
SELECT count(*) FROM floor_record
WHERE jsonb_path_exists(document, '$.spawns[*] ? (exists(@.attributes) || exists(@.resist) || exists(@.blow_type))')
   OR jsonb_path_exists(document, '$.personas[*] ? (exists(@.attributes) || exists(@.resist))')
   OR jsonb_path_exists(document, '$.boss ? (exists(@.attributes) || exists(@.resist))');
```

The point pool (RFC 0021 A1, #1284, and A2, #1286; proposals D-FLOORPOINTS, D-ENCOUNTER, D-RANK,
D-SPEND and D-POINTWRITER, not yet in ARCHITECTURE.md). With `ISEKAI_FLOOR_POINTS` on
(default off; see Settings), `floors/encounters.py` places a non-boss floor's
hostiles in place of `roster.generate_roster`: a pool of `20 + 2 * floor` points,
at most one encounter a room of at most 4, 6 or 7 points by depth, every body a
`count: 1` spawn. The numbers are starting tuning.

- `document._hostiles` is the one branch. Off, it runs the roster, the vacate and
  the shift exactly as before, so every golden digest stands. On, a miniboss room
  is left out before anything is spent, the boss comes from
  `roster.generate_boss` and is the same boss, and nothing else on the floor moves.
- The setting is read once, on a miss, in `generate_floor` and carried by
  `MintContext.floor_points`, so the rebuild after a failed move keeps it. The
  backfill job builds no hostile and leaves it off.
- Every draw is keyed: the bias and the room order on the floor, the mix on the
  encounter, and the archetype, block, spends, unique roll and name on the entry
  (`encounter:<floor>:<n>:<member>`). A body's block uses the `spawn-attributes`
  stream, keyed on its entry instead of its room.
- The first encounter placed is reserved: at least 4 points with a heavy or a
  rare, pressing at least 2.0 (points times `gap(str, 50)`). When its draw falls
  short, the first top-ranked body's `str` is raised by the least that reaches it;
  nothing is redrawn. The game weighs bodies by points only from B1.
- A floor holds at most `floor + 2` heavies, rares and uniques, of which at most
  `1 + floor // 2` are rares or uniques (#1330). `capped_members` applies both to
  the drawn floor, before the chip raise: the reserved encounter's first special
  stays, then rares and uniques, then heavies, in placement order. Each body past
  a ceiling becomes grunts of the same points, keyed on the ordinals after its
  encounter's drawn members, so a body's place in its group is not its ordinal.
  The ceilings read depth, never a shift, and are no rule for a stored floor.
- A body's hp is five sixths of its rank's strikes (1, 2 or 3) at the floor's
  expected strike: `expected_strike(floor)`, what an untrained player's plain
  strike deals to a body at the floor's attribute base, 12 on floors 0 to 4 and
  falling to 2 by floor 53.
- `resolve_build` buys the spends once, onto a neutral block when
  `ISEKAI_SPAWN_ATTRIBUTES` is off, and holds a grunt's `con` within 8 of the
  floor's base, so a grunt falls to one plain strike at equal footing whatever its
  archetype, jitter, `guard` or the world's answer. An untrained player's fells it
  too, except on floors 30, 31 and 37, which E1 owns.
- A `roster_mix` scales the pool (D-GROW): `floor_pool(floor, shift)` takes the
  floor's summed, clamped shift once, rounded half up, before placement. Caps,
  rooms and counts are never scaled, so a seed's head-count need not follow the
  shift's direction. It applies whether or not `ISEKAI_SPAWN_ATTRIBUTES` is on.
- Logs from `floors.service`, once, for the winning insert:
  `floor_points_unplaced` (WARNING; `world`, `floor`, `rotation`, `pool`,
  `placed`, `unplaced`), when the rooms cannot hold the pool. `pool` is the
  shifted pool, or the floor's own when no move applied.
- The game's offline twin is `game/floors/local_encounters.gd` (B3), with no
  setting, no `roster_mix` and no answer.
  `contract/fixtures/point_pool/01_tables.json` holds the constants of both,
  tied to this side by `tests/unit/floors/test_point_pool_parity.py`; the draws
  do not port.

The account from above (RFC 0010 A4, D-ACCOUNT) is one paragraph per world,
rewritten after each turn. Under the same live-mode gate (`ORACLE_MODEL_MODE=live`,
`floors.turn.model_jobs_on`), a death close's turn enqueues one `account`
generation job in the close's own transaction, behind a savepoint of the
hook's view, so a failed enqueue logs `account_job_enqueue_failed` and the turn
still commits; `close_run` starts the job after the commit through the
registered scheduler. The job asks from `world_flavor`, the paragraph the world
serves now and the whole previous run's record, validates the reply as the
contract's `Account` (at most 600 characters, rejected and never cut), and
writes it into `world_record.account` as that `Account`'s JSON with a
compare-and-set on the rotation (`floors.turn.apply_account`); any failure
leaves the previous paragraph and logs `account_job_fallback`. In `recorded`
mode (the default) no account job is queued and `hello` serves the shipped
paragraph.

- `hello`'s `account.rotation` is the rotation the paragraph was *written* at,
  not the world's: 0 is the shipped paragraph (Lore 0003's last three
  sentences, `floors.turn.SHIPPED_ACCOUNT`); while the newest turn's job is
  pending it trails the world's rotation, and the next `hello` after the job
  lands carries the new paragraph. `hello` never waits on the job.
- A job superseded before its call or its write (the wheel turned again) is
  rejected and its paragraph dropped, so that run's contribution is lost; the
  next job continues from the last paragraph that landed.
- The model call is bounded by `persona_job_bound_s` (env
  `ISEKAI_PERSONA_JOB_BOUND_S`, default 120 s), the bound
  `generation_job_service._ask` applies to every generation-job kind through
  `invention.service.bounded_call` (#873), so the attempt it cuts writes one
  `timeout` `model_call` row. It takes
  one of the two shared model-call slots (`MAX_INVENTION_JOBS_IN_FLIGHT`). It
  is non-offer work, so it holds only the unreserved slot (#916, below): an
  account call can sit ahead of player-facing persona, conversation and
  non-offer invention calls for up to that bound, but not ahead of a live
  offer candidate, which takes the reserved slot.

Floor five's taunt is prepared before it is earned (#1256, D-TAUNT). Under the
same live-mode gate, entering floor four or five (`floors.service.on_floor_entered`)
enqueues one `taunt_line` generation job for the current rotation's floor-five
document, only when that document holds a named bravest; the job's unique key
makes the second entry a no-op. It asks `taunt_service.taunt_subject`'s prompt,
the on-demand taunt's own, under `persona_job_bound_s`, and keeps the line on its
own row. The besting looks for that granted row (this rotation, this document,
this bravest) and, finding it, inserts the `taunt_job` row already `granted` and
marks it due before the frame is answered, so the reply to the `death` or `event`
carries it. Anything else, a failed lookup included, falls back to the on-demand
job, whose line waits for the owner's next `event` or `hello`. `TAUNT_LINE` is a
member of both `GenerationJobKind` and `ModelCallKind`, so the rolling-deployment
boundary under Floors applies: every oracle instance on this build before live
mode writes such a row, and `kind_boundary_cli` before a rollback.

- Logs from `services.taunt_service`: `taunt_released_prepared` (INFO; `job_id`,
  `world`, `floor`, `actor`, `bravest_actor`, `generation_job_id`), `taunt_held`
  (INFO, an on-demand line that landed; the job's fields, `attempts`, `reason`
  `waiting_for_next_frame`), `taunt_prepared_lookup_failed` (WARNING; `world`,
  `floor`, `error_type`).
- From `floors.service`: `taunt_line_job_enqueue_failed` (WARNING; `world`,
  `floor`, `rotation`, `error_type`) and `taunt_line_job_schedule_failed`.
- From `services.generation_job_service`: `taunt_line_job_fallback` beside the
  shared `generation_job_completed`, `generation_job_rejected` and
  `generation_job_failed`.
- From `isekai_oracle.api.link`: `link_taunt_sent` (INFO; `world`, `actor`,
  `floor`, `via` `refresh` or `hello`), where `floor` is the actor's last seen
  floor from `credit_service.get_last_seen_floor`, not the taunt's own, and
  `link_taunt_dropped` (INFO; `world`, `actor`, `reason` `rearmed`). None of
  these carries the line.
- The game prints each card's fate as `taunt_card: state=... actor=... floor=...
  reason=...` (`game/run/run_taunt.gd`).

The two shared slots are handed out by priority (#656,
`invention/model_slots.py`). A player's level-up offer candidates are admitted
ahead of every other queued model call (mining, account, rotation, persona,
backfill, taunt, conversation, a player's own invention) that has waited less
than the offer window, and ahead of every non-player invention job whatever
its age (#860, below). The window is `ORACLE_OFFER_DEADLINE_S` (#663): default
55 s, floor 0.25 s (one collection poll), and at most `ORACLE_MODEL_TIMEOUT_S`,
checked at startup only when the window is set explicitly. Against default
waiters the guarantee holds only while they are younger than the window: a
default waiter that has waited the window outranks fresh offers, and an offer
waiter that has waited it, or whose offer was answered or retired, drops to
default.

One slot is reserved for offers (#916). `ORACLE_OFFER_RESERVED_SLOTS`
(default 1, `ge=0`, clamped to the slot count minus 1 by
`model_slots.effective_reserve`, the one clamp the gate and the startup line
share) is how many of the two slots only a live offer candidate may take.
Every other model call is restricted: a `DEFAULT` waiter, aged or not, a
`BACKGROUND` one, and an offer waiter that was demoted or has waited the
window. Restricted calls hold at most `slots - reserved` slots at once (1 of 2
by default); a free slot beyond that goes only to a live offer and idles
otherwise. A live offer therefore takes the reserved slot at once, with no
in-flight call to wait out. The class a slot was granted in is fixed at
hand-over (`acquire` returns it, `slot()` releases with it), so a holder's
window lapsing later changes nothing. What still holds: a call already inside
the model is not preempted and holds its slot across retries; an offer
candidate waits for another offer's call in flight (offer-versus-offer
contention, and the slot count, belong to a later ticket); an aged default
waiter still outranks a live offer for the unreserved slot, so a stream of
offers cannot starve default work, but never takes the reserved one, which
narrows #656's aging guarantee; and a demoted or lapsed offer is restricted.
The evaluation sweep builds its own gate with no reserve, because it models
offer-only traffic.

- The cost is standing, not only while an offer is pending: with the default
  reserve, non-offer concurrency is 1 of 2, so conversation turns
  (`conversation_service.py:159`), mining, persona, account, backfill, taunt,
  rotation, floor names and every non-offer invention job share one slot even
  when no offer is pending. A conversation turn is restricted work and can
  queue behind a mining call (~48 s) or an account call (up to the 120 s
  persona bound), against the game's 60 s conversation client timeout
  (`ORACLE_CONVERSATION_TIMEOUT_S`, `game/net/conversation_client.gd:19`), so
  conversation timeouts and fallbacks are likelier by default. Boot-time
  redrive of `running` rows drains through the one non-offer slot, about half
  as fast, and one wedged non-offer call now stalls all non-offer work until
  its bound cuts it.
- The escape hatch is `ORACLE_OFFER_RESERVED_SLOTS=0`, which restores the old
  reorder-only behaviour exactly: an offer then waits for the in-flight calls
  and, under a sustained backlog of aged default waiters, behind those too.
- Startup logs the setting, the effective reserve and the slot count once at
  INFO, on a line of its own after the model queue caps line (`Model slot
  reserve (per process): ORACLE_OFFER_RESERVED_SLOTS=...`).
- A non-offer invention job deferred by the reserve logs
  `invention_job_deferred` at INFO from `invention.service._model_call_slot`
  (`actor`, `job_id`, `motif_id`, `kind`, `reason` `slot_reserved_for_offers`,
  `reserved`, `held`). It is logged once, at ask time, when the restricted cap
  is full, whether or not a slot is free; a job that asked while restricted
  room existed and was admitted late is not logged. Nothing is shed, so there
  is no `activity_log` row. Only invention jobs log it: mining, persona,
  account, backfill, taunt and conversation take the gate through `async with
  model_call_semaphore().slot():` with no actor at that point (conversation not at all
  when it has its own chat backend, see `ORACLE_CHAT_MODEL_BASE_URL`), and their
  deferral is covered by the startup line and this paragraph.
- `acquire` returns a `SlotGrant` and `release(grant)` frees exactly that
  slot, in the class it was granted in; a second release of the same grant
  raises `ValueError`. There is no bare `release()` and no `async with` on the
  gate itself: every holder goes through `slot()`, which takes and returns the
  grant. A caller must never take a second restricted slot while
  holding one: with the default reserve on 2 slots that deadlocks with a slot
  free. No production caller nests.
- Tests run with the reserve pinned to 0 by the autouse
  `offer_slot_reserve_off` fixture (`tests/conftest.py`), because many suites
  park two non-offer holders on both slots; `offer_slot_reserve_on` opts a
  test into the shipped default.

Non-player invention work is bounded twice (#860). First, every invention job
of a non-`player:` actor (an NPC's, an enemy's, the boss's) waits at
`SlotPriority.BACKGROUND`, which never ages into rank 0, so a live player offer
always outranks it; it ties with a fresh default waiter by arrival. No offer
candidate is a non-player's: since #879 `offer_service.request_offer` refuses
any actor but `player:<peer>` (the boss too, which never levels up) before it
builds a candidate, so an offer's jobs are always a player's. `invention.service._slot_priority` decides, from
the actor first. Second, `invention/admission.py` caps such jobs before their
row exists, with three settings read at call time and counted **per process**
(each replica keeps its own counters): `ORACLE_MAX_BACKGROUND_JOBS` (default
6) unfinished jobs in all, `ORACLE_MAX_JOBS_PER_ACTOR` (default 2) per actor,
and `ORACLE_MAX_JOBS_PER_CROSSING` (default 2) per actor within one fan-out
group: for a producer that sets `offer_id` on a non-player's crossings
directly, one offer's candidates (grouped by `offer_id`). Since RFC 0017 A1
(proposal, not yet in ARCHITECTURE.md) `link_service.ingest_events` enqueues
nothing and enters no group, so the offer is the only grouped producer and
`admission.fan_out_group` has no production caller left (only tests drive it). The caps cover non-player invention jobs
only; `player:` jobs are never counted and never shed, because the game already
bounds a player to one live offer of three candidates and shedding a player's
offer is worse than making it wait. A player's non-offer work is not shed
either: it is deferred behind the offer reserve (#916, above) and logged as
`invention_job_deferred` (invention jobs only, at ask time when the restricted
cap is full). Three non-player candidates grouped by
one `offer_id` would exceed the per-crossing default of 2 and shed the third as
`crossing_cap`; the offer path never produces them (#879), and the tests drive
that grouping through `invention_service.enqueue`. A job past a cap is shed: no `invention_job` row is written,
`invention_job_shed` is logged at WARNING by `isekai_oracle.invention.admission`
(`actor`, `motif_id`, `kind`, `reason`, `group`, `depth`, `limit`), and one
`activity_log` row is committed on the producer's own session before
`JobShedError` reaches the caller (`resource_type` `invention_job_shed`;
`details` carry `actor`, `motif_id`, `reason`, `limit`), so the trace survives
a caller's rollback and log rotation. Startup logs the three caps once at INFO,
on a line of their own after the model-call bounds line. Counters are
outstanding-only: a job counts from admission until its task ends. A rebooting
replica adopts every redriven non-player row into its own depth (`adopt` never
sheds), so it may start above its caps until they drain.

Since RFC 0017 A1 a crossing on the ingest path is banked, never enqueued, so
no shed crossing can occur there any more, and since A4 the dominant skip no
longer drops one either; the paragraph below describes the latch as history.
A shed crossing is lost until its score decays. The motif tracker has already
latched the (actor, motif) pair (`motifs/tracker.py` `record_hit` returns
nothing while `crossed` is set, which clears only below `threshold *
RE_ARM_FACTOR`), and the shed does not un-latch it: un-latching would change
the tracker's re-arm semantics for a rare case, and a re-crossing on every hit
could storm. Once #869's gate is in, only `player:*` and `enemy:boss` actors
can reach the queue, so a shed crossing can only be a boss's, and only under
extreme load; before it, any NPC crossing can be shed. This is unlike
`link_crossing_skipped_held`, which loses nothing because the actor already
holds the skill. A shed evolution is safe: it is admitted before the
`evolved_at` stamp, so the door stays open and later credit queues it again
(each shed fire writes another audit row). A shed teaching returns `None`.
`offer_service.request_offer` still leaves a shed candidate out of the offer
(answering `exhausted` if no candidates, `evolve` or `fuse` remain) as defence in depth, but a player's jobs
are never shed, so it does not fire.

A refused offer (#879): a `request_offer` for any actor but `player:<peer>`
(`social.offer_withheld_kind`, the invention allowlist less the boss) enqueues
nothing and starts no collection. It is answered with an empty `exhausted`
offer through `link_service.mark_offer_ready`, which the game releases before
falling back to canned upgrades, and logs `invention_gated` once per kind
(`source` `offer`, kinds the five above plus `boss`). The stored refusal never
replaces a different actor's held offer (#883): the game routes an `offer`
frame by `offer_id` alone, so `mark_offer_ready` skips a mark whose `offer_id`
is held by another actor (same-actor re-marks still replace; a taken offer is
no longer held), stores nothing, and logs `link_offer_skipped_held` at WARNING
once per sender kind (the six refused kinds plus `player`). The refused sender
gets no frame and waits out the game's listening window. An offer still being
collected is not yet held; that gap is #888.

The one setting is both the offer collection deadline (`offer_service._collect`)
and that aging window. Raised to 300 s, a fresh offer outranks default waiters
(floor generation, personas, mining, the account) for up to 300 s instead of
55 s, and an aged default waiter outranks offers only after 300 s.

The window pairs with the game's level-up listening window,
`LISTENING_DEADLINE_MS` (60 000 ms in `game/run/run_level_up.gd`), and nothing
mechanical ties the two. The game's window must be at least this value plus
its poll headroom (the game nudges the oracle every 2 s,
`OFFER_POLL_INTERVAL_MS`, plus a round trip); otherwise the game gives up and
falls back to canned upgrades while the oracle still holds model slots for a
menu nobody waits on. Startup logs both `ORACLE_MODEL_TIMEOUT_S` and
`ORACLE_OFFER_DEADLINE_S` once at INFO with this pairing; there is no check.
Raising the game side is a separate ticket.

Evaluation sweeps stamp each offer row with `batch_deadline_s`, the window its
batch ran under, and the report prints that window; rows without the stamp (a
play export, or a sweep from before it) are read against the aggregating
process's `ORACLE_OFFER_DEADLINE_S`.

The rotation grammar (RFC 0010 A5, D-GROW)
is what the stair grows between rotations, in the contract's
grammar (`contract/schema/rotation.json`): `roster_mix` shifts one floor's
hostile head-count, or its point pool under `ISEKAI_FLOOR_POINTS`, within
+/-0.25, `add_standing` adds one persona on a
floor from the decade's remaining headroom, kin to somebody the previous run's
record shows killed there (a kin move with no headroom is stored, not applied,
and counted in `kin_dropped`; see the persona allotment under Floors), and
`lean` (A9, #705, D-LEAN in ARCHITECTURE.md) sets
one floor's `ambient` (a type, intensity 1..40) and `resilience` (0..70), at
least one of the two and never null. The clamps are tuning
(`contract/rotation.py`'s `LEAN_*` constants). A lean is valid only on a floor
the previous run's record shows shaped (`rotation_moves.record_shaped_floors`),
with a type the vocabulary offers (the contract's types less
`common.DISABLED_DAMAGE_TYPES`, read at call time, independent of
`ISEKAI_TYPED_EFFECTS`), and one per floor; a lean beside a `roster_mix` on
the same floor is independent. The prompt asks for one only when the record
shaped something: it carries the shaped section's body under "What was shaped
on this stair" after the stair section, and without it the prompt is
byte-identical (`rotation_prompt_snapshot.txt`;
`rotation_prompt_shaped_snapshot.txt` pins the shaped one). The request
schema always lists the op, so "no shaping, no lean" is the validator's. A
record that only shaped has no stair section, so the job is rejected as
`ROTATION_NO_RECORD` and no lean is asked. With
`ISEKAI_ROTATION_MOVES` on (default off) and under the live-mode gate, a
turn's hook enqueues one `rotation` generation job beside the account job,
each behind a savepoint and a failure event of its own
(`account_job_enqueue_failed`, `rotation_job_enqueue_failed`), so neither
costs the other its job and neither blocks the turn. The job asks from
`world_flavor` and the whole previous run's record, and
`floors.rotation_moves.validate_reply` judges the reply whole: one refusal
(`unreadable`, `over_budget`, `op_outside_enum`, `extra_property`,
`parameter_outside_clamp`, `malformed_move`, `unknown_lineage`, and the
lean's `ambient_outside_vocabulary`, `intensity_outside_clamp`,
`resilience_outside_clamp`, `lean_floor_not_shaped`, `duplicate_lean`)
refuses every move, the job ends `rejected` with the primary code as its
`error` and every
refusal in `response_json`, and nothing asks again. At most two moves
(`MOVE_BUDGET`) ride one rotation. Accepted moves are stored in
`world_record.moves` as `{"rotation": N, "moves": [...]}` by a compare-and-set
on the rotation (`floors.turn.apply_moves`), and `reset_world` clears them.

- Moves reach players only through floors generated after they land:
  `generate_floor`, on a miss from rotation one, reads the moves tagged with
  its rotation, rechecks them against the previous run's record (the budget,
  every lineage, and every lean against the record's shaped floors; no
  previous run applies none) and builds the floor with its own share. A
  stored floor is never edited, so a model move for floor 0 (built by the
  close, before the rotation job's moves can land) or any floor already
  generated is inert, a lean included; the world's answer is the exception for
  floor 0, because the close stores it before building floor 0, which reads
  it (see "The world's answer" below). With the live
  gate on whether floor N carries moves depends on when the job lands. A
  lean adds no draw: its keys are set on the document, absent (never null)
  where no lean applies, so every other byte is the floor built without it.
- Applying a move never fails a serve: moves that fail the recheck or raise
  while applying build the floor without them and log
  `rotation_moves_unapplied` (a reason and an error class, never model text);
  a floor built with them logs `rotation_moves_applied`, which carries
  `ambient_type`, `ambient_intensity` and `resilience` (enum and integers,
  `None` where no lean applied) and `kin_dropped`, the count of this floor's
  `add_standing` moves the decade had no headroom for (RFC 0019 A1;
  `extra_personas` counts the kept kin). Both events also carry `answer_strength`,
  `answer_attribute` and `answer_damage_type` (an integer and two enum
  values, `None` where no answer applied; RFC 0013 A5), and the unapplied
  event's `move_count` is the whole stored list, a stored answer included.
- The setting gates only the producer: moves already stored still apply with
  it off. Adding the `rotation` kind is the rolling-deployment boundary above;
  `world_record.moves` is migration `b7d2e4f19a83`, a hard cutover (migrate,
  then route traffic).
- A lean's rolling deploy (A9, #705, D-LEAN in ARCHITECTURE.md):
  a `lean` emits nothing on the link: its only output is
  `ambient` and `resilience` keys on a stored floor document, fetched by the
  game over HTTP (`api/floors.py`, `X-Isekai-Token`), a path with no socket
  and no `hello` state, so the capability-gate acceptance line is waived
  here, as S4's README already classed floor-document fields ('A floor
  document's `ambient` and `resilience` are not on the link and stay a
  procedure') and as A2 shipped. No `hello` field is added. Deploy order: the
  oracle on every instance, then installed game builds, then
  `ISEKAI_ROTATION_MOVES` on. An older game rejects a whole floor carrying
  `ambient` (`unexpected key`; `game/floors/floor_loader.gd` validates a
  floor at its main load, line 324, and on refresh, line 206). A stored lean
  persists after the flag is turned off ('stored moves still apply'), and a
  flag-off rollback does not unship floors already carrying `ambient`, and
  installed game builds cannot be forced to upgrade: this is the operator's
  accepted consequence of waiving the capability-gate acceptance line for
  HTTP floor-document fields, and no new mechanism is added for it. An older
  oracle replica reading a stored lean fails safe (`turn.stored_moves`
  catches the `ValidationError`, logs `rotation_moves_unreadable` and returns
  `None`), and a mixed-version replica set is forbidden anyway.
- An `answer` (RFC 0013 S2, proposal D-ANSWER, not yet in ARCHITECTURE.md) is
  a fourth, stored-only op: derived from the dead run's record at a wipe (A4,
  `floors/answer.py`; see "The world's answer" below), never offered. `contract/rotation.py` splits the unions: `Rotation`
  (the model's reply, and so the request schema and `validate_reply`) keeps
  the three offered ops, so a reply carrying an answer is refused as
  `op_outside_enum` and the request schema and prompt hash do not move;
  `RotationMove` and `StoredRotation` (the contract adapter, `StoredMoves`)
  carry all four. `check_moves`' budget does not count an answer, and
  `floor_moves` carries one into every floor's view (`FloorMoves.answer`);
  generation applies it only under `ISEKAI_SPAWN_ATTRIBUTES` (A5, below). An older oracle reading a stored answer
  fails safe like the lean above.
- The opposition table (RFC 0013 S2, proposal D-OPPOSE) is
  `common.json#/$defs/opposition`, read through `contract/opposition.py`
  (`opposition_table()`, cached; `opposing_attribute()`), never restated.
  Its first consumer is the sim's strike (`fight.strike_opposition_multiplier`,
  A2). A test that doctors the table uses `tests/helpers/opposition.py`'s
  `doctored_load_schema` and the `fresh_opposition_table` fixture of
  `tests/unit/conftest.py` (autouse, so every unit test gets it), which clears
  the cache before and after.
- The rider table (RFC 0014 S1, proposal D-RIDERTABLE, not yet in
  ARCHITECTURE.md) is `common.json#/$defs/rider`, read through
  `contract/rider.py` (`rider_table()`, cached and validated; `has_rider()`;
  `carries_rider()`, the one predicate the budget and the balance check share),
  never restated. The oracle reads only its keys, never the magnitudes in
  `contract/fixtures/rider_vectors/`. A test that doctors it uses
  `tests/helpers/rider.py`'s `doctored_rider_schema`; the matching
  `fresh_rider_table` fixture of `tests/unit/conftest.py` is autouse too.

The world's answer (RFC 0013 A4, #802, proposals D-ANSWER and D-KILLS, not yet
in ARCHITECTURE.md) is derived at a wipe, with no model call and under neither
`ISEKAI_ROTATION_MOVES` nor the live-mode gate. A run's first `death` close
turns the wheel, and `floors.turn.turn_world`, for a turn with a run, settles
the answer in the close's own transaction (`_settle_answer`): it reads the
run's record and the previous rotation's stored answer, and
`floors/answer.next_answer` derives the new one from the record's
`weighted_kills` (read through `run_record.weighted_kills`, already capped by
A3, never re-capped). The dominant verb is every floor's weight summed in
integer milli-units, a tie broken by verb name; `attribute` opposes that
verb's first governing attribute (`domain.credit.GOVERNING_VERBS`) that has an
opposition row, so today only `str`-governed verbs (strike, block, sprint)
answer, with `con`, and any other dominant verb derives none; `strength` is the
verb's share of every kill, 3 at `ANSWER_SHARE_STRONG` (0.75) or more, 2 at
`ANSWER_SHARE_FIRM` (0.5) or more, else 1; `damage_type` is present only when
the top type's weight is at least `ANSWER_TYPE_DOMINANCE` (0.5) of every kill,
and never null. The three are tuning in `floors/answer.py`; a verb or type key
outside the vocabulary is skipped. One answer slot per world: a fresh
derivation replaces the previous answer whole, a carried damage type included;
with none (no kills, no opposing row, an unreadable record), the previous is
carried as the same move one strength step weaker and dropped at 0. The answer
is written as the new rotation's `world_record.moves` (`[answer]`), and nothing
is written when nothing derives or carries: the older-tagged value is inert.
A `returned` close, a replay and a command turn store none.

- Every statement of the step, the two reads and the write, runs inside one
  savepoint with the `try` outside it (`_enqueue_turn_job`'s shape), because
  Postgres aborts the transaction after a failed statement: a failure logs
  `world_answer_failed` (ERROR; `world`, `rotation`, `run`, `error_type`), costs
  that one answer, and the close, the raise and the audit row commit. A broken
  record logs `world_answer_record_unreadable` (WARNING, counts only) and
  `world_answer_failed` (`error_type` `UnreadableRunRecordError`), writes
  nothing for the new rotation, so the previous answer stays exactly as stored
  (no decay; tagged with the older rotation, it is inert for the new one),
  and stages an `unreadable_record` audit row with a null after-state. The
  stored answer is logged as `world_answer_stored`
  (INFO; `verb`, `attribute`, `strength`, `damage_type`, `carried`,
  `rotation`, `world`, `run`) by `turn.log_turned`, after the close commits.
- The model's moves land beside it: `apply_moves` locks the world row, reads
  the stored value and writes the moves with the rotation's answer kept after
  them, and the rotation job's redrive guard
  (`rotation_moves.offered_moves_settled`) treats an answer-only store as not
  yet landed, so a wipe with kills still asks the model. A model reply of no
  moves beside an answer is the one case a redrive asks again.
- A floor applies the answer as it is generated (RFC 0013 A5, #803), and only
  with `ISEKAI_SPAWN_ATTRIBUTES` on: then every floor generated in the
  answer's rotation takes it, floor 0 included (the close stores the answer,
  then builds floor 0, and `generate_floor` reads moves from rotation one).
  `floors.service` reads it from the stored list before the recheck, so a
  refused list or a rotation with no previous run keeps it (the refusal is
  still logged); only an application error, whose rebuild has no moves at
  all, drops it. The roster draws each chamber's archetype with one weighted
  draw (`roster.archetype_weights`: `1 + ANSWER_TILT_STEP * strength` for an
  archetype biased toward the answered attribute, else 1), still one draw
  per chamber, so a floor under any answer redraws every chamber against the
  floor with none; the boss's archetype is not tilted (D-TAUNT). Every
  hostile and the boss then gain `ANSWER_ATTRIBUTE_STEP` per strength on the
  answered attribute and, typed, `ANSWER_RESIST_STEP` per strength on that
  resistance, clamped to the contract's ranges (`stat_block.apply_answer`).
  The three steps are tuning for E1 (#804). With the setting off no part of
  the answer applies (no tilt, no raise) and the floor is byte-identical to
  one with no answer; an answer-only list then logs nothing. A stored floor is
  never edited (D-FLOOR).

Floors turn with the world (RFC 0010 D-WHEEL).
A row is keyed `(world, rotation, floor)`; a run that closes
with reason `death` raises the world's rotation in `world_record` by one
(`floors/turn.py`, inside `run_service.close_run`'s transaction) and builds the
new rotation's floor 0 after the commit; every later floor is generated one
ahead under the current rotation, from the world seed turned by
`seed_for_rotation`. No stored row is edited by a turn. Rotation 0 (every world
with no `world_record` row) is byte-stable as recaptured by #1094: its
documents are pinned by `GOLDEN_BUILD_DIGESTS` and `GOLDEN_STORED_DIGESTS`.
#1045 moved rotation zero's personas onto the decade allotment, and #1094 took
them off it (rotation zero holds no wanderers), so a floor stored before either
keeps its old personas (D-FLOOR) and is never re-derived. From rotation one
a persona id carries its rotation (`persona:r{rotation}:{floor}:{index}`), so a
persona-keyed reader passes the rotation its id names; an event-id reader serves
the current rotation. Only the GET floor route may wait on a turn
(`turn.serving_rotation`, bounded by `TURN_WAIT_BOUND_S`); everything on the
ingest or death path uses `turn.current_rotation`, which never waits.

The persona allotment (#1045) is the one seeded, non-monotonic curve. Each
ten-floor decade draws 0 to `PERSONAS_PER_DECADE_MAX` (2) persona floors from one
keyed stream on `(seed, rotation, decade)`: `curves.persona_floors` returns that
raw, ungated set. A floor may hold none. Generation and any future
fill-on-read must call these same functions. The bravest and conversation
already tolerate a persona-free floor (a conversation with a persona on one is a
404), and since RFC 0019 A3 so do rumors: a floor with no adventurer or kin has
none (`rumors == []`; `name_the_bravest_rumor` no-ops, `conversation_service._rumor_texts`
reads an empty pool). There is no rollout flag: the allotment is the only producer. Rollback is
a revert plus a fresh world, because a stored floor is immutable (D-FLOOR) and
keeps the personas it was built with. A pre-existing world's open decade can
therefore hold more than 2 personas. The
allotment is an internal tuning shape, not a D-* id; the amendment that would
name it is proposed in the PR, not written here.

The unlock gates the allotment (#1094, RFC 0019 A1, D-UNLOCK as proposed, not
yet in ARCHITECTURE.md). Rotation zero holds no wanderers. A rotation from one
on generates personas only when the run that turned it cleared floor 10: a turn
admits only when `previous.deepest > curves.UNLOCK_FLOOR` (`UNLOCK_FLOOR =
BOSS_FLOOR_INTERVAL`, `curves.clears_unlock`, `personas.admits`), where
`PreviousRun.deepest` is the deeper of the `run_ended` column and the record's
deepest entered floor. No previous run admits no one: a management-command turn,
a missing run row and an unreadable record (whose usable column proof is then
discarded, permanently for that rotation, since stored floors are never
re-derived) all fail closed. `curves.persona_count(seed, rotation, floor,
admitted=...)` is pure in those four inputs: 1 when the rotation is admitted, at
least 1, and the floor is in its decade's draw, else 0 (rotation zero is 0 even
when called with `admitted=True`). Kin (`add_standing`) spend from the same
budget: `curves.kin_headroom(seed, rotation, decade, admitted=...)` is
`PERSONAS_PER_DECADE_MAX` less the decade's draw when admitted, else 0, and
`rotation_moves.floor_moves(..., kin_headroom=...)` keeps the decade's first
`add_standing` moves in stored order, whichever floor is built first. A kin move
with no headroom is stored, not applied, never rerouted to another floor, and
counted in `kin_dropped` on `rotation_moves_applied`; the validator and prompt
still accept it on a non-admitting rotation, where it is inert. The cap is scoped:
no ten-floor set built after #1094 exceeds 2, but a world with floors stored
before #1094 can already hold base plus kin above 2 in a decade (D-FLOOR).

The proof is arrival on floor 11 (D-BOTTOM opens floor 10's stairs only once it
is clear and the body answered "go on"), and it undercounts: any run whose
deepest arrival is floor 10 admits no one. A body that clears floor 10, answers
"go back" and dies on the climb leaves `deepest == 10`, as does a body that
kills floor 10's boss, goes on, and dies on floor 10; neither admits the next
rotation. Rotation zero's golden documents were recaptured by #1094
(`GOLDEN_BUILD_DIGESTS`, `GOLDEN_STORED_DIGESTS`), not "as before" the unlock.
The integration tier's autouse legacy curve ignores `admitted` and returns a
kin headroom no test reaches; only `real_persona_allotment` tests exercise the
gate.

The lost return (#1095, RFC 0019 A2, D-LOST and D-UNLOCK as proposed, not yet
in ARCHITECTURE.md). A `death` close whose run `personas.admits` (the one
admission decision, nothing re-derived) mints one lost descriptor in the turn,
after the answer: `turn._settle_lost` reads the run row
(`_read_turning_run`, the same two columns `previous_run` reads), mints
through `floors/lost.mint` and stores `{rotation, floor, name, facts}` in
`world_record.lost` (migration `e9c4a7b2d815`, migrate then route traffic)
with the moves' compare-and-set, inside a savepoint with the catch outside
it. No floor of the new rotation exists at the turn, so `generate_floor`
reads `turn.stored_lost` for the floor it builds and `generate_personas`
appends her last (`MintContext.lost`), from keyed streams of her own id, so
every other persona is byte-identical; a stored floor is never edited.

- Floor: `PreviousRun.deepest`, the deepest floor any body reached (the record
  carries no death floor). Facts: `curves.lost_fact_count` (1 from floor 11,
  +1 per 5 floors, clamped 1..4, tuning for E1 #1099), as the ids of her
  floor's first record rumors (`rumors.record_fact_ids`); a record with few
  events there carries fewer. She is additional to the 0 to 2 adventurer
  budget and the kin headroom.
- Name: a catalog name (`rumors.NAMES`) the record does not carry
  (`lost.record_names`: victims, persona killers, bravest, and each one's part
  before `", "`), keyed `(rotation, deepest, "lost-name", run_id)`, plus an
  epithet keyed `"lost-epithet"` from three tiers that each claim only what
  the record states (R3): reached floor N (always), got past or cleared the
  last boss floor below N (past the unlock; true however it cleared), and a
  named bravest bested in her run (never by her). Options over 40 characters
  are dropped (`lost.name_options`); none fitting leaves the bare name.
- No skill, effect, proficiency, skill id, motif or build. A Rite's name can
  reach her only as the existing D-MEMORY Rite rumor among her facts; her
  name never uses one. Under `ISEKAI_SPAWN_ATTRIBUTES` her block is keyed on
  her id, never on the record.
- Failure: `world_lost_failed` (ERROR; `world`, `rotation`, `run`,
  `error_type`), and the close, the turn, the answer and the audit row commit.
  An unreadable record is one such line at any depth (`UnreadableRunRecordError`,
  raised `from None` so the traceback never echoes the record). Success is
  `world_lost_minted` (INFO; `world`, `run`, `rotation`, `floor`, `facts`, never
  the name) from `log_turned`. An unreadable stored descriptor logs
  `world_lost_unreadable` (WARNING; `world`, `rotation`, `floor`,
  `error_count`) and the floor is served without her.
- Reset reuse: `reset_world` clears `lost` and keeps every floor (D-FLOOR), so a
  second life's rotation 1 can hold the first life's lost on a floor it stored
  plus a new one elsewhere; on the same floor the stored one stands and no
  second is placed. `contract/README.md` "Retiring `respawn_after_ticks`, and a
  persona's `kind`" records the deploy gate (S1 and B1 first, no setting).

Rumors follow their carriers, and a wanderer is not backfilled (#1096, RFC 0019 A3,
D-RUMORCARRY and D-WANDER as proposed, not yet in ARCHITECTURE.md; C1 #1100 carries them
into it). A wanderer is a persona that carries a `kind` (`personas.is_wanderer`, the same
predicate as the game's `WandererRoster.is_wanderer`, so the two cannot disagree); base
adventurers and kin are stamped `kind: "adventurer"` (`personas.adventurer_kind_fields`) and
the lost carries `"lost"`. A kind-less persona (stored before A3, and every backfill
replacement) is static and D-NPC still backfills it: the oracle backfills iff the game does
not wander the persona. The stamp is permanent in a stored floor (D-FLOOR) and gated only by
deploy order, like A2's lost (`contract/README.md`: every installed game build carries S1, B1
AND B2 first; rolling to the A2 build is readable but re-enables backfill of stamped
adventurers; no instance setting).

- Carriers and the pool. A floor's carriers are `personas.adventurer_count`: the decade
  allotment plus kin, never the lost. `floors/document.py` builds the pool only when that
  is above 0, the existing `curves.rumor_count` curve and byte-identical to before;
  otherwise it starts `[]`. `generate_rumor_pool` and `rumor_count` keep their signatures
  (the gate lives in the document, because threading a carrier count through them would
  pass the lint `max-args` ceiling and touch ~25 test call sites for one production caller).
- Record rumors. Minted only when `context.lost` stands on the floor, exactly
  `min(candidates, lost.facts)` of them appended at ids from `len(pool)`
  (`mint_record_rumors(..., count)`; no `RUMOR_COUNT_MAX` cap, `MIN_BASE_RUMORS` is gone). She
  holds only those (`record_fact_ids`); `assign_persona_rumors` samples only
  `adventurer_rumors(pool)`, so an adventurer or kin never holds an `about: player` rumor,
  and their `PersonaFlavor.rumor_hints` follow suit. A lost-only floor holds nothing else.
  `curves.LOST_FACTS_MAX` is tuning only now.
- The backfill gate has three layers and the pipeline stays. `backfill_service.schedule_backfill`
  returns `None` and writes no row when the persona's home-floor document names a wanderer
  (`_names_a_wanderer`; the home floor is parsed from the persona id by
  `personas.persona_floor`, because a wanderer's death frame carries the floor it died on,
  and a missing floor or persona or `FloorMigrationRequiredError` falls through to the old
  behavior); `_work` REJECTs a wanderer ("a wanderer is not backfilled") before any model
  call, for a row queued before this build; `writers.apply_backfill` raises `ValueError`
  before any mutation. Stored kind-less NPCs still need the pipeline, so it is not deleted.
- Determinism. For a floor that keeps its carriers the base pool, the rumor assignment draw
  and the base persona draws are byte-identical. What moved: record rumor ids and count
  (now lost-floor-only), every rotation-zero document (`rumors` is `[]`, so
  `GOLDEN_BUILD_DIGESTS`, `PRE_1043_BUILD_DIGESTS`, `GOLDEN_STORED_DIGESTS` and
  `PRE_1043_STORED_DIGESTS` were recaptured, a structural diff proving `rumors` the only key
  that moved), and adventurers gain `kind`.
- The integration seam. `use_legacy_persona_curve` also patches
  `personas.adventurer_kind_fields` to return nothing (kind-less static NPCs, which the ~44
  backfill tests model); `real_persona_allotment` restores it. A wanderer test restages a
  floor with a persona's `kind` set (`test_backfill_service.TestWanderersAreNotBackfilled`).
- The offline twin is knowingly left alone. `game/floors/record_rumors.gd` (`overlay()` keeps
  the base pool whole, caps at `RUMOR_COUNT_MAX := 6` and attaches record rumors to any
  persona) diverges from the oracle's lost-only, uncapped mint, and
  `test_offline_record_parity.py:123-127` pins only constants, so CI does not catch it.
  Bringing the twin to D-RUMORCARRY is follow-up debt (a queue ticket named in the PR).

That is only safe because a per-entity field is derived from that entity's own
key, never from its module's shared per-floor `rng` stream. `floors/keyed_rng.py`'s
`keyed_random(seed, floor, kind, entity_id)` is the one door: `layout.room_size`
and `personas.persona_disposition` call it, and generation and fill-on-read
call *those*, so the two paths cannot derive different values. Inserting a
per-entity draw into a shared stream would shift every draw after it, which is
the exact hazard this shape exists to rule out. A `Boss` has no id of its own —
its entity key is its `room`. Fields that are pure functions of `floor`
(`curves.persona_will_max`, `boss_hp_max`, and their siblings) need no stream
at all.

Both floor routes (`GET /worlds/{world}/floors/{floor}`, `POST .../entered`)
are exempt from `AuthMiddleware` and `TenantIsolationMiddleware` — the Godot
client holds no user or tenant identity — so a shared secret stands in front
of them instead: `X-Isekai-Token`, checked against the `ORACLE_TOKEN` setting
by `core/auth.py`'s `require_isekai_token`. Empty disables the check for local
development and warns at startup. C1's socket handshake reuses the same token.

The `death` frame's `overkill`, `verb` and `damage_type` (RFC 0013 S1, #793,
D-OVERKILL) are a reader-first boundary of the same kind. Deploy the oracle on
every instance before any game build sends the fields (B2, #799):
`DeathPayload` is `extra="forbid"`, so an older oracle refuses the frame, and a
refused `death` can close-loop the link. `death` is the trusted wipe signal
behind a run's death close and the wheel's turn (RFC 0010 D-RUN, D-WHEEL) and
feeds the run's record (`run_service.fold_death`, `run_service.fold_kill`), so
a refused death also stalls the run's close. The schema requires `overkill`
and `verb`, but the model leaves both optional so a frame from a game build
that predates the change still ingests; A3 (#800) reads an absent figure as
"no figure" (`run_record.kill_facts` returns nothing; see "What killed the
dead" above).
`contract/README.md` "Overkill, the killing verb and damage type on `death`"
records it.

## D-LLM: recorded models only

Live mode targets LM Studio's OpenAI-compatible endpoint with qwen3.8-27b
pinned. No test is ever allowed to hit a live model — tests run only against
recorded prompt-response fixtures. Every live call is logged together with
the event window that caused it, as provenance.

## Settings

Configuration is `pydantic_settings.BaseSettings` reading `.env`
(`core/config.py`). Key vars: `DATABASE_URL`, `ISEKAI_WORLD_ID` (single world
per instance in v0.1.0), `LOG_LEVEL`, `ORACLE_TOKEN` (see Floors above). Copy
`dotenv.example` to `.env`.

`ORACLE_CHAT_MODEL_BASE_URL` and `ORACLE_CHAT_MODEL_NAME` (both or neither;
`validate_config` refuses one alone) give NPC conversation a backend of its
own, read only with `ORACLE_MODEL_MODE=live`. Unset (the default), a turn uses
`ORACLE_MODEL_BASE_URL` and waits for one of the two shared model-call slots
like every other call. Set, `conversation_service` builds its client against
that endpoint (`LiveModelClient.from_settings(..., base_url=, model=)`) and
takes **no** shared slot: the slots are the main model host's capacity, and a
chat turn on another host does not use it, so a backlog of invention jobs can
no longer hold a turn past the game's 60 s conversation timeout. Introduced
because with the offer reserve (#916) a turn queued behind mining or
invention calls for longer than the game waited.

- Bound: without a slot nothing else caps a turn, so a chat-backend turn runs
  under `conversation_service.CHAT_BACKEND_BOUND_S` (90 s, a little past the
  game's 60 s), through `bounded_call`. A turn past it ends `failed`, writes
  one `timeout` `model_call` row and answers 502, as any other model failure
  does. The slotted path is unchanged and unbounded beyond the per-attempt
  `ORACLE_MODEL_TIMEOUT_S` and the retry policy. The number of concurrent chat
  turns is not capped: at most the request rate times the bound.
- Recording: the turn's `model_call` row names the chat endpoint and model,
  taken from settings, not from the client, so an injected client is recorded
  against the endpoint a turn would have used and `CallProvenance` nulls both
  for a non-live client. The slot decision follows settings the same way.
- Startup logs the endpoint, the model and which path turns take once at INFO
  (`Chat model:`).

`ISEKAI_BALANCE_GATE` is `enforce` (default) or `record` (#607). `record` keeps
the balance check and its persisted `balance_code`/`balance_delta` but stops it
refusing, at grant, evolution, offer candidates and teaching; the validator's
refusals are unchanged. It is for tuning only: startup warns, and production
refuses to start. Each overridden verdict logs `invention_balance_gate_recorded`
once, at WARNING, after the terminal write lands; the event carries
`balance_unmodeled` and `unmodeled_fields`, the union over both tiers' verdicts
of the names the sim could not measure: `when` field names, plus the sentinel
`"shape"` for a shape effect, which the sim never sees, and `"rider"` for an
effect that carries a rider, which the sim never models (RFC 0014 A1; D-NET in
ARCHITECTURE.md). A `record`-granted skill is not
marked on the `skills` row; the discriminator is `invention_job.status =
'granted' AND balance_code <> 'balance_accepted'`, and it covers `granted` rows
only: an `offered` or `declined` row can carry an overridden verdict too. Use a
disposable database only: a granted skill can carry across runs (D-DEATH,
D-RETURN), and flipping back to `enforce` does not undo it.

`ISEKAI_INVENTION_JOB_BOUND_S` is optional (#861): the wall-clock seconds an
invention job may spend in its model call, retries and the malformed re-ask
included, counted from acquiring one of the two shared model-call slots through
the retirement re-check, progress update, and model call
(`invention.service.bounded_call`, the one helper every slot-held call goes
through since #873). Time queued for a slot is not counted: a
claimed job is `running` while it waits, and the queue is unbounded here (#860 owns it). The bound
applies to each ask: a bravest's rite asked for a second time (#1255) gives its slot up in between and
gets the whole bound again. Unset,
`invention.service.job_bound_s()` derives it from
`ORACLE_MODEL_TIMEOUT_S` (`T`) as `2 * (3 * T + 5) + 30`, two rounds of the
retry policy's attempts plus their backoff plus a margin: 1840 s at the 300 s
default, so a raised timeout cannot leave a bound that cuts a valid retry. Set
explicitly, it may not be under `ORACLE_MODEL_TIMEOUT_S`; `validate_config`
refuses to start otherwise. Startup logs the resolved value once at INFO.

- A call held past the bound ends the job `failed` with an `error` naming
  `invention_job_bound_s`, logged once as `invention_job_failed`, and appends
  one `invention_job_transition` activity audit (`running` to `failed`, reason
  the row's `error`) in the same transaction, as a crash does. The attempt the
  bound cut writes one `timeout` `model_call` row (#873): `RecordingModelClient`
  holds a cancelled attempt's prompt and elapsed time without writing, and
  `bounded_call`, on its own timeout only, calls `record_cancelled`, which
  writes it through `_record` (`response` null, `attempt` the cut attempt's
  number, the `model_calls_total{outcome="timeout"}` and latency metrics, the
  `model_call` log line); `attempts` counts it. A per-attempt `wait_for`
  timeout inside `complete_with_retry` followed by another attempt still writes
  no row for the cut attempt (the next attempt clears it); only a job bound
  landing mid-attempt, or in the backoff after a cut attempt, writes one.
- An ordinary application error after the claim ends its row `failed`
  (`_fail_crashed_job`, a compare-and-swap on `running`) and atomically appends
  an activity audit containing the transition and reason. A row already
  terminal is left alone. Only transient infrastructure failures stay `running` for the redrive
  (`OSError` and SQLAlchemy operational, interface, disconnection and
  pool-timeout errors); permanent database errors such as integrity or
  programming errors, and unknown application failures, fail closed. A failed terminal write
  is logged as `invention_job_crash_unrecorded`.
- A cancelled task (the shutdown drain's abandonment) writes nothing and
  re-raises, no `model_call` row included (a task cancel makes `wait_for`
  raise `CancelledError`, which passes `bounded_call`'s `except TimeoutError`):
  its row stays `running` and the next boot's `redrive_unfinished` recovers it
  (D-TEMPLATE).

`ORACLE_DOMINANT_SKIP_AFTER` (default 3, `ge=0`) and
`ORACLE_DOMINANT_SKIP_COOLDOWN_S` (default 21600, six hours) stop the oracle spending a
model call on a motif that keeps coming back `balance_dominant` (#862, the
`skip_motif` candidate of `docs/evaluations/2026-10-26-dominant-call-spend.md`,
re-measured on live play in `docs/evaluations/2026-11-01-live-dominant-skip.md`).
`invention/dominance.py` suppresses a motif while its latest N verdicts are all
dominant refusals (`balance_code = balance_dominant` and status `rejected`)
and the newest is younger than the cooldown. Then calls go through as probes:
another dominant refusal restarts the cooldown, anything else breaks the run.
The probe is not serialized (the history holds finished jobs only), so every
caller that arrives before the first probe's verdict lands is let through, and
a burst after a cooldown is not capped at one call. The rule is stateless, read
from `invention_job` (so a restart or a second replica agrees), judges the motif
across all actors, and counts only plain crossings and offer candidates (an
evolution or taught job has another prompt). `0`, or `ISEKAI_BALANCE_GATE=record`
(which refuses nothing), turns it off. The gate itself is untouched.

- One producer consults it: the offer (RFC 0017 A4, #931). `offer_service._select_candidates`
  leaves a suppressed `(motif, banked tier)` out like a held one, so its slot goes to the
  next-ranked motif; the verb fallback does the same at `MIN_BALANCE_TIER`, with its own read
  made only when the bank gave nothing. An offer with nothing left answers `exhausted` at once
  instead of at the deadline. It logs `invention_motif_skipped_dominant` at INFO (`source`
  `offer`) only for a suppressed motif the menu would otherwise have taken. A skipped call writes
  no `invention_job` row and is not a shed (`invention_job_shed`).
- **A crossing on a suppressed motif is banked** like any other since RFC 0017 A4 (#931):
  `link_service._partition_held_crossings` keeps only the actor allowlist and the held skip, so
  nothing the tracker latched is lost and the banked row is its trace. A1's bank-time skip, its
  `crossing_suppressed_dominant` audit row and `dominance.record_suppressed` are gone; stored
  rows of that type are left as they are. `crossings_skipped` therefore no longer counts dominant
  crossings, and the invariant below holds with a smaller left term. A2's skill XP for a banked
  motif (#1062) accrues for such a crossing too, though the offer will not show it until the
  cooldown lapses.
- It applies to a player's jobs, which admission never sheds (#860). That is
  deliberate: a shed is load shedding, and this is a refusal to repeat a
  question the gate has already answered N times (`ORACLE_DOMINANT_SKIP_AFTER`)
  for the motif.
- The key is `(motif_id, tier)` (`dominance.suppressed_keys`, #931): the tier is
  `coalesce((crossing_json->>'difficulty_tier')::int, MIN_BALANCE_TIER)`, so verdicts at
  tier 1 do not suppress a motif banked at tier 3. `InventionJob` has no tier column.
- The history query is a `row_number()` window over `invention_job` with no
  `motif_id` index, so its cost grows with the table. #930: a
  per-motif `LIMIT N` and a partial index.
- Evolution and taught jobs are never skipped. Startup logs the setting once at
  INFO (`Dominant-motif skip:`).

The crossing bank (RFC 0017 A1, #1061; D-ONEDOOR and D-TESTFLOOR, proposals,
not yet in ARCHITECTURE.md). A crossing banks a candidate and grants nothing:
`link_service.ingest_events` no longer calls `invention_service.enqueue`. Its
last block, `_bank_crossings`, runs after credit, the run fold, the engine,
teaching, `credit_fires`, `record_pairs`, delivery bookkeeping and the miner,
in this order: resolve each crossing's floor (the floor of its last matched
event, else of its subject's newest credited event in the batch); drop the
crossings on a boss or miniboss floor (`curves.is_test_floor`, every floor
five modulo ten whether or not its miniboss rolled) and log them once per batch
as `crossing_bank_skipped_test_floor` (INFO; `count`, `floors`, `actors`,
`motif_ids`); run `_partition_held_crossings` on the rest; then, only if
something is left, read `turn.current_rotation` once and append one
`crossing_bank` row per crossing in one commit
(`crossing_bank_service.bank_crossings`), logging `crossing_banked` per row
after the commit (INFO; `actor`, `motif_id`, `score`, `difficulty_tier`,
`floor`, `rotation`). `link_events_ingested` carries `crossings`,
`crossings_skipped`, `crossings_test_floor` and `crossings_banked`, and
`crossings == crossings_skipped + crossings_test_floor + crossings_banked`.

- A failure in that block (a read, the suppression audit commit, the insert or
  its commit) propagates with no try/except, so the frame's ack and grants are
  not sent and the crossing is lost (the tracker has latched it), the same
  loss an `enqueue` failure caused. Every earlier step has already landed, so
  credit, evolution, teaching and pair counts are never lost to it.
- `rotation` is the rotation at bank time, not the run's: an abandoned run
  keeps folding until its own `run_ended` (D-RUN).
- Rows have no consumed marker and no run or body scope; A4 adds the marker by
  its own migration. Skill XP (A2) is run-owned in `run.skill_xp`, not a column
  on the bank. Migration `c1b4a7e92d30` is migrate, then route traffic: a
  new-code replica on the old schema fails its first insert.
- A crossing's banking leaves teaching alone: a persona's teaching still
  grants on the spot, and since A5 a player's bravest rite is banked as an
  `invention_job` for the next offer, not as a `crossing_bank` row (see "The
  bravest's rite" below). Since A4 the offer reads the bank, not the motif
  tracker (below), and the passive evolution replaces its parent.
- The loop (`scripts/loop-test.sh`) asserts a banked crossing with
  `demo.assert_grant --banked`, which reads the database; the dodge bot plays
  floor 0, which is not a test floor.

The offer built from the bank, upgrades included (RFC 0017 A4, #1064;
proposals D-HELDCAP and D-OFFERGEN, not yet in ARCHITECTURE.md; it reverses
D-KEEP's "nothing caps what a body holds" and D-ALIVE's "the tracker's top three",
which C1 #1069 restates).

- New skills come from the bank: `crossing_bank_service.best_banked`, one row
  per motif (best score, latest on a tie, `DISTINCT ON`), through
  `motifs.selection.select_candidates`, excluding held motifs and suppressed
  `(motif, tier)` keys. The offer crossing carries the bank row's tier, score
  and event ids (else `offer:<id>`), so a pattern banked at tier 3 is budgeted
  and balance-checked at tier 3. The read has no cap, no body scope and no
  consumed marker, at parity with the tracker it replaces (follow-up with A2's
  migration); `motif_tracker_service.scores_for` is unused in production.
- A socket that lists both `offer_upgrade` and `offer_entries`
  (`GameCapabilities.reads_upgrades`) gets the held-cap mix
  (`offer_service.OfferAsk(reads_upgrades=True)`, `ask_offer`): `held` (every
  row, `skill_service.held_skill_count`) against `held_cap` of the open run's
  `deepest_floor` (`run_service.deepest_floor_for_actor`, 0 when no run can be
  named) gives the share, counted by `domain.offer_mix.plan_mix` (half away
  from zero, at least one upgrade when one exists, no new skill at or over the
  cap, a shortfall on either side filled from the other). At the cap with no
  upgrade the offer is exhausted at once, with no model call. The verb
  fallback runs only when the offer would otherwise be empty and the body is
  below its cap. Any other socket gets the pre-A4 shape from the bank plus the
  bare `evolve`/`fuse` entries (`request_offer`, the legacy wrapper).
- An upgrade candidate is an ordinary offer job
  (`invention_service.enqueue_upgrade_candidate`) with its parents on the row,
  generated, validated and balance-checked before the menu is shown, one model
  call each; listing is `offer_upgrade_service.list_upgrades` (evolve before
  fuse), rotation is `passed_on` and `rank` (a DECLINED validated upgrade row of
  another offer is a pass; never passed first, then least recently passed).
  The enqueue stamps nothing and deletes nothing, so an unpicked fusion leaves
  both parents. It refuses, logging INFO `offer_upgrade_skipped` (`actor`,
  `offer_id`, `parent_ids`, `reason` `parent_unavailable` or `parent_busy`),
  and commits on every refusal so no `skills` row lock outlives it.
  `_collect` drops an upgrade whose parents no longer qualify and logs INFO
  `offer_upgrade_withdrawn` (`actor`, `offer_id`, `job_id`, `parent_ids`).
  `offer_requested` gains `upgrades`, `new`, `held`, `held_cap` and
  `upgrade_share`; `offer_collected` gains `upgrades`.
- A pick of an upgrade grants from the row with no model call and retires its
  parents in the grant's own transaction (`skill_evolution_retirement`, reason
  `evolution_pick`, or `skill_fusion_retirement`); the grant frame carries
  `retires`. A pick on a socket that does not read upgrades is refused as
  `not_declared`, on an actor it does not host as `not_hosted`. A pick whose
  parent went since the menu was built (deleted, retired by another offer's
  pick, or passively evolved) fails only that row
  (`fail_stale_offer_candidate`, `OFFERED -> FAILED`, `error` naming the ids, no
  transition audit row), logs `offer_grant_lost` with `reason` `parent_gone`,
  and leaves the siblings `offered`, so a sibling pick still grants; a lost
  claim still declines everything (`reason` `claim_lost`).
- The passive mid-fight evolution replaces its parent (R1). The discriminator
  is the job's persisted evidence (`domain.offer_evidence`): a passive job
  carries the fire's real event ids and `_resolve_ancestry` sets `retires`; a
  legacy bare `evolve_id` pick carries `offer:<id>` and keeps its parent (R4).
  The grant writes one `skill_evolution_retirement` row (reason `evolution`)
  and deletes the parent and its pair counts, so `held` never grows from an
  evolution. The child starts at proficiency 0.0; the parent's proficiency
  survives only in the audit row. A parent deleted mid-call fails the job. A
  passive enqueue refusal now commits, so its parent lock cannot outlive it.
  `skill_pair_service.retired_parents` gives the grant frame its one-id
  `retires` on every send (only while the parent is no longer held, for rows
  granted before this change), and `send_grants` withholds, never strips, it
  from a game that did not list `offer_entries`. The swap is silent on
  installed builds until B1 (#1066) adds a notice; there is no off-switch.
- The `evolution` stream payload carries `retires` (the ids the grant deleted,
  `[]` for a legacy pick), which the tree viewer follows.
- Runbook: any grant path that deletes player-held rows
  (`skill_fusion_retirement`, `skill_evolution_retirement`) records them in
  the audit row's `details.skills`, and that row is the only restore path;
  there is no restore command.
- Prefetch: a prefetch ask selects and persists like a real ask, and the real
  ask with the same `offer_id` re-collects the same rows with no second model
  call. The trigger that reads skill XP (A2) belongs to the game (B1).

The bravest's rite rides the next offer (RFC 0017 A5, #1065; proposal
D-RITECARD, not yet in ARCHITECTURE.md, which C1 #1069 owns). A player who
bests floor five's bravest, talked down or killed, is no longer granted the
rite on the spot. `teaching_service` builds the same `Teaching` with
`offer_id` set to a bank marker (`rite_bank_service.bank_id_for`), so the job
is generated at once, the same prompt, capture hash and `taught_by`, and
`_work` holds it at `offered` like any offer candidate. All the rules live in
`services/rite_bank_service.py`; `offer_service` only wires them in.

- The bank row is the rite's only owner and never moves: its `offer_id` is
  the marker `bravest_rite:<uuid4 hex>` for life, consumed or not. No offer
  adopts, re-homes, releases or quarantines it, and `crossing_json` stays a
  pure crossing payload. No SQL matches on the prefix; a client id that starts
  with it is an ordinary offer id. A rite row is a taught job with no parents
  and an `offer_id` (`is_rite`).
- Only an actor that may ask for an offer banks (`social.offer_withheld_kind`
  is `None`). The boss and the `player:` id with an empty peer keep the grant
  on the spot; every persona's teaching does too. `teaching_enqueued` gains
  `banked`. The once-per-body claim (`_claim_bested`) is taken as before, and
  its key now rides the job (`Teaching.claim_key`), which can give it back (next).
- A second ask, and the release (#1255, D-BRAVEST). While a rite's job is
  unfinished its `response_json` carries `rite_claim` (the exact ledger key)
  beside the claim marker; that key is what marks a job as a rite, for a player
  and the boss alike. A first reply the validator or the enforcing balance gate
  refused is stored as `first_refusal` and asked for exactly once more
  (`invention.service._ask_model`), with the reason as the prompt's last section
  and the same gate; a lost, client-rejected or unparseable reply is not. The
  second ask gets transport retries and no malformed round, so a rite makes at
  most 9 call attempts, and a redrive of a row holding `first_refusal` makes only
  the second. A job that ends `rejected` or `failed` deletes the claim in the
  transaction of that status (`_terminate`), so besting the bravest again earns
  another attempt; `body.bested_bravest_at` stays, and a job left `running`
  releases nothing. A rite is not guaranteed, and a row queued before this
  carries no key, so it gets neither. Logs `invention_rite_reasked` and
  `invention_bravest_claim_released` (INFO); audit `resource_type`
  `bravest_claim_release` (`actor_ref`, `job_id`, `next_status`, `timestamp`).
- Body scope: a rite belongs to the open body iff its row was created at or
  after that body's `started_at` (`banked_rite`, `in_open_body`). A
  keep-nothing death opens a later body, so the old rite is never shown again,
  and a pick or decline after the body ended grants nothing and consumes it as
  `body_ended` (D-KEEP, D-BRAVEST).
- Build: when a rite is banked the build plans the offer's own cards in two
  slots (`plan_mix(limit=2)`), leaves the rite's motif out of the bank's new
  skills and runs no verb fallback, even at or over the held cap (R1). At the
  cap with no upgrade the offer is the rite alone, with no rows and no model
  call (it opens its skill XP all the same). A pick can take a body to
  `held_cap + 1`, after which every card is an upgrade. `offer_requested`
  gains `rite` (0 or 1 at a build).
- Delivery and the top-up (R2): every frame is recomposed at delivery from the
  offer's own `offered` rows plus the body's unconsumed, `offered` rite
  (`rite_bank_service.frame`, logged `offer_rite_shown` with `dropped`). An own
  new-skill card of the rite's motif is left out first; past three cards the
  lowest-ranked one (`lowest_ranked`: new-skill cards by `(-score, motif_id)`
  from `crossing_json`, before any upgrade; upgrades by rotation position).
  Nothing is written: a left-out row stays `offered` until the resolution
  declines it. A prefetched offer therefore shows the rite on the real ask,
  and a re-ask recomposes the same frame. Two offers may show one rite. The
  collection waits for a rite still generating (its id is read once at the
  start); one unfinished at the deadline is not shown and rides the next
  offer. `offer_collected` gains `rite`.
- What an offer showed is a process-local record, `link_service.issued_rites`
  (`record_issued_rite` right after `mark_offer_ready`), a sibling of the
  issued entries: bounded by `MAX_ISSUED_OFFERS` (`link_offer_rite_dropped`),
  cleared by `reset()`, lost to a restart. After a restart a pick of the rite
  is refused as an unknown skill and nothing is consumed.
- Consumption, at resolution only, is one guarded `UPDATE ... WHERE id = :rite
  AND consumed_at IS NULL` (`consume`) that sets `invention_job.consumed_by_offer`,
  `consumed_at` and `consumed_reason` (`picked`, `declined`, `body_ended`).
  Those columns are the audit; there is no audit table. A pick of the rite
  declines the offer's own rows first (committed), then consumes and grants in
  one transaction (`pick`); a consume that moves no row (another offer won)
  grants nothing and logs `offer_rite_not_granted` (`reason`
  `already_consumed`, `body_ended` or `ungrantable`; a failed grant rolls the
  consume back). A decline or a pick of another card consumes it as
  `declined` (`pass_on`). An abandoned offer, an evolve or fuse entry pick
  (deprecated until B1), a stale pick and a socket that does not host the
  actor consume nothing. `offer_rite_consumed` logs each consume.
- Accepted residuals: a rite handed to `mark_offer_ready` counts as shown
  though the game may not have read the frame; the body check is a plain read
  before the consume, so a rite can be granted in the instant a keep-nothing
  death commits (closing it would take `body` before `skills`).
- Accepted side effects of a non-null `offer_id` on the bank job: it waits for
  a model slot at `SlotPriority.OFFER`, its finish adds an offer latency
  sample, and its logs show the marker. The export and evaluation tooling see
  a rite as a permanent one-row offer, offline only.
- Locks: `db/LOCK_ORDER.md` argues the consume. Migration `c5e7a1d93b40` adds
  the three nullable columns with no backfill: migrate, then route traffic
  (the ORM selects every mapped column). Older code ignores them, so a code
  rollback needs no downgrade; a downgrade drops the audit. No wire change.

Skill XP (RFC 0017 A2, #1062; proposal D-SKILLXP, not yet in ARCHITECTURE.md).
Skill XP fills from new patterns: a banked crossing earns
`domain/skill_xp.skill_xp_earned(floor)` (1 through floor 14, then
`skill_xp_base(floor) // BASE_REQUIRED`; oracle-only, no game twin, no vectors)
for a player's body in its open run, only when its motif is new to the body in
that run or its score is strictly greater than the body's best for it in that
run (tier-blind; equal or lower earns nothing). A crossing that does not bank
(test floor, held, dominant, refused actor) earns nothing, and neither does the
boss. Every number is a starting value, tuning.

- State: `run.skill_xp` (JSONB, server default `{}`, migration
  `e4a9c2f81b36`), keyed by actor, `{earned, ordinal, banked{motif: best}}`,
  shaped by `domain/skill_xp_track.py` (pure; `load` returns `None` for an
  unreadable value and never raises). Run-owned, so a new run starts empty and
  the state resets with the run. Never in `run.record` (its size cap and the
  game mirror). `ordinal` (default 1) is only read by accrual and advanced by a resolved
  offer. `banked` is capped at `MAX_BANKED_MOTIFS` (256) per body. While an offer is
  open the body's entry also carries `offer`, `{offer_id, required}` (RFC 0017 A4,
  #1140; see "A resolved offer" below), so the state is `{earned, ordinal, banked}`
  plus that optional key; `domain/skill_xp_track.py`'s `dump` writes it back, and
  accrual keeps it.
- Accrual: `services/skill_xp_service.accrue_banked`, called by
  `link_service._bank_crossings` (via `_accrue_skill_xp`) only after
  `crossing_bank_service.bank_crossings` has committed, so a bank failure
  propagates as in A1 and the accrual never runs. Best-effort in
  `record_pairs`' shape: stage in `begin_nested`, commit through
  `_commit_accrual`; a staging exception is logged and unwound by the
  savepoint (no `session.rollback()`), a failed commit is logged and rolled
  back. It never aborts the bank write or `ingest_events`, whose body is
  unchanged (still complexity 10). Locks: `run` (rank 7) alone, runs in
  `run_id` order through `run_service.lock_open_run`, always committed.
- Failure semantics: a skipped, bounded, poisoned or failed accrual loses that
  crossing's XP, accepted; nothing re-derives it from the bank rows. Skill XP
  never exceeds the bank: it is staged only for committed entries, at most one
  gain per banked row. An unreadable stored state is never overwritten (that
  body's crossings are skipped; the state is frozen until the run ends). A
  replay cannot double-count: credit dedupe produces no new crossing.
- No open run (or an ambiguous one, `open_run_for_actor` is `None`): the bank
  row is written, no XP accrues, logged `skill_xp_skipped_no_open_run`.
- Delivery: `refresh.skill_xp {earned, required}`, `required` =
  `skill_xp_required(ordinal, min(deepest_floor, MAX_INPUT),
  floors.service.seed_for_world(world))`, read by `skill_xp_service.report`
  (plain columns through `run_service.skill_xp_view`, no lock) and passed
  through `filter_skill_xp`. A growth refresh always carries it; alone only
  when `earned > 0`. A body whose XP moved is marked growth-due. For a game
  that did not declare `skill_xp` the report is still read, so up to three
  small plain-column reads per player growth frame.
- Logs (pseudonymous `actor_ref`, never the raw actor): `skill_xp_accrued`
  (INFO, after the commit; `actor_ref`, `run`, `gained`, `earned`, `required`,
  `ordinal`), `skill_xp_skipped_no_open_run` (INFO; `actor_ref`, `crossings`),
  `skill_xp_accrual_failed` (WARNING for `malformed_state`, `banked_bound`,
  `bad_input`; ERROR with the traceback for `exception`, `commit_failed`;
  `reason`, `actor_refs`, `run`, `crossings`, `error_type`),
  `skill_xp_state_unreadable` (WARNING, from `report`; `actor_ref`, `run`). No
  metric. The offer's four lines are under "A resolved offer" below.
- A resolved offer (RFC 0017 A4, #1140). It spends XP and advances the ordinal, in
  two best-effort steps on the `run` row (rank 7 alone, `db/LOCK_ORDER.md`), both in
  `services/skill_xp_service.py`.
  - Open: `offer_service.ask_offer` calls `open_offer` after `_enqueue_offer_jobs`,
    only in the `not existing` branch and only when it made rows (an exhausted
    offer, a re-ask and the R7 supersede path stamp nothing). It stamps
    `{offer_id, required}` with `required` at the stored ordinal, the run's
    deepest floor then and the seed, so the cost in force at open is what the
    resolution takes however the deepest floor moves. A prefetch opens the offer;
    the real ask reuses the rows and does not restamp. A different `offer_id`
    replaces the record, so an abandoned offer is overwritten by the next. It
    COMMITS what the host session has pending, even when nothing changed.
  - Consume: `resolve_offer_choice` calls `_consume_skill_xp` after
    `discard_issued_entries`, for a decline or a granted pick (not a refusal, a lost
    claim or an unusable candidate), and `_resolve_evolve_pick` and
    `_resolve_fuse_pick` call it when the pick queued its child job (not on
    `offer_evolve_lost` or `offer_fuse_lost`). `consume_offer` subtracts the stamped
    `required` from `earned` (clamped at 0), advances the ordinal (saturating at
    `MAX_INPUT`), clears the record, and `link_service.mark_actor_growth_due`
    follows. It stages in a SAVEPOINT and does NOT commit: the resolution's final
    commit persists it and releases the row lock. It runs after `_grant`'s and
    `decline_offer_candidates`' own commits (the lock order forbids `run` before
    `skills`), so the resolution is not one transaction: a crash in that window
    loses the consume and never doubles it. Nothing re-derives it: a replay returns
    at the already-resolved check, and a stale record is overwritten by the next
    open, with a late resolution of the old offer finding a mismatched id.
  - Not consumed: a replay, an abandoned or superseded offer, a canned fallback
    (the oracle sees no choice), an exhausted offer, a refusal, a lost claim, no
    open run, a non-player and an unreadable state (never overwritten). The
    oracle's pre-B1 level-up offers consume too: it cannot tell them apart.
  - After a consume that leaves `earned == 0` on a body with no other growth the
    game gets no immediate refresh (the alone-only-when-`earned > 0` rule is
    unchanged), only on the next accrual's absolute frame: late, not wrong. B1
    (#1066) should know.
  - Logs (`actor_ref` only): `skill_xp_offer_opened` (INFO; `world`, `actor_ref`,
    `run`, `offer_id`, `required`), `skill_xp_consumed` (INFO, logged when staged,
    before the caller's commit; `taken`, `earned`, `required`, `ordinal`),
    `skill_xp_consume_skipped` (INFO; `reason` `no_open_run`, `no_open_offer` or
    `malformed_state`), `skill_xp_consume_failed` (ERROR, no traceback;
    `stage` `open` or `consume`, `error_type`). A failure costs that offer's
    consume, never the grant or the decline.
  - Deploy: no migration, the record lives in the existing JSONB. Once an `offer`
    record has been written, an older oracle build reads the state as unreadable
    (an extra key) and freezes that body's XP for the run, so rolling the oracle
    back below this build is forbidden while such a run is open.
- Deploy: migration `e4a9c2f81b36` is migrate, then route traffic (every
  `select(Run)` names the column, so a new-code replica on the old schema fails
  its first run read). The downgrade drops stored XP; an older oracle ignores
  the column. `tests/integration/link_service/test_skill_xp_recorded_run.py`
  reports where the thresholds land on a scripted run and asserts no tuning.

The placed layer (RFC 0017 A3, #1063; D-PLACED, a proposal, not yet in
ARCHITECTURE.md). A `placement` frame spends a level-up's points on one
attribute of the sender's open body. The layer is the `placed_attribute`
table, keyed `(actor, body_ordinal, attribute)`: the first accepted placement
writes all six rows, so a row means "this body has a layer", and readers join
the open `body` row, so a closed body's rows are history.

- `placed_service.apply_placement` refuses with one of four reasons, logged
  and never sent on the wire: `not_a_player` (no database work),
  `body_moved` (the open body changed between `current_body` and the rank-9
  re-read), `over_ceiling` (the attribute's layer would pass
  `PLACED_CEILING`, an E1 placeholder) and `past_unspent` (more than the
  body-wide unspent balance, `POINTS_PER_LEVEL_UP` (3, an E1 placeholder) per
  level-up up to the highest ordinal claimed this life, minus every row's
  `life_spent`). The oracle trusts the game's `level_up_ordinal` (D-AUTH).
  A refusal rolls back the claim and the rows, so it changes nothing.
- Replay: the frame claims
  `replay_key("placement", world, actor, attribute, points, level_up_ordinal, seq, *epoch_parts(epoch))`
  in `ingested_event` through `ingested_event_service.claim_events`; `epoch`
  is the frame's optional game-process epoch (#335; B2 stamps it), and an
  absent one keeps the key a frame from before the field had. `body_ordinal`
  is not in the key. A lost claim is `placement_replayed`. The dispatcher
  acks and pushes the absolute growth refresh on every outcome.
- Audit: an accepted placement adds one `placement` audit row (`actor_ref`,
  `attribute`, `points`, `level_up_ordinal`, `body_ordinal`, the target
  attribute's points before and after, `replay_key`, `timestamp`, `reason`)
  in the same commit as the layer change; a refusal or a replay writes none.
- The sum: `attributes` on a refresh and `get_attribute_profile` (the
  invention prompt) are `min(100, neutral-scale use-derived + placed)`
  (`domain/placed.add_placed`); `placed` on the refresh is the layer alone,
  absent for a body with none. A body with only a layer still reports both.
  The balance sim, the pool bonuses and floor stat blocks never read it.
- The decay: every player death takes `vitals_decay_amount(decay_debt(floor))`
  off all six placed attributes evenly (operator resolution R3), through the
  neutral slope, rounded half away from zero, clamped to the points held and
  never refunded, under the death's own replay claim; it also zeroes
  `life_spent` and `life_ordinal` on every row (R2), so unspent points die
  with the life. Each moved row writes one `placed_decay` audit row, and the
  death's `player_death_skills_dropped` line gains `placed_decay_points`.
- Locks: `placed_attribute` is rank 2a; a placement takes 2a (through
  `placed_service._lock_layer`: one bulk insert of `sorted(ATTRIBUTES)`, then
  one `SELECT ... ORDER BY attribute FOR UPDATE`) then a `FOR
  SHARE` on the open `body` row (`body_service.lock_open_body`), a death
  takes 2, 2a, 6, 9 (`db/LOCK_ORDER.md`). A first placement racing a
  kept-skills death lands undecayed in the new life: an accepted residual,
  pinned by a test.
- Identity: every `placement_*` line and both audit rows name the body by
  `body_service.actor_ref`, never the raw `player:<peer_id>`, beside
  `body_ordinal`.
- Migration `d7a2f5c1e946` (chained from `e4a9c2f81b36`) is migrate, then route traffic: a new-code replica
  reads the table on every growth refresh, hello snapshot and player death.
- B2 (#1067) stamps `epoch` on every `placement`; deploy order: this oracle
  on every instance first (an older one refuses the key and closes 1008).
  B2 must still drop buffered `placement` frames when the body dies: the
  game's level resets every death and the epoch names a process, not a life,
  so a frame resent into the next life is applied to it.

`ISEKAI_AUX_JOB_BOUND_S` is optional (#873): the same bound for backfill,
mining and taunt jobs, which share the two slots. Each holds its slot around
`bounded_call` with `invention.service.aux_job_bound_s()`, so the clock starts
at slot acquisition and time queued for a slot is not counted. Unset, it is
derived from `T` for one round, since these jobs call `complete_with_retry`
directly and have no malformed re-ask: `3 * T + 5 + 30`, 935 s at the 300 s
default. A separate setting rather than the invention one, because the
derived defaults differ and the error names the setting that fired. Set
explicitly, it may not be under `ORACLE_MODEL_TIMEOUT_S`; `validate_config`
refuses to start otherwise. Startup logs the resolved value once at INFO, on
a line of its own after the invention bound's. A call held past it ends the
job `failed` with an `error` naming `aux_job_bound_s` and its value, logged
once as `backfill_job_failed`, `mining_job_failed` or `taunt_job_failed`, and
its cut attempt writes one `timeout` `model_call` row as above. The same
transaction appends one `aux_job_transition` activity audit (job id, kind,
`running` to `failed`, bound name and value, attempt, timestamp and the
initiating account: the job's `killer` for backfill, its `actor` for mining
and taunt), only if the terminal compare-and-swap landed: backfill and taunt
pass it to `job_runner.finish` on `FinishConfig.audit`, mining to its own
`_claim_terminal`. A transport failure, a rejection and a lost claim write
none. Nothing is written to the floor, no motif is mined and no taunt is
stored. Rollback is unsetting the setting and restarting, which returns the
derived bound; a job the bound already failed stays `failed`, and its audit
row is the record of it. A task cancel writes nothing, as for invention.
`conversation_service` takes a slot and calls the model unbounded, unless it has its own chat
backend (`ORACLE_CHAT_MODEL_BASE_URL`, above), where it takes no slot and runs under
`CHAT_BACKEND_BOUND_S`.

`ISEKAI_SPAWN_ATTRIBUTES` is `true` (default) or `false` (RFC 0012 A2, shipped
on by RFC 0013 A1, proposal D-SPAWNATTR, not yet in ARCHITECTURE.md). It
gates the producer only: on, a newly generated floor's hostiles, boss and
personas, and a backfilled replacement, carry an attribute block and their
archetype's resistance, a hostile spawn of a tabled archetype also carries a
`blow_type` (RFC 0014 A2; an older game build refuses it, see the rolling
deploy note under Floors), and the world's answer applies only with it on (RFC
0013 A5); off, generation is byte-identical to before (no attributes, no
resist, no `blow_type`), a stored answer included. Stored
floors, readers, validators and fill-on-read behave the same either way.
Because a written block is never edited, see the rolling deploy note under
Floors before deploying with it on. The game's offline mirror (B3, #696) is
gated separately by its `--spawn-attributes` switch, which is still default off
and governs the derived block, `resist`, `blow_type` and the boss's block: off, a
ranked hostile still carries the attributes its points bought, onto a neutral
block. Startup logs the oracle's value once at INFO.

`ISEKAI_FLOOR_POINTS` is `false` (default) or `true` (RFC 0021 A1). It gates the
producer only: on, a newly generated floor spends a point pool on ranked
encounters (see "The point pool" under Floors); off, generation is byte-identical
to before. Turning it on is an operator decision taken after every installed game
build carries RFC 0021 B1, B2 and B4 (`contract/README.md`, "Deploy order
(D-POINTWRITER)"): an older build refuses the floor, and one with S1 alone plays a
rare as a grunt. A stored floor is never edited, so one stored with ranks keeps
them after the setting is turned off, and an oracle rolled back below S1 cannot
read it. Startup logs it once at INFO on the `Producer gates:` line, before
`ISEKAI_SPAWN_ATTRIBUTES`.

`ISEKAI_TYPED_EFFECTS` is `false` (default) or `true` (RFC 0012 A3). It gates
the producer only. Off, the derived skill schema, the invention prompt, the
effect grammar excerpt and every prompt hash are byte-identical to before,
except the evolution prompt of a parent that already carries a stored
`damage_type` (Q-B: the type is left out of the parent's rendering while
nothing is offered); a typed reply the model emits anyway is refused as today,
by the live client's schema check. On, the schema offers an optional
`damage_type` (a bare `$ref`, never null) of `heat`, `chill` or `shock` on every
simple effect, and the prompt asks for it sparingly. `dark` and `light` are
never offered, and the validator refuses a simple effect carrying one as
`damage_type_disabled` in both states; the disabled set is
`contract.common.DISABLED_DAMAGE_TYPES` (beside `DamageType`, not in
`skills.clamps`, because the sim reads it and `balance` imports nothing from
`skills`), enabling one is a one-line edit there, and it moves the flag-on
prompt hash. The flag-on prompt is pinned by
`tests/fixtures/invention/prompt_snapshot_typed_effects.txt`.

- Recorded mode has no capture of the flag-on prompt until the operator records
  one, so `validate_config` refuses `ISEKAI_TYPED_EFFECTS=true` with
  `ORACLE_MODEL_MODE=recorded` at startup.
- The boundary is reader-first: S1 must be on every oracle and installed game
  build before the first typed skill is granted. A granted skill's stored
  `skill_json` keeps its `damage_type`, a pre-S1 build refuses it
  (`extra="forbid"`), and turning the setting off or reverting the code does not
  un-grant it, so rollback past the first granted typed skill is unsafe. It is
  per-process, so replicas can disagree while it is flipped; startup logs it
  once at INFO on the same line as `ISEKAI_SPAWN_ATTRIBUTES`. Enabling it is an
  operator decision taken after B4 (#700) lands and a flag-on recording exists.
- The Event gained an optional `resist_applied` (RFC 0012 B4, #700): the
  resistance that scaled a landed typed strike's HP damage, requiring
  `damage_type`. `Event` is `extra="forbid"`, so deploy the oracle on every
  instance first and game builds after: a game emitting it to an older oracle
  is refused, and a refusal can close-loop the link (as the capabilities
  paragraph under Floors records). Exposure is confined to a development
  server that set the explicit opt-in, because `validate_config` refuses
  `ISEKAI_TYPED_EFFECTS` by default and never in production.
  `contract/README.md` "Typed strikes and resistance" records it.
- `validate_config` refuses `ISEKAI_TYPED_EFFECTS=true` by default. It starts
  only with `ORACLE_MODEL_MODE=live` and the explicit opt-in
  `ISEKAI_EFFECTS_DEV_OPT_IN=true` (default false), with a startup warning
  that this process is not tenant-isolated and the opt-in is for a
  single-tenant development server only. It never starts when `environment`
  is exactly `production` (no other spelling is interpreted; the opt-in is
  what gates), and never with `ORACLE_MODEL_MODE=recorded`. Keep it off in
  production until tenant routing, isolated-process allowlisting and an
  audited ungrant migration are enforced by runtime configuration. On a dev
  database, rollback is a data reset; on production, or any database that
  matters, rollback is the reviewed migration below. Before enabling that
  process, run this read-only dry run and save its output; the stored `id`,
  `actor`, `granted_at`, `prompt_hash` and `skill_json` identify every
  affected grant:

  ```sql
  SELECT id, actor, granted_at, prompt_hash, skill_json
  FROM skills
  WHERE EXISTS (
    SELECT 1
    FROM jsonb_array_elements(skill_json->'effects') AS effect
    WHERE effect ? 'damage_type'
  )
  ORDER BY granted_at, id;
  ```

  If the result is non-empty, do not roll back the reader build or edit rows
  in place. Disable the producer, keep S1 readers deployed, and use a reviewed
  migration/ungrant procedure keyed by that saved inventory: coordinate the
  matching game-side removal, snapshot each row, then remove the grant in one
  audited transaction. There is no automatic ungrant on a flag flip.
- The sim (`balance/`) reads a type only on the strike:
  `stats.strike_damage_type` types the strike from the last `SimpleEffect` on
  `verb.strike.power` carrying a `damage_type`, whatever its op or sign (a
  negative `add` included) and whether or not it has a `when` (R12, the
  parity point B4 (#700) matches; the game's reader is held to the same rows
  by `contract/fixtures/strike_typing/01_vectors.json`). The type is the
  skill's for the whole fight: a typed effect whose modeled `when` is gated per round
  (`stats.conditional_arenas`) types the strike on a round its gate does not
  hold too. A typed effect on any other target is inert there. A landed
  strike's HP damage is multiplied by `1 - resist` for its type
  (`stats.strike_damage_multiplier`, exactly 1.0 untyped or for a disabled
  type); social will damage never reads resistance. Only an arena built with
  `stats.arena_for(..., enemy_resist=...)` (or, for a gated skill,
  `stats.conditional_arenas(..., enemy_resist=...)`, whose `arena_for_round`
  is the `per_round` hook) and run by `fight.simulate_arena` carries a table,
  and no production caller builds one yet: B4 (#700) landed the game's
  reader, not a wiring of a resist table into the sim, so `fight.simulate`,
  and so `check_balance`, still fights an enemy that resists nothing, so a
  typed skill gets its untyped twin's fight. Since RFC 0014 A1 the budget
  charges `RIDER_SURCHARGE` per typed effect (heat, chill or shock; `dark` and
  `light` have no rider row), and the verdict is flagged `unmodeled` with the
  name `"rider"`.

`ISEKAI_SHAPE_EFFECTS` is `false` (default) or `true` (RFC 0012 A7). It gates
the producer only. Off, the derived skill schema, the invention prompt, the
effect grammar excerpt and every prompt hash are byte-identical to before
(`invention.schema.UNEXPOSED_EFFECT_FORMS` is the hold-back), and a shape reply
the model emits anyway is refused by the live client's schema check. On, the
schema offers the `shape` form with its A7 clamps (`radius` 1..6, `intensity`
1..60, `duration_ticks` 700..7000, `skills/clamps.py`) and a required
`damage_type` of `heat`, `chill` or `shock`; the excerpt gains a `shape` key
(the clamps, its own `damage_types`, one example near the low end) and the
system text names the shape among the forms and asks for it rarely
(`prompt.SHAPE_EFFECT_STEERING`). With every type disabled the form is held
back even with the setting on. The flag-on prompt is pinned by
`tests/fixtures/invention/prompt_snapshot_shape_effects.txt`, and with typed
effects on too by `prompt_snapshot_typed_and_shape_effects.txt`, where the type
list appears twice, once per setting, on purpose.

- What the setting does not touch: the validator, the budget and the link's
  capability gate judge a shape the same either way. A shape is priced
  (`budget._shape_power`, tier-free) and scaled toward `(1, 1, 700)`; a reserved
  `dark` or `light` shape is refused as `damage_type_disabled`; and a grant or
  offer carrying a shape reaches only a game that declared `shape_effect`
  (#739, `api/link_capabilities.py`; A7 adds no filter of its own).
- Recorded mode has no capture of the flag-on prompt until the operator records
  one, so `validate_config` refuses `ISEKAI_SHAPE_EFFECTS=true` with
  `ORACLE_MODEL_MODE=recorded`. Live mode refuses it by default, and starts it
  only with `ISEKAI_EFFECTS_DEV_OPT_IN=true` (a warning, for a single-tenant
  development server only; this process is not tenant-isolated), never when
  `environment` is exactly `production`, until tenant-scoped rollout,
  isolated-process allowlisting, shadow-mode candidate logging and an audited
  ungrant/rollback procedure are enforced. Both settings on are reachable in
  live mode with the opt-in outside production; each warns on its own. On a
  dev database, rolling back a granted shape is a data reset. Startup logs it
  once at INFO on the `Producer gates:` line, between `ISEKAI_TYPED_EFFECTS` and
  `ISEKAI_SPAWN_ATTRIBUTES`. Enabling it is an operator decision taken after B9
  (#701) lands, those controls exist and a live flag-on recording exists.
- The sim never sees a shape (no position model, D-SIM), so a shape-only skill
  always passes `check_balance` and the budget's price is the only gate on its
  power. A shape-bearing verdict is flagged `unmodeled` with the code-constant
  sentinel `"shape"` (`balance.modeled.SHAPE_UNMODELED`, never model-authored)
  beside any `when` field names; a shape's required `damage_type` is read
  against the rider table too, so the default heat shape yields
  `("rider", "shape")` and carries `RIDER_SURCHARGE` (RFC 0014 A1). With a
  shape in a skill, that sentinel can now
  appear in three existing emissions whose key sets are unchanged:
  `unmodeled_fields` on the `invention_balance_gate_recorded` event (whose
  `balance_unmodeled` is then True), the `balance_rejected` verdict payload
  (`asdict(verdict)`), and each `balance_tiers` row of an evaluation's judged
  row, and so the row's `balance_unmodeled`. A shape-only skill is accepted, so
  it logs no gate event.
- A shape is not a typed effect for the evaluation's typed measure: its
  `damage_type` is required, so `typed_effect_count`, `typed_effect_types` and
  the report's typed rates leave it out, and its type is reported through its
  own facet, `shape:<verb>:<damage_type>`.
- The evaluation's skill traits (RFC 0012 E1, #707) live in
  `invention/evaluation_traits.py`, on the shared row predicates of
  `invention/evaluation_stats.py` (a leaf, so `evaluation_report` can import
  the traits without a cycle). The judge key `drawback_effect_count` counts the
  effects `budget.is_drawback` calls a drawback, each validated as an `Effect`
  first; it is `None` when any effect does not validate, and absent on a parse
  failure. `aggregate()["traits"]` reports typed, conditioned, drawback and
  unmodeled rates over the rows that passed each layer (a typed row now counts
  in the unmodeled trait and rate too, through its `"rider"` flag, RFC 0014 A1;
  unlike `typed_effects`,
  which is over the rows each layer evaluated), plus `granted_in_play`, a proxy
  stratum for implemented-or-reachable read off a play export's granted final
  attempts, never the balanced stratum and `applicable: false` on a sweep.
  `python -m isekai_oracle.invention.evaluation_traits compare BEFORE AFTER
  --out FILE` compares one row file re-judged at two commits.
- Candidate-policy replay over recorded evaluation rows (#862) lives in
  `invention/evaluation_spend.py`: for each of four ways to stop spending model
  slots on `balance_dominant` calls it reports calls saved and grants lost (a
  grant is `engine_accepted` and `balance_accepted is True`, never a player
  pick), labels the two it cannot measure offline (steering the prompt,
  feedback retry) as not measurable, and applies a stated bar the operator may
  replace. `python -m isekai_oracle.invention.evaluation_spend --rows
  LABEL=PATH [--rows ...] --out FILE` regenerates
  `docs/evaluations/2026-10-26-dominant-call-spend/results.json`, reads sweep
  rows or play-export rows, writes a scrubbed deterministic JSON file, and
  exits 2 with nothing written when an input is missing or empty.
- An evolution prompt renders a parent's shape whole in both states, its
  `damage_type` included (R6's edge); with the setting off a shape in the reply
  is still refused by the live client's schema check.

## Migrations

Alembic lives at `oracle/alembic/`, run via `uv run alembic upgrade head`.
Never use `create_all`/`drop_all`.

SQLModel enum columns store the enum's contract values, not Python member names.
Use SQLAlchemy's `values_callable` with `member.value` when defining an enum
column, and keep hand-written migrations on the same lowercase values. The
Alembic autogenerator compares the resulting `VARCHAR` shape but does not catch
this value-level mismatch.

## Management commands

`uv run python -m isekai_oracle.services.retention_cli prune --older-than 30`
reports, and deletes nothing, the `vital_credit` and `actor_progress` rows of
`enemy:` and `npc:` actors untouched for N days (default 30, tunable); an actor
counts as untouched only when its `vital_credit`, `actor_progress`,
`verb_proficiency` and `actor_event_window` rows are all older than N days
(liveness is judged across those four tables; only the first two are ever
deleted). The dry run prints every stale actor id (first 200, `--list-all` for
the rest) with its newest timestamp and the table it came from; add `--apply`
to delete, and keep that output (use `--list-all` with `--apply`): it is the
record of whose rows were deleted. Run the dry run first, and do not run
`--apply` within N days of deploying #210: rows written before it carry an
insert-time idle signal in `vital_credit` and `verb_proficiency` (their
`updated_at` only advances from that deploy onward). Run `--apply` with no live
game session: an ingest racing the prune can hit `NoResultFound` in
`lock_or_create_rows` (`db/locking.py:51-56`) and be retried by the link's
at-least-once replay (the cost is a retried batch, not data loss). `player:`
rows and ids of any other shape (including `actor:<instance_id>`) are never
deleted. A5 (#191), A6 (#193) and RFC 0010 must not regress this rule: a new
per-actor table or id shape needs its own clause here, and a delete is always
by positive id-prefix membership plus idleness, never by exclusion.

`uv run python -m isekai_oracle.services.kind_boundary_cli` is the rollback
check for the `generation_job.kind` and `model_call.kind` columns (#597). It
reads and prints only: for each table, every kind this build decodes (zero
counts kept) in enum order, then any stored kind it does not, marked `UNKNOWN to
this build`, and one verdict line. It exits 0 when every stored kind is one this
build decodes and 1 when any is not (argparse errors exit 2). The kinds come from
`GenerationJobKind` and `ModelCallKind` through `services/kind_boundary.py`;
there is no list to keep in step. Rolling back to build Y that carries the
command: run Y's image against the database and require exit 0. When Y predates
the command (the A3 to A5 builds), Y cannot be asked and the check is advisory:
run the current build's command and require 0 rows for every kind that Y's
`GenerationJobKind` and `ModelCallKind` (`git show
<Y>:oracle/isekai_oracle/models/generation_job.py` and `.../model_call.py`) do
not define. A kind with rows is what a rollback strands: its unfinished jobs are
never finished by Y, and `model_call` readers on Y raise `LookupError` (the skill
provenance route answers 500). Every row counts, terminal ones included, because
Y cannot decode those either.

`uv run python -m isekai_oracle.floors.turn <world>` turns a world's wheel by
one without a run, and `--reset` returns it to rotation 0 (RFC 0010 D-WHEEL).
It is a TESTING TOOL for
disposable worlds: it creates no run, logs `world_turned` / `world_reset`, and
a turn builds no floor -- it prints the
`python -m isekai_oracle.demo.seed_floor --world <world>` command that builds
the new rotation's floor 0. `--reset` keeps every stored floor row, so a later
turn REUSES the old rotation-1 floors and their `persona:r1:...` ids, which
collide with that era's conversation history, backfill jobs and run records;
never reset a world whose history matters. Under `python -m` Python warns that
the module was found in `sys.modules` before execution (`floors/__init__`
imports `floors.service`, which imports `floors.turn`); the warning is harmless
and is not suppressed. With the live-mode gate on, a command turn queues an
account job like any turn (RFC 0010 A4); it names no run and so has no record
to tell, and the job is rejected without a model call. `--reset` clears the
world's paragraph, so `hello` serves the shipped one again; a later turn by a
different run enqueues a fresh account job, but a command re-turn to the same
rotation reuses its job's key (`account:<world>:r<N>:command`) and enqueues
none. With `ISEKAI_ROTATION_MOVES` on too, a command turn queues a rotation
job the same way (RFC 0010 A5), rejected without a call for the same reason,
and `--reset` clears the world's stored moves with its paragraph.

RFC 0010's `run` table (RFC 0010 D-RUN)
is outside this command entirely: `run` rows are never pruned.
A row names its bodies' ids in `actors` but holds no per-actor credit (its
`skill_xp`, RFC 0017 A2, is keyed by player actor id, holds only XP counts and
best scores, at most `MAX_BANKED_MOTIFS` motifs per body, and goes with the
row), and its
`record` (D-MEMORY) holds no player actor id and no build, bounded
by the caps in `domain/run_record.py` (`MAX_RECORD_CHARS`), shaped counts, bounded by `MAX_SHAPED_FLOORS` and `MAX_SHAPED_COUNT`, and kill weights, bounded by `MAX_KILL_FLOORS` and `MAX_KILL_WEIGHT`.

RFC 0011's `body` table (RFC 0011 A1, #545) is outside this command
too: `body` rows are never pruned. Only `player:` actors ever get one (created
lazily by `services/body_service.py`, one per keep-nothing death after that),
so no `enemy:` or `npc:` row exists for `retention_cli` to consider, and a
player's closed bodies are the history its ordinals and once-per-body bravest
claims are keyed on.

RFC 0017 A1's `crossing_bank` table (#1061) is outside this command too:
`crossing_bank` rows are never pruned and have no cap. Only `player:` actors
and exactly `enemy:boss` write them (the invention allowlist,
`social.invention_withheld_kind`). A delete, if one is ever added, is by
positive id-prefix membership plus idleness, like the rule above.

RFC 0017 A3's `placed_attribute` table (#1063) is outside this command too:
its rows are never pruned. Only `player:` actors write them (a placement from
any other id space is refused `not_a_player`), and a closed body's rows stay
as history that nothing reads again, like the `body` rows they are keyed on.

## Local dev note

Do not `pre-commit install` here — the repo uses worktrees and the hook
would land in the shared `.git`. Run `uv run pre-commit run --all-files`
manually, or rely on CI.
