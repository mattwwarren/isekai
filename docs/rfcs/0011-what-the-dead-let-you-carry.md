# RFC 0011 — What the dead let you carry

**Date:** 2026-10-05
**Status:** shipped — settled in design 2026-10-05; [v0.8.0](https://github.com/mattwwarren/isekai/milestone/9), issues #542–#550; C1 #550 merged (#629); open remainder: epics #542 and #543 (milestone still open)
**Project:** isekai (異世界)
**Milestone:** [v0.8.0 — What the dead let you carry](https://github.com/mattwwarren/isekai/milestone/9)
**Issues:** Epics #542, #543; tickets #544–#550; #486 pulled in

## Summary

A death keeps one skill (D-DEATH). This RFC lets a body earn the right to keep
more. A **slot** is one more skill a body carries through death. Every body
starts with one. Once a body has bested floor five's bravest, its let-go panel
offers to buy one more, paid in proficiency out of the skills it is letting go,
which death was taking anyway. A bought slot is the body's for good, and later
deaths keep that many without paying again. No skill the body keeps loses a
point to the purchase.

A body is now defined. It ends at a death that keeps nothing (D-DEATH's
nothing-left door, after which the player is reborn from its origin per
D-LOAN). Its slots end with it, and so does its claim on the bravest's
reward: the next body may earn both again. The oracle counts bodies with an
ordinal, so "once per body" (D-BRAVEST, #483) is something the code can key
on.

Nothing new is a currency. "No skill points, no designed tree" stays true:
the price is proficiency, the one per-body quantity the game already has, and
the grants that fill a run are untouched. Offline, where nothing owns
proficiency, a body keeps one, as today. Slots are part of the full version.

## Motivation

- **The operator's ask** (2026-10-05, on #471): floor five's bravest should be
  a gate. Past it, a player may buy skill slots for increasingly significant
  amounts, and not before. The operator also proposed "leveraging skill XP
  (which we should have already for making sure skill evolution works)", which
  is what this RFC prices slots in.
- **The death keeps one, whatever the body grew.** D-DEATH's let-go names one
  skill (`game/combat/turn_based_combat.gd:648`, `DeathPayload.kept_skill`,
  `oracle/isekai_oracle/contract/link_message.py:145`). A run that invented six
  skills and a run that invented one both carry exactly one home. Nothing a
  body does across runs changes that.
- **A run never caps what it grants, and should not start.** Six paths grant
  a skill: invention, evolution (which keeps the parent and adds a child,
  `invention/service.py:192`), teaching, the level-up offer, the bravest, and
  the loan. None of them has a hold limit. A cap on what a body may hold at
  once would make every one of them learn "full", including inventions that
  land mid-fight. A cap on what fires would be a designed loadout. Both were
  refused (Rejected approaches). What crosses a death is the one place a
  limit already exists.
- **Every other progression is party-pooled.** Run XP, upgrade points, and
  embers live on one `RunState` synced to every peer
  (`game/run/run_state.gd:655`, `snapshot()`). A slot is a body's, so its price has to be a
  body's. Proficiency is the one per-actor quantity the game has
  (D-CREDIT, oracle-owned).
- **"Once per body" has no body to key on.** The bravest's claim is
  `["bravest_bested", world, actor, event_id]`
  (`oracle/isekai_oracle/services/teaching_service.py:179`), permanent per
  actor. The operator settled on 2026-10-05 that a body ends at a death that
  keeps nothing (#483). Today's key cannot re-arm.

## Design

### What the engine does today, and what has to move

Read against the tree at `668dcd3` on 2026-10-05.

1. **Strength is linear in proficiency, with no steps.** A skill expresses 60%
   of its authored strength at proficiency zero and 100% at 100
   (`domain/skill_progress.py:94`). Any point spent from a kept skill weakens
   it. That is why the price is paid from the skills *not* kept, not from any
   held skill. The thresholds are dormancy at 15 (an oracle bookkeeping flag
   the game never reads) and evolution at 75 (once per skill).
2. **A return keeps everything.** Only a player's death prunes the ledger
   (D-RETURN), so slots matter only at death. Nothing about a return changes.
3. **The death frame names one kept skill.** `kept_skill` is optional, and
   absent means nothing was kept (`link_message.py:118`).
   `apply_player_death` reads it (`services/skill_service.py:361`). Both sides
   and four fixtures carry it (`contract/fixtures/link_message/valid/37` and
   `38`, `invalid/37` and `38`). S1 replaces it with a list. Every
   consumer is ours, so it is migrated in place and nothing is shimmed.
4. **The refresh frame already carries per-actor state** (`vitals`, `verbs`,
   `attributes`, `backlashes`, `taunts`; `link_message.py:393`). The let-go
   panel must never wait on the oracle at a death (D-AUTH), so the slot count,
   whether buying is unlocked, and the next price travel there ahead of time.
5. **The bravest's claim is a ledger row with no body in it.** S1 keeps
   today's key shape for ordinal zero. Every claim already written still
   holds, and no migration rewrites a populated table.
6. **Credit on a refilled floor still pays proficiency.** Run XP on a
   re-stood hostile is zero (`run_state.gd:229`, keyed `floor:actor_id` and
   never cleared on refill), but a skill fire credits
   `FIRE_CREDIT × difficulty_weight`, which reads telegraph tier, the
   player's HP%, and enemies in range, not depth
   (`domain/skill_progress.py:110`, `domain/credit.py:180`). Farming is slow,
   not impossible. This RFC adds no control and measures the rate first (E1).

### Epic I — The body

The oracle learns which body an actor is on. A `body` row per actor carries
an ordinal, the body's slots, and when it started and ended. It is created
lazily at ordinal zero with one slot the first time the oracle needs it, so
every existing actor is on body zero without a data pass. A death whose kept
list is empty ends the body: the row closes, the next opens at ordinal plus
one with one slot, and the closing is logged. Only a death that keeps nothing
ends a body, wipe or not: a death that keeps a skill, a return, and a wheel
turn itself (RFC 0010) leave the body as it is.

The bravest's claim is keyed on the body. At ordinal zero the key is today's,
byte for byte. From ordinal one on, it carries the ordinal. A body that has
bested floor five's bravest is never paid again. The body after it, reborn
from its origin, may earn it once more. Whether the current body has bested
that bravest is also what unlocks buying a slot.

### Epic II — The keep

At death, the let-go panel names up to as many skills as the body has slots.
If buying is unlocked, the body has fewer than five slots, and the
proficiency of the skills it is *not* keeping covers the next price, the panel
also offers to keep one more. Taking it sends the death with one skill more
than the body's slots and `bought_slot`. The oracle checks the same three
conditions against its own rows. A passing purchase raises the body's slots
by one and keeps every named skill at the proficiency it held, in the same
transaction that prunes the rest. A failing one is refused whole with a
distinct code and logged. The death then keeps the first named skills up to
the slots the body already had, so a refusal never costs the player more than
the purchase would have.

The price is tuning, not contract: oracle constants, a base that roughly
doubles per slot, and a soft maximum of five slots. It is set so the first
two or three slots cost proficiency a body that grew a few skills will be
letting go anyway. It is paid out of the doomed skills' summed proficiency,
and no particular one pays, because all of them are pruned.

Offline, no refresh frame carries slots, so the panel names one skill exactly
as today. A bot or a scripted body keeps one and never buys (D-ASK's rule: an
unanswered choice never blocks a scripted body). The build screen shows a
body's slots and, once unlocked, the next price, in the plain register.

Then one evaluation reports what a slot costs in play: weighted fires per
slot on a descent and on a farmed early floor. The constants are turned on
that data, and refilled-floor credit (the likely long-term control) is decided
on it.

## Phasing

| Wave | Track A (oracle) | Track B (game) | Seams / docs |
|------|------------------|----------------|--------------|
| 0 (seams, blocking) | | | S1 — contract: kept skills, the buy, the slots |
| 1 | A1 — the body | B2 — slots on the build screen; bodies that never buy | |
| 2 | A2 — the keep and the price | B1 — the let-go panel keeps more than one | |
| 3 | | | E1 — evaluation: what a slot costs · C1 — docs |

S1 starts after RFC 0010's S1 has merged. Both edit
`contract/schema/link_message.json`, and neither runs alongside #472.

## Resolved decisions

Every `D-*` below is a **proposal**. None is the contract until a pull request
touching `ARCHITECTURE.md` carries it and the operator merges that pull
request. Rewords of standing entries are marked as such.

- **D-KEEP — A body keeps through death as many skills as it has slots.** A body starts with one slot. Once the body has bested floor five's bravest (D-BRAVEST), its let-go panel may buy one more, paid in proficiency out of the skills it is not keeping, at a price that rises per slot up to a soft maximum, both tuning. A bought slot belongs to the body until the body ends, and later deaths keep that many without paying again. No kept skill loses proficiency to a purchase. A body ends at a death that keeps nothing, by any door (a let-go naming none, the can't-pay fallthrough, or D-RATCHET's death roll), and its slots end with it. Offline nothing owns proficiency, so a body keeps one. A bot or scripted body never buys. Grants within a run are unchanged: nothing caps what a body holds or what fires.
- **D-DEATH — Death is what a downed body chooses, or can no longer pay.** *Rewords one clause.* Letting go names up to as many skills as the body has slots (D-KEEP), not one, each at the proficiency it held. The nothing-left door now also ends the body (D-KEEP). Everything else is unchanged.
- **D-BRAVEST — The miniboss on the fives.** *Rewords the claim and closes its two remaining open clauses (slots, the re-arm); RFC 0010 closes the third.* The reward is paid once per body, keyed on the oracle's body ordinal; a body ends at a death that keeps nothing. Besting floor five's bravest also unlocks buying slots for that body (D-KEEP), in proficiency rather than any new currency.
- **D-DOWNED, D-SACRIFICE, D-CREDIT, D-BODY, D-LOAN, D-RETURN, D-EMBER, D-SCOPE.** Unchanged. Let go still costs nothing (D-DOWNED): a bare let-go is free, and the slot purchase is an optional extra on it, paid only from skills the death prunes anyway. Everything a body held beyond what it keeps is still lost (D-DEATH). Proficiency gains a third sink beside evolution and the downed panel. The loan stays per body. A return still prunes nothing. Embers stay call-out only. Nothing here is an item.
- **D-AUTH — Server-authoritative from the first commit.** Unchanged. The let-go panel reads only the `slots` state the body already holds and never waits on the oracle; the oracle's answer to a purchase is authoritative, and a refused purchase keeps the first named skills up to the slots the body already had.
- **D-ASK — Only a body with somebody to answer is asked.** Unchanged. The full-run bot and every scripted or `--skip-intro` body are never offered a slot: they keep one skill at let-go and never set `bought_slot`.
- **D-BODY — The loan is per body, not inherited.** Unchanged. Slots are per body as well: a joining peer shows its own body's slots, never another's.

### Settled in design — 2026-10-05

The operator's answers in the design session that also settled RFC 0010. Each
item was put to the operator as named options with a recommendation, and the
operator chose; the mechanisms in items 2 and 3 are the recommendations the
operator accepted, and the operator's own words are quoted where given. This
RFC decides the currency D-BRAVEST still lists as undecided, and its C1 closes
that clause.

1. **A slot is one more skill kept through death.** Settled. A hold cap and an
   equip cap were refused (Rejected approaches). (A2, B1)
2. **Paid in proficiency.** Settled. It is the only per-body currency, it
   needs no per-player XP split, and it keeps "no skill points" true. (A2)
3. **Bought at death, from what is let go.** Settled. The operator asked that
   the first two or three slots not force a downgrade, and paying from the
   doomed skills means none ever does. (A2, B1)
4. **No farm control yet.** Settled. The operator expects a discount on
   refilled-floor credit long-term. Leaving it out now keeps limit testing
   easy. E1 measures first. (E1)
5. **A body ends at a nothing-left death.** Settled on #483 and carried here as
   the ordinal. (A1)

Read from the contract on review, for the operator to confirm before buildout:

6. **Every death that keeps nothing ends the body, by any door, and bought
   slots go with it.** D-RATCHET already says its death roll "keeps nothing and
   is reborn from its origin, with the same reach as D-DEATH's nothing-left
   door", and the can't-pay fallthrough and a let-go naming no skill keep
   nothing too. The game sends the can't-pay fallthrough
   (`game/scenes/game_over_flow.gd:93`) and the ratchet roll (`:136`) through
   `_die_with_nothing_kept` (`:102`), and a let-go naming none through
   `_let_go` (`game/combat/turn_based_combat.gd:648`), all with nothing kept.
   So a body
   with three bought slots that loses the ratchet's roll loses all three. The
   alternative, a body surviving a keep-nothing death it did not choose, would
   need a field on the death frame saying which door it was and a reword of
   D-RATCHET's reach. If the operator wants that, S1 gains the field and A1
   keys the ending on it. (S1, A1)

## Tickets

### S1 — Contract: kept skills, the buy, and the slots

- **Epic:** none
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** The death frame names one kept skill (`kept_skill`, optional, absent meaning nothing kept) and nothing carries a body's slots. Replace `kept_skill` on the `death` payload with `kept_skills`, an array of unique skill ids with at most five items, empty meaning nothing kept, and add `bought_slot`, a boolean defaulting to false; add an optional `slots` object to the refresh payload with `held` (integer at least one), `unlocked` (boolean), and `next_price` (number at least zero). Migrate both sides and every fixture that carries `kept_skill` in this ticket with no compatibility shim, since every consumer is ours, keeping behaviour identical: the game still sends at most one kept skill and never `bought_slot`, and the oracle still keeps at most one. Start only after RFC 0010's S1 has merged, since both edit `link_message.json`, and never alongside #472.
- **Scope:** D-KEEP, D-DEATH
- **Acceptance:**
  - A death with `kept_skills` empty, with one, and with two plus `bought_slot` each validates and round-trips on both sides in CI; a duplicate id, six ids, and a payload still carrying `kept_skill` are each rejected.
  - A refresh with and without `slots` validates and round-trips; a `held` of zero is rejected.
  - Every fixture that carried `kept_skill` is migrated, the drift test passes, and `game/contract/` is re-synced.
  - A scripted death that keeps one skill and one that keeps nothing behave exactly as before this ticket on both sides.

### A1 — Oracle: the body

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** Nothing on the oracle says which body an actor is on, so the bravest's claim (`teaching_service.py:179`) is per actor forever. Add a `body` table (actor, ordinal, slots defaulting to one, started and ended timestamps), with a row created lazily at ordinal zero the first time an actor's body is read, so no data pass touches existing rows. A death whose `kept_skills` is empty closes the current body and opens ordinal plus one with one slot, logging `body_ended` with the death's door; that is every door that keeps nothing (a let-go naming no skill, D-DEATH's can't-pay fallthrough, and D-RATCHET's death roll, all of which the game sends through `_die_with_nothing_kept` or an empty let-go), because D-DEATH and D-RATCHET already say each is reborn from its origin, and a body's bought slots end with it (settle item 6). Re-key the bravest's claim on the body: at ordinal zero keep today's key byte for byte so every existing claim holds, and from ordinal one add the ordinal. Expose whether the current body has bested floor five's bravest, for A2's unlock.
- **Scope:** D-KEEP, D-BRAVEST
- **Acceptance:**
  - An actor with no row reads as body zero with one slot, and the first read creates exactly one row.
  - A death keeping one skill leaves the body as it was; a death keeping nothing ends it and opens ordinal one with one slot, logged once; replaying the same death frame changes nothing.
  - A body holding skills and three slots that dies by a D-RATCHET death roll, by the can't-pay fallthrough, or by a let-go naming no skill ends with all three slots gone, and the next body has one slot.
  - A claim written before this ticket is still recognized on body zero; a bravest bested on body zero pays nothing again on body zero and pays once on body one.
  - A return and an RFC 0010 wheel turn leave the body unchanged.
  - The new revision is one head (`uv run alembic heads`) and upgrades an empty and a populated database without an allowlist.

### A2 — Oracle: the keep and the price

- **Epic:** II
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** A1
- **Context:** `apply_player_death` keeps at most one skill (`skill_service.py:361`). Keep every skill in `kept_skills` up to the body's slots. When `bought_slot` is set and the list is one longer, buy the slot only if the body has bested floor five's bravest, holds fewer than `SLOT_MAX` (five), and the summed proficiency of the skills not kept covers `slot_price(slots)` (a base that roughly doubles per slot, tuned so the first two or three slots are cheap). On success, raise the body's slots by one and keep every named skill at the proficiency it held, in the transaction that prunes the rest. On failure, refuse the purchase whole with a distinct code (`slot_locked`, `slot_unaffordable`, `slot_at_max`), log it, and keep the first named skills up to the slots the body already had. Carry `slots` (`held`, `unlocked`, `next_price`) on every refresh that names the actor and after every death, so the panel never waits (D-AUTH). Price constants live in one place, named for E1. Every single-kept-skill consumer widens to the list: the death path broadcasts one `grant` per kept skill after the `reset` (the comment at `skill_service.py:374` says the grant is what restores the node the reset zeroed, so a second kept skill without its own grant vanishes from the viewer), the `player_death_skills_dropped` log carries the kept ids as a list, and `api/link.py`'s handling of a death's kept skill reads the list.
- **Scope:** D-KEEP, D-DEATH
- **Acceptance:**
  - A body with two slots that dies naming two skills keeps both at the proficiency they held and prunes the rest.
  - An unlocked body whose discarded skills cover the price buys a slot: its slots rise by one and every named skill is kept with its proficiency unchanged.
  - A locked body, an unaffordable buy, and a body at five slots are each refused with its own code and logged; each keeps only the first named skills up to its existing slots.
  - A replayed death frame buys nothing twice and changes nothing.
  - A refresh naming the actor carries `slots` matching the body row, and `next_price` equals the price constant for the next slot.
  - A death keeping two skills broadcasts two `grant` frames after the `reset`, and the viewer shows both.

### B1 — Game: the let-go panel keeps more than one

- **Epic:** II
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** S1, B2
- **Context:** The downed panel's let-go row names one skill (`game/ui/downed_panel.gd`, `turn_based_combat.gd:648`). Let it name up to `slots.held` skills, read from the body's `slots` state that B2 stores. Widen every single-id keep on the game side to a list so the local ledger matches the frame: `SkillLedger.keep_only` (`game/net/skill_ledger.gd:105`), `_pending_death_kept_skill_id` (`game/actors/actor.gd:233`), `_let_go`, and `can_keep_skill`. When `slots.unlocked` is set, held is under five, and the summed proficiency of the unnamed skills covers `slots.next_price`, offer keeping one more, saying in the plain register what the dead take for it; taking it sends `kept_skills` one longer than `held` with `bought_slot`. The panel reads only state the body already holds and never waits on the oracle (D-AUTH). With no `slots` object (offline, or an oracle before A2) it names one skill exactly as today. Panel text is checked against D-CARD and Lore 0002.
- **Scope:** D-KEEP, D-DEATH, D-AUTH
- **Acceptance:**
  - With `held` two, let-go names up to two skills and the death frame carries them in order, and the game's own ledger keeps exactly those two.
  - With buying unlocked and affordable, the panel offers one more; taking it sends `bought_slot` and one skill more than `held`. With it locked, unaffordable, or at five, the offer is absent.
  - With no `slots` object, the panel and the death frame are identical to today's.
  - The input-handled flag is clear after each choice; gdUnit4 covers each case.

### B2 — Game: slots on the build screen, and the bodies that never buy

- **Epic:** II
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** Nothing shows a body how many skills it carries through death. This ticket owns the game-side `slots` state: parse it off each refresh that names the body, store it on the body where the run snapshot can carry it to a joining peer, and default it to one held, locked, when absent; B1 reads it from here. Show `slots.held` on the build screen (`game/ui/build_screen.gd`) and, when `slots.unlocked` is set, the next price, in the plain register, hidden when no `slots` object has arrived. The full-run bot and every scripted or `--skip-intro` body keep one skill at let-go and never buy (D-ASK). A joining peer shows its own body's slots, never another's (D-BODY).
- **Scope:** D-KEEP, D-ASK, D-BODY
- **Acceptance:**
  - The build screen shows held slots and, once unlocked, the next price, and shows neither with no `slots` object.
  - The full-run bot's let-go keeps one skill and never sets `bought_slot`, with or without `slots`.
  - Two peers with different slots each see their own.
  - gdUnit4 covers the screen and the bot's let-go.

### E1 — Evaluation: what a slot costs in play

- **Epic:** II
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** A2, B1
- **Context:** The price is tuning and nothing measures it. Against a local oracle on recorded fixtures (no live model; credit needs none), measure how many weighted skill fires a body needs to afford each of the first three slots on an ordinary descent, and on a farmed early floor (re-stood fodder at full HP). Report the numbers under `docs/evaluations/` against the rubric there, recommend price constants, and say whether refilled-floor credit needs a discount yet. Change no constant in this ticket.
- **Scope:** D-KEEP
- **Acceptance:**
  - A dated report under `docs/evaluations/` gives fires per slot for slots two to four on both a descent and a farmed floor, with its method and seeds.
  - The report recommends constants and states, with its numbers, whether a refilled-floor discount is needed now.
  - No test reaches a model, and no constant changes in this ticket.

### C1 — Docs: carry these decisions into ARCHITECTURE.md

- **Epic:** none
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** A1, A2, B1, B2
- **Context:** Add D-KEEP to ARCHITECTURE.md under Game mechanics & economy; reword D-DEATH's let-go clause and D-BRAVEST's claim as stated above, deleting D-BRAVEST's two remaining open clauses (buying skill slots with skill points, and the claim's re-arm not being built) in favour of D-KEEP's terms and A1's ordinal; cite D-DOWNED, D-SACRIFICE, D-CREDIT, D-BODY, D-LOAN, D-RETURN, D-EMBER, and D-SCOPE as unchanged, with D-DOWNED's "let go costs nothing" read as a bare let-go staying free. Land only after RFC 0010's C1 has merged, one ARCHITECTURE.md pull request at a time. The operator approves and merges this pull request; no agent merges a change to ARCHITECTURE.md.
- **Scope:** D-KEEP, D-DEATH, D-BRAVEST
- **Acceptance:**
  - D-KEEP appears with a link to this RFC's resolved decisions, and the D-DEATH and D-BRAVEST rewords each state what they replace.
  - No open clause about skill slots, skill points, or the claim's re-arm remains in D-BRAVEST, and no `Open` label is left on it.
  - The entries cited as unchanged are not edited, and no `confirmed by the operator` line is written by an agent.

## References

- `oracle/isekai_oracle/contract/link_message.py:118` — `DeathPayload` and its single `kept_skill`, which S1 makes a list.
- `oracle/isekai_oracle/contract/link_message.py:393` — `RefreshPayload`'s per-actor fields, which `slots` joins.
- `oracle/isekai_oracle/services/skill_service.py:287` — `apply_player_death`, where A2 keeps up to the body's slots and buys one; `:361` reads `kept_skill` today.
- `oracle/isekai_oracle/services/teaching_service.py:168` — `_claim_bested`, and `:179` its per-actor key, which A1 keys on the body.
- `oracle/isekai_oracle/services/teaching_service.py:46` — `BRAVEST_FLOOR = 5`, the gate D-KEEP unlocks on.
- `oracle/isekai_oracle/domain/skill_progress.py:94` — `effect_scale_for_proficiency`, linear, which is why the price comes from skills not kept.
- `oracle/isekai_oracle/domain/skill_progress.py:110` — `fire_credit`, difficulty-weighted and not depth-weighted, which E1 measures.
- `oracle/isekai_oracle/domain/credit.py:180` — `difficulty_weight`, the context model behind every credit.
- `oracle/isekai_oracle/invention/service.py:192` — `enqueue_evolution`, which stamps `evolved_at` and keeps the parent, one of six grant paths this RFC leaves uncapped.
- `game/combat/turn_based_combat.gd:648` — `_let_go`, which records the one kept skill B1 widens.
- `game/combat/downed_resolver.gd:23` — `LET_GO`, the panel option.
- `game/ui/downed_panel.gd` — the let-go row B1 changes.
- `game/ui/build_screen.gd` — where B2 shows slots.
- `game/run/run_state.gd:655` — `snapshot()`, the one run state synced to every peer, the reason run XP, upgrade points, and embers cannot price a per-body slot.
- `game/run/run_state.gd:229` — `record_defeat`, keyed `floor:actor_id` and never cleared on refill, so ascent pays no run XP.
- `contract/fixtures/link_message/valid/37_death_keeps_a_skill.json`, `valid/38_death_keeps_nothing.json`, `invalid/37_death_kept_skill_empty_string.json`, `invalid/38_death_kept_skill_null.json` — the four fixtures that carry `kept_skill`, which S1 migrates.
- `docs/evaluations/README.md` — the rubric E1 reports against.
- `docs/rfcs/0010-the-turn-of-the-wheel.md` — S1 sequencing, and the run and wheel a body survives.
- Issue #483 — the definition of a body, which A1 makes an ordinal.
- Issue #471 — the operator's ask.
- Issue #472 — `chain_effect.window_ms`; a contract change never run alongside S1.

## Handoff Brief

**Authored:** 2026-10-05 at 668dcd3
**Exit:** 1 sprint block

### Decisions

- **D-1 — A slot is a skill kept through death.** Rationale: the only reading that touches no grant path; death's keep-one is the existing limit. Reverses at: never for this RFC.
- **D-2 — Priced in proficiency.** Rationale: the only per-body currency; avoids the per-player XP split; keeps "no skill points" true. Reverses at: E1, only if the numbers show proficiency cannot price it.
- **D-3 — Paid from the skills let go, on the panel.** Rationale: no kept skill is ever downgraded, which the operator asked for. Reverses at: B1 plan review if the panel cannot show the price legibly.
- **D-4 — A body is an oracle ordinal; ordinal zero keeps today's claim key.** Rationale: no data pass on a populated table. Reverses at: A1 plan review.
- **D-5 — No farm control yet.** Rationale: the operator wants limit testing easy. Reverses at: E1's report.

### Rejected approaches

- **A hold cap** — all six grant paths learn "full", and an invention can land mid-fight on a full body.
- **An equip cap** — a designed loadout in a game pitched on "no designed tree"; unequipped skills never fire and so never credit.
- **New persistent "skill points"** — needs per-player run XP first, and rewords the identity line.
- **Embers** — party-pooled, and D-EMBER is call-out only.
- **A shop at the checkpoint or hub** — every purchase weakens a kept skill.
- **A purchase only at the bravest moment** — later gates do not exist; floor fifteen's bravest pays nothing.
- **Refilled-floor credit discount, per-run floor credit bound** — fixes for a farm not yet observed; the discount is the likely later control.

### Evidence

- See `## References` and *What the engine does today*.

### Do not re-adjudicate

- **Cut from scope:** per-player XP, equipment drops, a party system, backing off the level-up's skill offer.
- **Deferred:** refilled-floor credit discount → E1's report. Price constants → E1.
- **Exit choice:** Exit 1, a sprint block like RFC 0010, sequenced after it.

### Orchestrator brief

- **Drives:** `/sprint-buildout` on this RFC after RFC 0010's block is filed; dispatch S1 only after RFC 0010's S1 merges.
- **Gates:** sprint-buildout's Approve/Abort; C1 after RFC 0010's C1 merges; #472 never alongside S1; the operator merges every ARCHITECTURE.md pull request.
- **Terminal state:** seven tickets merged, E1's report filed, C1 merged by the operator.

## Issues

Issues: Epics #542 (I), #543 (II). Tickets S1 #544, A1 #545, A2 #546, B1 #547,
B2 #548, E1 #549, C1 #550. Pulled in: #486 (a sibling of C1, not in any ticket's
scope). Blocked by RFC 0010: S1 #544 on #526, C1 #550 on #538. Milestone:
https://github.com/mattwwarren/isekai/milestone/9
