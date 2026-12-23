# Cross-table lock order

A Postgres deadlock needs a circular wait. Two transactions can only form one
if they disagree about the order in which they take locks, so the whole
defence is a single global order that every transaction follows.

`credit_service._lock_rows` already applies this *within* a table: it sorts by
`(actor, verb)`, and `ingested_event_service.claim_events` sorts by `event.id`,
both internally, so a caller cannot opt out by passing its input in a
different order.

Each takes its whole batch in one statement, so the sort is expressed in SQL
rather than by a Python loop: `_lock_rows` relies on `ORDER BY` beneath
`FOR UPDATE`, which is the order Postgres locks the rows in, and
`ingested_event_service.claim_events` (like `placed_service._lock_layer`'s
insert) relies on `INSERT` applying its `VALUES` in the order given. Batching is what
keeps the cost off the round-trip count; the ordering guarantee is unchanged.

Ingesting an event now also advances `actor_progress`, so two tables are
locked in one transaction and the same reasoning has to span them. Motif
ingest does the same on its own side: since issue #44 a batch writes both
`motif_tracker_state` and `actor_event_window` under one commit, so the order
has to be total across all four rather than a pair of local conventions.

## The order

1. **`actor_progress`** — rows sorted by `actor`, locked first.
2. **`vital_credit`** — rows sorted by `(actor, kind)`, locked second.
   2a. **`placed_attribute`** — rows sorted by `(actor, body_ordinal, attribute)`, locked immediately after `vital_credit`.
3. **`verb_proficiency`** — rows sorted by `(actor, verb)`, locked third.
4. **`motif_tracker_state`** — rows sorted by `(actor, motif_id)`, locked fourth.
5. **`actor_event_window`** — rows sorted by `actor`, locked fifth.
6. **`skills`** — rows sorted by granted-skill id, locked sixth.
   6a. **`skill_pair_count`** — rows sorted by `(actor, elder_id, younger_id)`, locked immediately after `skills`.
7. **`run`** — rows sorted by `run_id`, locked seventh.
8. **`world_record`** — one row per world, taken after `run`, locked eighth.
9. **`body`** — rows sorted by `(actor, ordinal)`, locked ninth and last; no transaction holds it with `run` or `world_record`.

Any transaction touching two or more of these takes them in this order; a
transaction touching only one table is unaffected: a single-table transaction
cannot be half of a cycle.

## Why this order

`actor_progress` has one row per actor and `verb_proficiency` has up to
thirteen, so locking the narrow table first holds the wider table's locks for
a shorter interval. The direction is otherwise arbitrary — what matters is
that it is fixed, not which way round it points.

