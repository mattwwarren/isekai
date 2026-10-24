# RFC 0003 — Origin, lore, and the First Loan

**Date:** 2026-09-13
**Status:** shipped — no milestone; built directly in #148 before buildout and restated as D-LOAN, D-SEED and D-BODY
**Project:** isekai (異世界)
**Milestone:** none — built before buildout (#148)
**Issues:** none — built before buildout (#148)

## Summary

isekai generates most of its own content and has, so far, had nothing for that
content to sound like. A floor the oracle names for the first time, a persona
backfilled from a death, and a skill the model flavors are each invented in
isolation, against no register and no cosmology. This RFC gives them one, and it
does it by reading the game's existing architecture back as a world rather than
by inventing a fiction beside it.

The seed is two lines, staged as a silent-film card before the first floor:

> There is but one truth. Death is infinite and impermanent.
>
> We become one to vanquish evil. What we do from now on is entirely our own.

Four claims, each a mechanic that already exists. The Thirteen are the one
truth (D-VERBS, D-GEN). Death is infinite and impermanent is selective decay
(D-DEATH). *We become one* is the Chorus — the dead, who watch, name, pay, and
teach, which is the in-world account of every system the oracle owns (D-NPC,
D-CREDIT, D-MOTIF). *What we do from now on is entirely our own* is the
generation boundary said as a release. The antagonist falls out of the same
reading: **the Rote**, one shape that wants to be everyone's, which is the
designed skill tree the project exists to argue against.

The card ends into the **First Loan**: the run's one authored decision, taken
before a player has moved and therefore before the Chorus has anything of theirs
to read. A leaning (the shape of a body one of the dead had) and a borrowed rite
(one named figure, still carrying their name) — offered so they can be outgrown.

The opening card, the First Loan screen, the shipped offer, and the run-state
plumbing have landed; see [References](#references) for where each piece lives.
The tickets below are what that slice does not do: carry the register into
generation, and give the loan a life after floor zero.

Shared world between players is deliberately absent here. RFC 0001 reserved RFC
0002 for it, that number is still free, and the lore document carries a
`## Reserved ground` section stating what a shared world may assume without
committing this milestone to any of it.

## Motivation

Three concrete gaps, all of them visible in the code today.

**The register that exists is three sentences wide, and nothing extends it.**
`core/config.py`'s `world_flavor` already conditions the invention prompt — "a
stack of stone floors under a city that has forgotten it. Light comes from lamps
someone else lit" — and `conversation_service.py` already passes the same text
into NPC dialogue. It is good, and it is all there is. Three sentences will
condition a skill name; they will not make the twentieth invented skill sound
like it came from the same place as the first, and they say nothing at all about
what death, the dead, or the descent's antagonist are. A tree assembled out of
twenty unrelated registers reads as output rather than as a world. Lore extends
`world_flavor` without becoming a second contract, because a model that fails
lore fails nothing — only the Effect grammar can fail validation (D-GEN).

**A new player has nothing to invent from.** Invention needs events; a player at
the mouth of floor zero has none. Today the run answers that by starting with
one upgrade point, which is a resource, not a decision, and says nothing about
what the player is about to become. The First Loan turns the cold start into the
run's first characterful choice and, uniquely in this design, does it with
authored content — which is exactly why the lore is written so the mechanic
argues against itself: a loan exists to be replaced.

**The game has no opening.** `GameBootstrap._ready()` builds an arena and spawns
a body. A player's first second of isekai is a square on a floor, and the thesis
the whole architecture serves is never stated. It is worth two cards.

## Design

### Epic V — The world's voice

Lore lives in `docs/lore/` as prose, never as data, and never as a gate. It has
exactly two consumers: a person writing a screen, a persona, or a room name, and
the oracle's prompts, which draw vocabulary and register from it so the
twentieth invented skill sounds like the first.

The distinction that keeps this safe is between **imitable** and **obeyable**.
The Effect grammar is obeyable: a document outside it is rejected and never
applied (D-GEN). Lore is imitable: a prompt may quote it, and a model that
wanders off register produces a worse name, not a validation failure. No lore
document ever gains the power to reject anything, and no prompt is allowed to
turn a lore claim into a constraint the pipeline enforces.

Carrying the register into generation means four touch points, in this order of
value: the invention prompt (a skill's name and flavor), NPC conversation (where
a player hears the most words of the world's voice, and which already reads the
same `world_flavor`), floor generation (what a floor and its rooms are called),
and persona backfill (how a named body on a floor speaks). Each is a
snapshot-tested prompt change against recorded fixtures, so none of it can reach
a model in CI (D-LLM).

Two constraints bound all four. `world_flavor` stays the base text and stays
overridable through `ISEKAI_WORLD_FLAVOR`; lore extends it and never replaces it
silently. And a recorded capture is keyed by the hash of the prompt that
produced it, so any prompt edit re-keys every fixture — the by-motif fallback in
`invention/client.py` is what absorbs that, and a ticket that changes a prompt
has to say so.

### Epic VI — The First Loan

The loan is one decision in two halves, taken once per player body on the
authority. The listen host also shows the opening cards; a joining peer starts
at the loan screen after its body has replicated.

The **leaning** spends the first level of an ordinary `RunState` upgrade. That
is deliberate single-sourcing rather than a shortcut: the starting boost and
every later level-up then speak one vocabulary, a leaning cannot drift from the
upgrade it names, and the oracle has a single categorical signal — dodge, sneak,
speed, strength, social, survival — for which dimension to bias early invention
toward, which is the whole reason the player is asked for a stat boost before
they are asked for a skill.

The **borrowed rite** is a whole Skill document, granted through
`SkillLedger.apply_grant`, so the one authored skill list in the game passes the
validation an oracle grant passes. It starts at proficiency zero, which
`EffectInterpreter` already expresses at `EFFECT_SCALE_MIN`, and its trigger is a
shipped motif — so it fires only when the player happens to make the dead
person's figure, and only reaches its authored strength once they have made it
often enough to have earned it. The mechanic and the lore say the same sentence:
it is not yours; use it until it is.

What the landed slice does not yet do is close the loop. A loan that is used
well should become a skill of the player's own, with the borrowed rite in its
`lineage` — the first entry in a tree whose second entry the model invented. And
the provenance of a lent skill currently borrows C4's `taught_by`, which is
close in spirit and not quite the same claim.

## Phasing

| Wave | Track L (lore) | Track O (origin) |
|------|----------------|------------------|
| 0 (seams) | L1 — lore register in the invention prompt | O1 — scripted origin and a capture of the opening |
| 1 | L2 — floors and personas in the Chorus's voice | O2 — a borrowed rite evolves · O3 — provenance for a lent skill |
| 2 | — | O4 — a joining peer and the run's loan · O5 — the leaning reaches the oracle |

## Resolved decisions

- **D-TRUTH — The one truth is the verb set.** The Thirteen are the world's only law, are never extended, and are never presented as skills. Every in-world explanation of what a body can do resolves to them. This is D-VERBS and D-GEN stated in the world's voice, and it mints no new mechanic.
- **D-CHORUS — The dead are the engine's diegesis.** Events are what the dead can see; motifs are figures they notice; invention is them naming one; provenance is which of them watched; embers are one of them paying a death for you; teaching is one of them broken into handing a figure over. The model is never a designer outside the world handing out powers. No system is invented here — every clause names one that already exists.
- **D-ROTE — The antagonist is the designed tree.** The Rote is one shape that wants to be the shape of everyone: the project's own motivation section made into a villain, which is what makes it generatable, since every new floor is another argument for the same claim. "A floor it holds has no figures, only one repeated in every body" is how the Chorus *describes* a deep floor, not a property the floor generator is asserted to have — no ticket here implements convergent hollows, and the description stands whether or not one ever does. The name is deliberately not "the Pattern": `invention/prompt.py` already spends "the pattern they played" on the player's own motif, and one word cannot mean a thing and its opposite in the same prompt.
- **D-LOAN — The origin is the one authored skill, and it is authored to be replaced.** Each player body is offered one leaning and one borrowed rite before its first descent. The leaning occupies the first level of the shared ordinary run-upgrade vocabulary — it costs no upgrade point, the same as a level-up reward — and the rite is a whole Skill document granted through the ordinary grant path at proficiency zero, triggered by a shipped motif. Nothing else in the game grants an authored skill, and a player who outgrows the loan never receives another authored one.
- **D-SEED — An authored starting skill is inside D-GEN and outside D-SCOPE's exclusion.** D-GEN bounds what a *model* may invent and how any skill must express itself; it does not say the game may ship no skill document. The lent rite is validated by the same grammar an oracle grant is validated by, so nothing outside the Effect grammar is ever applied and D-GEN is untouched. D-SCOPE excludes *player-declared* skills: the player picks from a shipped list and authors nothing, so that exclusion is untouched too. This decision exists so a plan reviewer does not have to reconstruct the argument, and it is the only exception — widening it needs a new RFC.
- **D-CARD — The world speaks on the card; the game speaks on the screen.** The opening is a silent-film intertitle: black ground, iris, serif type, a reel flicker, no art and no audio (D-SCOPE). It states and never explains. Every surface after it — the loan, the build panel, the decay screen — is visibly UI and explains without stating. Keeping that line clean is what lets the card stay two sentences long.
- **D-LORE — Lore is imitable, never obeyable.** `docs/lore/` is prose, is not a contract, and gates nothing. Prompts may quote it; no prompt may turn a lore claim into a constraint the pipeline enforces, and no lore document may reject a document. A model that wanders off register produces a worse name, not a validation failure.
- **D-ASK — Only a body with somebody to answer is asked.** The listen host's local body gets the opening and the loan. A headless `--server` has no local modal, but arms a loan for each remote body; a `--bot=`, tool driver, or `--skip-intro` has no local/remote offer when the latter flag is present. An unanswered modal never blocks a scripted body.
- **D-BODY — The loan is per-body, not inherited.** (Written as `D-O4` on 2026-09-19; renamed 2026-09-20, since a decision id names a principle rather than the ticket that settled it.) A joining peer receives an authority-owned pending bit in the run snapshot, renders the same shipped offer without replaying the opening cards, and sends its two-part answer through a `RunState` request/result RPC pair. The leaning mutates the shared run upgrade vocabulary; the borrowed rite is keyed to the joining actor, so one player's starting skill never appears in another player's ledger.

## Tickets

### L1 — Lore register in the invention prompt

- **Epic:** V
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** `core/config.py`'s `world_flavor` conditions the invention prompt on three sentences of setting and nothing else — no vocabulary for death, the dead, or the antagonist, so invented names do not sound like one another across a tree. The vocabulary and writing rules in `docs/lore/0001-the-one-truth.md` are written to be imitated; this ticket carries them in as an extension of `world_flavor`, never as a replacement and never as a gate.
- **Scope:** D-LORE, D-CHORUS, D-TRUTH, D-SEED
- **Acceptance:**
  - A decision is recorded here: lore extends `world_flavor`, is injected beside it, or replaces its default — with the reason, and with `ISEKAI_WORLD_FLAVOR` still able to override whatever ships.
  - The invention prompt carries the Chorus's vocabulary and the writing rules from `docs/lore/0001-the-one-truth.md` as register guidance, and the prompt contains exactly one section describing the world, not two that disagree.
  - The flavor register is settled one way: existing recorded flavors are present-tense aphorisms while the shipped lent rites are Chorus-voiced anecdotes, and the ticket picks which one invented skills use.
  - The prompt edit re-keys every recorded capture, since a capture is keyed by prompt hash (D-LLM); the ticket states how the by-motif fallback in `invention/client.py` absorbs that, and CI still passes with no test reaching a model.
  - `oracle/isekai_oracle/tests/fixtures/invention/prompt_snapshot.txt` is updated and the snapshot test pins the new prompt.
  - No validation path gains a lore check: a name or flavor that ignores the register still passes, and only Effect-grammar and clamp violations reject (D-GEN, D-LORE).

### L2 — Floors and personas in the Chorus's voice

- **Epic:** V
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** L1
- **Context:** A floor document carries a room graph and a persona roster but nothing that makes floor seven sound like the same world as floor three. Lore 0001 says floors are named by the Chorus's account of what happened on them and that a persona speaks "I" while the Chorus speaks "we"; both are generation inputs the floor generator and persona backfill can take today.
- **Scope:** D-CHORUS, D-LORE, D-ROTE
- **Acceptance:**
  - Floor generation names a floor and its rooms from the provenance of what happened there, in the register L1 established.
  - Persona backfill produces first-person voice; nothing Chorus-voiced says "I" and no persona says "we" of the dead.
  - Both are snapshot-tested against recorded fixtures; the seeded generator remains deterministic for a given run seed (D-FLOOR).
  - Floor documents still validate against `contract/schema/floor.json` with no schema change, or the schema change is its own ticket.

### O1 — Scripted origin and a capture of the opening

- **Epic:** VI
- **Wave:** 0
- **Sprint:** 0
- **Depends on:** none
- **Context:** The loan can only be taken by a person clicking, so no bot, capture, or integration run ever exercises one and the opening has never been looked at as frames. `GameBootstrap` already parses the flags a scripted launch needs and `game/tools/play/play_main.gd` already suppresses the opening; a `--origin=<leaning>:<rite>` argument gives a scripted run a loan without a screen.
- **Scope:** D-LOAN, D-ASK, D-CARD
- **Acceptance:**
  - `--origin=<leaning-id>:<rite-id>` applies a loan to the local body at launch, is parsed by the pure `parse_launch_mode`, and is refused loudly when either half is unknown.
  - `--origin=` works alongside `--bot=` so `scripts/gameplay-test.sh` can run a descent that is actually carrying a borrowed rite.
  - A playtest capture of the opening cards and the loan screen lands in `docs/playtests/`, produced by the documented `--write-movie` command.
  - A gdUnit4 case asserts a scripted loan produces the same run state as the screen's two-step answer.

### O2 — A borrowed rite evolves into an earned one

- **Epic:** VI
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** none
- **Context:** A loan is authored to be outgrown, but nothing yet marks the moment it is. When a player's own play crosses the motif their borrowed rite triggers on, the skill the oracle invents should record the loan as a parent so the tree's first node is visibly the dead person's and its second is visibly the player's — which is the lore's whole claim about authorship, made checkable.
- **Scope:** D-LOAN, D-CHORUS
- **Acceptance:**
  - A skill invented from a motif the actor holds a lent rite for carries that rite's id in `lineage`.
  - The lent rite decays and goes dormant on the ordinary `fast` schedule; nothing special-cases it out of decay (D-DEATH).
  - The tree viewer renders a lent root distinguishably from an invented one.
  - Unit tests cover: crossing with a lent rite held, crossing without one, and a second crossing after the lent rite has gone dormant.

### O3 — Provenance for a lent skill

- **Epic:** VI
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** none
- **Context:** The shipped rites in `contract/origins/shipped.json` record their lender in `provenance.taught_by`, which C4 defines as the persona whose broken will taught a skill. A loan and a teaching are close in spirit and not the same claim, and a reader cannot currently tell them apart. Either the field's definition widens or a lent skill gets its own marker; both are additive and both need the fixture and both validators.
- **Scope:** D-LOAN, D-CHORUS
- **Acceptance:**
  - A decision is recorded in this RFC: widen `taught_by` or add an optional `provenance.lent_by`, with the reason.
  - `contract/schema/skill.json`, the oracle's Pydantic model, and `ContractLoader` agree, and a golden fixture covers the chosen shape.
  - `contract/origins/shipped.json` uses the chosen field and the game's origin suite asserts it.
  - The contract fixture matrix still agrees across both sides in CI.

### O4 — A joining peer and the run's loan

- **Epic:** VI
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** O1
- **Context:** This is in-run co-presence on one authority, which D-AUTH has supported since the first commit — not the shared world D-SCOPE excludes and RFC 0002 is reserved for; nothing here travels between runs. A player body needs a cold-start skill whether it is the listen host's body or a peer joining over `--connect=`. The authority therefore keeps a pending bit per body and presents the same shipped offer to each eligible joiner without giving a headless server an unanswered local modal.
- **Scope:** D-LOAN, D-ASK, D-AUTH
- **Acceptance:**
  - The decision is per-body and is recorded as D-BODY above.
  - The choice resolves on the authority and the client only renders it (D-AUTH), with the request/result RPC pair in `RunState`.
  - A two-peer gdUnit4 case covers a peer joining and answering its loan.
  - A headless server launched with `--server` reaches a state where its remote client can play after taking the loan.

### O5 — The leaning reaches the oracle

- **Epic:** VI
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** none
- **Context:** D-LOAN's stated reason for asking for a stat boost before a skill is that it hands the oracle one categorical signal — dodge, sneak, speed, strength, social, survival — for biasing what it invents early, while the player has few events to read. Today `origin_leaning` never leaves the game: it is in the run-state snapshot and nothing else, so the justification is a claim rather than a capability.
- **Scope:** D-LOAN, D-SPLIT, D-CREDIT
- **Acceptance:**
  - The chosen leaning reaches the oracle over the existing link rather than through a new endpoint, and is persisted with the actor.
  - Early invention is biased toward the leaning's dimension in a way a unit test can pin at a stated strength, and the bias decays as real events accumulate so it cannot outweigh what the player actually did (D-CREDIT).
  - A run with no loan behaves exactly as it does today; the bias is absent rather than defaulted.
  - No test reaches a model (D-LLM).

## References

- `docs/lore/0001-the-one-truth.md` — the cosmology, the vocabulary, the writing rules, and the line-by-line reading of the opening.
- `contract/origins/shipped.json` — the shipped offer: six leanings and six borrowed rites, each a whole Skill document.
- `contract/fixtures/skill/valid/05_lent.json` — one lent rite in the golden fixtures, so the authored shape is judged by both validators in the CI drift matrix.
- `game/ui/intro_sequence.gd` — the two cards, as a testable state machine with a pure stage curve.
- `game/ui/origin_screen.gd` — the loan, as one decision in two halves.
- `game/run/run_state.gd:choose_origin` — where the loan is applied: an ordinary upgrade level plus an ordinary grant.
- `game/actors/player_actor.gd:is_targetable` — why nothing may attack a body whose run has not begun.
- `game/net/game_bootstrap.gd:origin_armed` — which launches are asked at all (D-ASK).
- `oracle/isekai_oracle/invention/prompt.py` — L1's target.

## Issues

Issues: none — built before buildout (#148)
