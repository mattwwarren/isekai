# Cross-table lock order

A Postgres deadlock needs a circular wait. Two transactions can only form one
if they disagree about the order in which they take locks, so the whole
defence is a single global order that every transaction follows.

`credit_service` already applies this *within* a table: `_lock_rows` sorts by
`(actor, verb)` and `_claim_events` sorts by `event.id`, both internally, so a
caller cannot opt out by passing its input in a different order.

Each takes its whole batch in one statement, so the sort is expressed in SQL
rather than by a Python loop: `_lock_rows` relies on `ORDER BY` beneath
`FOR UPDATE`, which is the order Postgres locks the rows in, and `_claim_events`
relies on `INSERT` applying its `VALUES` in the order given. Batching is what
keeps the cost off the round-trip count; the ordering guarantee is unchanged.

Ingesting an event now also advances `actor_progress`, so two tables are
locked in one transaction and the same reasoning has to span them.

## The order

1. **`actor_progress`** — rows sorted by `actor`, locked first.
2. **`verb_proficiency`** — rows sorted by `(actor, verb)`, locked second.

Any transaction touching both takes them in that order. A transaction that
touches only one is unaffected: a single-table transaction cannot be half of a
cycle.

## Why this order

`actor_progress` has one row per actor and `verb_proficiency` has up to
thirteen, so locking the narrow table first holds the wider table's locks for
a shorter interval. The direction is otherwise arbitrary — what matters is
that it is fixed, not which way round it points.

## Adding a third table

Give it a rank in the list above and sort its own rows internally, in the
function that locks them, the way `_lock_rows` does — one bulk statement whose
`ORDER BY` fixes the order. Do not sort at the call site: a guarantee a caller
has to remember is a guarantee that will be forgotten.