`vital_credit` sits between them on the same reasoning: at most two rows per
actor, narrower than `verb_proficiency` and wider than `actor_progress`, so
the widest table's locks are still held for the shortest interval. Its rank
is live rather than future-proofing from the day it was written — A2's
`credit_service.ingest` holds `actor_progress` (1), `vital_credit` (2) and
`verb_proficiency` (3) under one commit, and `skill_service`'s
`apply_player_death` (RFC 0007 A2, #319) holds `vital_credit` (2), `skills`
(6) and, since RFC 0011 A1 (#545), `body` (9) under another — no `actor_progress` in that one, since a player death no
longer records or reads a pending debt row. That second transaction is why the
vitals subtraction runs where it does: it settles the body's half of a death's
cost before the skills are locked, because taking rank 2 after rank 6 is
exactly the disagreement this page exists to rule out.

`motif_tracker_state` before `actor_event_window` is the same reasoning turned
the other way up: the tracker holds up to one row per `(actor, motif_id)` while
the window table holds exactly one row per actor, so the table with more rows
per actor goes first and the single-row table's locks are held for the shorter
interval.

That rank is load-bearing rather than future-proofing. Before #44 each
`write_through` self-committed, so the two tables' locks were never actually
held at the same time and the order between them could not have mattered. The
single shared commit is what makes them concurrent, and concurrent locks
without a fixed order are the circular wait.

`skills` was future-proofing when A5 wrote it down: the grant was its only
writer and that transaction held no other table's locks. A6 was the first
caller to hold it alongside another table — `skill_service`'s `record_death`,
`apply_decay` and `reset_decay` each took `actor_progress` (rank 1) and then
`skills` (rank 6) under one commit. RFC 0007 A2 (#319) retired all three: a
player death no longer records or spends a pending debt, so nothing in
`skill_service.py` locks `actor_progress` any more. The rank stays a live
guarantee rather than reverting to future-proofing, because A2's own
`apply_player_death` still holds `skills` (6) alongside `vital_credit` (2) in
one commit — see the `vital_credit` paragraph above.

`skill_service.credit_fires` and `skill_service.apply_panel_sacrifice` touch
`skills` alone and take the same single-table exemption everything else on
this page does.

`skill_pair_count` (RFC 0015 A5) is ranked 6a, immediately after `skills`, so the existing
numbers after it do not move. The reason is the three transactions that touch it: the counting step
(`skill_pair_service.record_pairs`) runs after `credit_fires` has committed and locks only pair rows,
through `db.locking.lock_or_create_rows`, which sorts internally; `apply_player_death` deletes the dropped
skills' pair rows after it holds `skills`; and the fusion's `_grant` deletes both parents' pair rows after
it has locked the parents. Each takes `skills` and then `skill_pair_count`, never the other way round, and
`skill_pair_service.delete_pairs_for` locks its rows `ORDER BY (actor, elder_id, younger_id) FOR UPDATE`
before it deletes exactly those keys, so it takes rank-6a rows in the same key order `lock_or_create_rows`
does (a bare `DELETE ... WHERE` would lock in scan order and could disagree with it). Taking 6a before 6
anywhere is forbidden.

`placed_attribute` (RFC 0017 A3, #1063) is ranked 2a, immediately after `vital_credit`, so the existing
numbers do not move. Two transactions hold it with another rank, both in the documented direction:

- `skill_service.apply_player_death` takes `vital_credit` (2), then `placed_attribute` (2a, one bulk
  `SELECT ... ORDER BY attribute FOR UPDATE OF placed_attribute` joined to the open `body` row in
  `placed_service.decay_layer`), then `skills` (6), then `body` (9). It takes 2a before `skills` and never
  after.
- `placed_service.apply_placement` takes an unranked `ingested_event` claim, then its six rows (2a,
  through `placed_service._lock_layer`: one bulk `INSERT ... ON CONFLICT DO NOTHING` of the six keys in
  `sorted(ATTRIBUTES)` order, then one `SELECT ... ORDER BY attribute FOR UPDATE`, the same
  single-statement shape `decay_layer` takes), then a `FOR SHARE` re-read of the open
  `body` row (9, `body_service.lock_open_body`), and then waits on nothing more: it only validates and
  commits.

No cycle: one would need a transaction that holds rank 9 and then waits on 2a, and none exists. The death
takes 2a before 9, and so does the placement. The strength is chosen on its own merits (no other
non-test oracle code takes `FOR SHARE` on `body`): `end_current_body` closes the body with a non-key
`UPDATE` (a `FOR NO KEY UPDATE` row lock), which conflicts with `FOR SHARE` but not with `FOR KEY SHARE`,
so the re-read waits for a death already in flight and then finds no open row at the ordinal it read, or
the next one. That mismatch is refused `body_moved` and rolls back the claim and the rows together.

That adds one wait edge, recorded honestly: a death holding 2 and 6 can now wait at the `body` row for an
in-flight placement that holds 2a and a `FOR SHARE` on that row. It is safe only because the placement
never waits on anything after it takes the share lock. **Forbidden edit:** a change that makes a
placement wait on rank 2, 3 or 6, or on any lock a death holds, after its body share lock closes a cycle
with the death and is not allowed.

The rule for anything keyed per body: it re-reads the open body under the rank-9 lock before it writes,
so a write never lands on a closed body or slips past a death in flight.

Two interleavings remain, neither a deadlock. A death not yet started when a placement wins the share
lock waits for the placement's commit; for a first placement there are no rows yet for `decay_layer`
(which runs before the close) to lock, so that commit lands undecayed on a body that then ends. Those
rows are stranded as history and never read again, because `credit_service.get_placed` and `decay_layer`
join open bodies only; no test asserts this. And a first placement racing a kept-skills death (the body
is not ended) is an **accepted residual**: `decay_layer`'s `FOR UPDATE` has no rows to lock, READ
COMMITTED does not show it the placement's uncommitted insert, and the placement commits full points into
the life after the death. It is indistinguishable from a placement arriving just after the death, which
the oracle must accept anyway. The only closes would put `body` (9) before `skills` (6) inside the death
(a body lock taken in `decay_layer`) or add a new lock to the death path, so it is left open and pinned by
`test_placed_death.py`'s `TestInterleavingTwoResidual`.

`invention_job` is exempt from the list for one reason that has narrowed with A5: it is ranked by no
number, but no transaction waits on one of its rows while holding `skills` or `skill_pair_count` in a way
that could close a cycle. Most touches are a single `SELECT ... FOR UPDATE` by primary key, never a sorted
multi-key batch. A `_grant` that retires parents is the one transaction that holds a job row and then
locks `skills` (6) and `skill_pair_count` (6a): a fusion, an upgrade pick of either kind and, since RFC 0017
A4, the passive single-parent evolution. Its compare-and-swap `UPDATE ... WHERE id` takes the job row first,
then `_retire_parents` locks `skills` sorted by id (`_lock_parents`), then `delete_pairs_for` locks
`skill_pair_count` by key. `_work` commits its claim before it resolves ancestry, so it holds no job lock
when `_grant` retakes the row. A cycle would need a transaction that holds `skills` or `skill_pair_count`
and then waits on that same, existing job row, and none does:

- `apply_player_death` locks `skills` and never touches `invention_job`.
- `credit_fires` locks `skills` alone, and its `_enqueue_evolutions` fan-out runs after that commit, in
  sessions of its own.
- `enqueue_fusion` locks `skills` and then only INSERTs a new job row, which nothing else can hold; its
  in-flight checks are plain, non-locking column selects. `_enqueue_evolution_job` is the same shape (parent
  row lock, plain select, new INSERT), and since RFC 0017 A4 commits on each refusal too, because the
  passive grant now locks that parent row to retire it.
- `enqueue_upgrade_candidate` (RFC 0017 A4) locks `skills` sorted by id through `_lock_parents`, runs plain
  non-locking selects and only INSERTs a new job row nothing else can hold. It ends its transaction on every
  path before it returns: the success path commits in `_enqueue_and_schedule`, and each refusal commits
  (nothing is pending) right after logging `offer_upgrade_skipped`. That second half matters:
  `enqueue_upgrades` calls it once per option, and a refusal that returned with its locks held would let
  the next call lock a fresh sorted batch whose ids need not sort after the first's.
- `record_pairs` locks `skill_pair_count` alone, after `credit_fires` has committed.
- `resolve_offer_choice`'s batch `UPDATE` retires only an offer's candidate rows. A legacy fusion job and
  a passive evolution carry no `offer_id`, but an RFC 0017 A4 upgrade candidate carries both an `offer_id`
  and one or two parents, so the batch does retire it while it is `offered`. The batch locks job rows only
  and runs after the grant's commit (or before `enqueue_fusion` locks `skills` on the legacy pick): job
  rows, then `skills`, the same direction as `_grant`. `fail_stale_offer_candidate` runs after a stale
  pick's rollback and holds only its own job row.
- Two grants of one fusion cannot meet: the compare-and-swap lets one through, and `enqueue_fusion`
  refuses a pair that has an unfinished job.
- Two grants of one upgrade candidate cannot meet either (the compare-and-swap on `offered`). Two
  candidates from different offers that name one parent can both be `offered` (`UNFINISHED_STATUSES` is
  `queued` and `running` only); the second pick's `_retire_parents` then finds the parent gone and rolls
  back, having taken the same locks in the same order. The passive and upgrade-evolve retire take one
  `skills` row instead of two. No new rank and no cycle.

A bravest's rite that ends `rejected` or `failed` releases its once-per-body claim (#1255):
`invention.service._terminate` locks its own job row by primary key (`SELECT ... FOR UPDATE`, then the
compare-and-swap) and then deletes one unranked `ingested_event` row by key
(`ingested_event_service.release_claim`), in one transaction that takes nothing else. A cycle would need a
transaction that holds that ledger key and waits on that job row, and none does: the only one that takes
the key is `teaching_service._claim_bested`, whose transaction then INSERTs a new job row nothing else can
hold. A claim of the same key that meets the delete waits for it, then wins the key.

The one exception is `offer_service.resolve_offer_choice`'s batch retirement of
a level-up offer's losing candidates (#141): an unordered `UPDATE ... WHERE id
IN (...)`. That is safe for a narrower reason than "single table": two batches
for the same `offer_id` can never both run. Every caller takes
`pg_advisory_xact_lock(hashtext(offer_id))` before its first read, and that
lock releases at that caller's own commit — including a grant's commit,
before its batch `UPDATE` ever runs — but the grant is visible to whichever
caller acquires the lock next, and that caller's own resolved-state check
(`_RESOLVED_STATUSES`) finds it and returns before reaching its own batch.
This exemption covers only that call, guarded by that same resolved-state
check; any other batch touch of `invention_job` still needs a rank in the
list above (or the same treatment, argued fresh for whatever new caller wants
it).

The bravest's banked rite (RFC 0017 A5, `services/rite_bank_service.py`) adds one writer, argued fresh
here: `consume`, a single-row `UPDATE ... WHERE id = :rite AND consumed_at IS NULL` by primary key, the
same shape as the single-touch exemption above, never part of a batch. The rite's `offer_id` is a bank
marker that never changes, so no offer-level batch (`decline_offer_candidates`) ever contains the rite
row. In a rite pick the resolution commits its own rows' decline first, then takes the rite row with the
consume and, in the same transaction, `_grant`'s own `UPDATE` of that row and the `skills` insert: the
existing job-row-then-`skills` direction, so no new edge and no cycle. A decline's consume is committed
alone. Two offers that showed the same rite contend on that one row and serialize there; the second
re-evaluates the `WHERE` after the first commits and moves nothing. The body check before the consume is
a plain statement-level read with no `body` lock: taking `body` (rank 9) before `skills` (rank 6) is
forbidden, so a rite granted in the instant a keep-nothing death commits is an accepted residual.

`run` and its append-only `run_transition` audit rows (RFC 0010 D-RUN) are ranked after every
per-actor table except `body` (rank 9, below), so that only `world_record` (rank 8, below) is ever taken
after them; `body` ranks higher still, but no transaction holds it with `run`. Three writers hold them on the host
session the link hands them, and all three commit before returning (the skill XP offer writers added
after the fold below are the one deviation: `consume_offer` stages and leaves the commit to its caller), so
the host never carries a `run` lock into anything else: `run_service.bind_run`
locks the run a hello names and, when that hello creates a run naming bodies,
every other open run in the world in `run_id` order (`ORDER BY run_id` beneath
`FOR UPDATE`), recording each abandonment in the same transaction;
`run_service.close_run` is a single upsert on one row and records each trusted
close in that transaction (and, for a `death` close, turns the wheel in it
too -- see `world_record` below); the skill XP accrual is the third, described
after the fold. The other
writer is the fold of the run's record (D-MEMORY), and it runs in a
short-lived transaction of its own (`run_service._fold`, R9): it reads floor
documents and the world's open runs without locking, then takes exactly one
`run` row lock and commits. Holding nothing else, it cannot wait while holding
ranks 1-6, so it cannot be half of a cycle with the transaction it rides on —
which is also why it is never folded into that transaction as a SAVEPOINT.
The third host-session writer is the skill XP accrual (RFC 0017 A2,
`skill_xp_service.accrue_banked`). It takes `run` (rank 7) alone on the host
session, after the crossing bank's commit and so with every lower rank already
released, inside a SAVEPOINT of its own, takes the runs it touches in `run_id`
order through `run_service.lock_open_run`, takes no other lock after `run`, and
commits before returning, even when nothing changed, so the host never carries
the lock on. Its SAVEPOINT is safe where the fold's would not be, because
nothing is held beneath it: the bank's commit has already released everything
the ingest held.
Two more host-session writers take `run` (rank 7) the same way (RFC 0017 A4, #1140): the resolved
offer's skill XP. `skill_xp_service.open_offer`, called by `offer_service.ask_offer` after an offer's
rows are first made, takes `run` alone through `run_service.lock_open_run` inside a SAVEPOINT and
commits through its own seam before returning, even when nothing changed, so it never leaves the lock
held (it therefore also commits whatever the host session has pending; its docstring says so).
`skill_xp_service.consume_offer`, called by `offer_service.resolve_offer_choice` and its evolve and
fuse entry picks, takes `run` alone inside a SAVEPOINT and does NOT commit: the resolution's own final
commit persists the consume and releases the lock. It stages only after the grant's and the decline's
own commits (`_grant`, `decline_offer_candidates`), so everything lower, `skills` (6) and
`skill_pair_count` (6a) included, is already released. Staging it earlier would take `run` (7) before
`skills` (6) on an upgrade pick, which this page forbids. Nothing is taken after `run`: the only
statement left before the commit is the lock-free in-process `link_service.mark_actor_growth_due`.
`invention_job` is unranked and exempt, and the batch `UPDATE` of a decline's job rows may still be
pending in the transaction when `consume_offer` takes `run`, but no holder of `run` ever waits on an
`invention_job` row, so there is no cycle. A failed consume unwinds its SAVEPOINT, which also releases
the lock it took.
The `world_shaped` fold (`run_service.fold_shaped`) also inserts one unranked
`ingested_event` row after the `run` lock, in the same transaction; a lost
claim rolls the transaction back and releases the lock, and no other
transaction takes `run` after `ingested_event`, so no cycle can form.
The kill fold (`run_service.fold_kill`, RFC 0013 A3) takes the same two in the
same order: the `run` row, then the unranked `ingested_event` row of the
death's `"death_kill"` key, in a transaction of its own.

`world_record` (RFC 0010 D-WHEEL)
is ranked eighth, after `run` (and before `body`, rank 9, which no transaction holds with it), because the one transaction that holds
both takes them in that order: `run_service.close_run` locks the run row
(the prior `FOR UPDATE` and the upsert) and then, for a `death` close,
`floors.turn.turn_world` takes the world's row through its
`UPDATE ... SET rotation = rotation + 1 ... RETURNING`, which is the row lock
and the atomic raise in one statement. Two closes turning one world serialize
on that row and each adds exactly one. No transaction takes `world_record`
and then `run`: the management command (`python -m isekai_oracle.floors.turn`)
takes `world_record` alone, `bind_run` and the fold never touch it, readers
(`floors.turn.peek_rotation` and the two readers built on it) take no row lock,
and the new rotation's floor 0 is generated after the close commits, in a
session of its own holding neither rank.

The turn's A4 hook, `floors.turn.enqueue_turn_work`, runs inside that
transaction while it holds ranks 7 and 8, so it takes no lock on a ranked
table: `body` (rank 9) is locked last, and every other rank is lower than it. It receives a statement-only session view, so it
cannot commit, roll back or begin the host transaction. Its writes (RFC
0010 A4, A5) are inserts on the unranked `generation_job` -- the account job,
and with `ISEKAI_ROTATION_MOVES` on the rotation job -- each behind a
savepoint of its own the view offers (`TurnWorkSession.savepoint`), which can
only undo itself. The account job's write-back, `floors.turn.apply_account`,
is a single-row `world_record` `UPDATE ... WHERE rotation = :n` in the job's
own session after the handler's earlier commit, holding nothing else. The
rotation job's write-back, `floors.turn.apply_moves` (RFC 0010 A5), takes the
`world_record` row with `SELECT ... FOR UPDATE` first, reads `moves` back to
keep the rotation's stored answer (RFC 0013 A4), and then runs the same
single-row `UPDATE ... WHERE rotation = :n` of one column, `moves`, in the
job's own session; that row lock is the only one its transaction takes. The
answer itself is written inside the death close's turn, under the
`world_record` row lock `turn_world`'s raise already holds, after `run`: it
takes no lock of its own. Floor generation reads `moves` with a plain
`SELECT` (`floors.turn.stored_moves`) and takes no lock on it.

`body` (RFC 0011 A1, #545) is ranked ninth, after `world_record`.
The rank is a statement about order, not about any transaction that holds it
with those two: none does. `run_service.close_run`, `floors.turn.turn_world`,
`run_service.bind_run` and the fold (`run_service._fold`) never touch it. It
has two multi-rank holders: `placed_service.apply_placement` takes
`placed_attribute` (2a) and then a `FOR SHARE` on the open row (9), and
`skill_service.apply_player_death` takes
`vital_credit` (2), `placed_attribute` (2a), `skills` (6) and then `body` (9) under one commit and never
`run` or `world_record` (the run's fold of a death is `run_service.fold_death`,
a session of its own after that commit). Its writers are
`body_service.end_current_body`, which closes the open row with a
compare-and-set `UPDATE ... WHERE ended_at IS NULL` and opens the next ordinal
in the caller's transaction, and `body_service.mark_bested_bravest`, the same
compare-and-set shape for one column (it never commits itself), and
`body_service.buy_slot`, a compare-and-set `UPDATE ... SET slots = slots + 1`
pinned on the slots the caller read, taken after `skills` (it never commits
itself). A reader takes no row lock, with one exception:
`body_service.lock_open_body` re-reads the open ordinal under `FOR SHARE` for a
write keyed per body (see the `placed_attribute` paragraph above), and never
commits. `body_service.peek_body` additionally
never inserts or commits. The lazy ordinal-0 insert in
`body_service.current_body` commits at once.
`skill_service.apply_player_death` calls `current_body` once, before its replay
claim and only when the frame names skills; its lazy insert commits anything
the session already has pending, which can happen only for an actor with no
body row (in practice a legacy actor that holds skills), and a keep-nothing
death never calls it.
`teaching_service._claim_bested`'s mark does not commit after a won claim: it
stays pending until `invention_service.enqueue_taught`'s own commit
(`invention/service.py:167`) persists the claim, the mark and the job in one
transaction, and each caller commits explicitly if `enqueue_taught` returns
`None`, so the rank-9 lock is always released before
`skill_service.credit_fires` takes `skills` (6) on the same open transaction
(`link_service.ingest_events`); a `body` lock carried across that call would be
taken before a rank-6 lock, the disagreement this page rules out. On the
lost-claim heal path (no job follows) the mark commits at once. Which commit
persists what: the lazy insert's commit persists the new ordinal-0 row; the
heal's commit persists the mark alone (a lost claim inserted nothing);
`enqueue_taught`'s commit persists a won claim, its mark and its job together.
No commit here persists an earlier event's bravest claim early, because a won
claim is never left pending past its own `enqueue_taught` (or the caller's
defensive commit); anything else the host session already had pending would
persist with the first of these commits, which is why `current_body` carries a
may-commit warning.

The hot path pays for this: every player event batch now adds a `SELECT` of
the world's open runs, a `SELECT ... FOR UPDATE` on one `run` row and a commit,
which serializes one world's folds on its open run. A batch with no player
event (and every death or grant with nothing to record) opens no session.

## Adding another table

Give it a rank in the list above and sort its own rows internally, in the
function that locks them, the way `_lock_rows` does — one bulk statement whose
`ORDER BY` fixes the order. Do not sort at the call site: a guarantee a caller
has to remember is a guarantee that will be forgotten.
