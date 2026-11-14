# RFC 0017 — The one door

**Status:** filed — milestone [v0.14.0](https://github.com/mattwwarren/isekai/milestone/15) filed, issues #1055–#1069, with #931, #918 and #722 pulled in

## Summary

A body acquires skills through four routes today, and only one of them is in
front of the player. A motif crossing invents a skill in the middle of a fight,
a skill used enough evolves on its own, the bravest teaches a rite, and the
level-up offer adds a skill on most levels. On the night of 2026-11-13 one
player's run produced seventeen grants across those routes, besides the offer
picks. The operator's verdict: "getting a custom skill every level-up is way
too aggressive".

This RFC gives new skills **one door**, the skill offer, presented after
combat. Assessment stays passive: a crossing still counts, but it banks a
candidate for the next offer instead of granting one. A held skill still grows
and evolves in the middle of a fight. Evolutions and fusions are generated
into the offer as ready-made candidates, so a pick never waits on a model call.
A separate **skill XP** track, filled by newly assessed patterns and not by
repetition, decides when the next offer opens. It is tuned so floors 1 to 10
offer near floor 5 and floor 10. A **held cap** limits how many skills a body
holds, and as a body approaches it the offer leans toward evolving and fusing
what it has.

Level-ups stop being the skill faucet. Each level-up gives **attribute points**
the player places on top of the use-derived attributes, in a layer of its own,
shaped so an oracle-proposed placement can replace the manual one later.

## Motivation

From the operator's 2026-11-13 playtest (turn-based, live oracle):

- "we need to separate skills from attributes. getting a custom skill every level-up is way too aggressive. by letting the player tune more base level stats, we can pull more inspiration from how the character is played, over time-slice actions."
- "skill fusion and evolution should be included in the set of skills returned by the oracle ... this should mean the player maybe has 2 skills (1, if fused) at level 10".
- The grants of that session, by the route that generated them (oracle log, model-call kind per job): 7 from motif crossings (`invention`), 9 evolutions (mostly the passive "…, Deepened" route, plus the operator's evolve and fuse picks), 1 taught, and 10 offer picks besides.
- The fuse pick fell back to canned. The child is generated only after the pick, the game's 20 s grant wait (`game/run/run_level_up.gd:78`) is shorter than that model call, and the game sends no poll that would drain the grant while it waits (#1037).
- Before any level-up offer, a body already holds the loan (D-LOAN) and, from floor 5, the bravest's rite (D-BRAVEST). A cadence that ignores those two overshoots the target.

The operator's answers in the design dialogue are recorded under Resolved
decisions. The ones that change standing decisions are D-ONEDOOR, D-PLACED and
D-HELDCAP.

## Design

### Epic I — One door

A new skill reaches a body only through the skill offer, presented after a
combat ends, never mid-fight. A motif crossing (`link_service.ingest_events`)
no longer enqueues an invention grant. It banks the crossing as a candidate for
the body's next offer, with its motif, its score and the floor it crossed on.
Play on a boss or miniboss floor is assessed as everywhere else, but nothing it
crosses is banked. Those floors test a build, and a test that teaches can be
farmed. The reward offer that follows them draws on what was banked before.

A held skill keeps growing in combat. Proficiency credit (D-CREDIT) and the
passive evolution at `EVOLUTION_THRESHOLD` are unchanged and still land
mid-fight: "skill level-ups during battle is rewarding and can turn the tide of
a fight".

The offer is built from the bank. Its candidates are new skills generated from
banked motifs, and evolutions and fusions generated from held skills that have
met their gate (`EVOLVE_USAGE_GATE`, `FUSE_PAIR_COUNT`). Each candidate is
generated, validated and balance-checked before the menu shows it. A fusion
candidate deletes nothing until it is picked. The bare `evolve` and `fuse`
entries of RFC 0015 B6, which opened a second model request after the pick,
are retired. The bravest's rite rides the next offer after the bravest is
bested, as a guaranteed card, instead of being granted on the spot.

### Epic II — Skill XP and the held cap

When the next offer opens is decided by a skill XP track of its own, separate
from the player's level. Skill XP fills from newly banked patterns: a motif
the body has not banked before, or a stronger crossing of one it has. It does
not fill from repetition, so grinding one strike on respawned hostiles earns
little. An offer opens when skill XP reaches the next threshold. The track is
tuned so floors 1 to 10 open an offer near floor 5 (after the miniboss) and near
floor 10 (after the boss). Past floor 10, both the skill XP earned and the
skill XP required inflate on a curve, and a seeded jitter on each threshold
widens with depth. What makes depth harder there is the world's rotation, not a
curve of this RFC's own (#1053).

A body holds at most `held_cap` skills, a curve on the deepest floor the run
has reached. It starts at 3, so a body holds at most 3 at floor 10 (the loan
and two offer picks), and 2 if it fused. The offer leans toward upgrades as a
body approaches the cap. When an evolution or fusion is available, the offer
shows one. If the player passes on it, the next offer shows a different one
when others exist. The share of upgrade cards rises with `held / held_cap`, and
at the cap every card is an evolution or a fusion. Nothing is ever fused or
evolved without the player's pick. The word "slot" stays D-KEEP's.

### Epic III — Placed attributes

A player level-up gives attribute points. The player places them on a stat
screen, reachable outside combat from the HUD, desktop and touch. Placed
points live in a layer of their own, beside the use-derived attributes
(D-ATTR). The oracle sums the two on the neutral scale
(`vitals.attribute_on_neutral_scale`), and each attribute's placed points are
capped (tuning), which closes the dump-stat build. Placed points decay at death
the way use-derived attributes do (D-DEATH, half the skill rate).

The layer is shaped for a later change the operator named: "long-term B feels
like the right LLM-inspired option". There, the oracle proposes three placements
weighted by how the body played, and the player picks one. That later version
writes the same layer, so this RFC's store and screen do not change when it
lands.

## Phasing

| Wave | Track A (oracle) | Track B (game) |
|------|------------------|----------------|
| 0 (seams) | S1 — offer candidates can be upgrades · S2 — the three curves · S3 — placed attributes on the link | — |
| 1 | A1 — crossings bank · A2 — skill XP · A3 — the placed layer | — |
| 2 | A4 — the offer from the bank · A5 — the rite rides the offer | B1 — the post-combat skill offer · B2 — the stat screen |
| 3 | E1 — playtest the one door | C1 — ARCHITECTURE.md |

B1 starts after #1037 has merged, because both edit `game/run/run_level_up.gd`'s
grant wait. RFC 0016's B1 to B3 touch the battle panel and firing, not the
level-up, so they run beside this RFC.

## Resolved decisions

- **D-ONEDOOR — New skills come through one door.** A new skill reaches a body only through the skill offer, presented after a combat ends. A motif crossing banks a candidate for the next offer and grants nothing. Proficiency credit and the passive evolution at `EVOLUTION_THRESHOLD` still land mid-fight. Teaching is unchanged in what it teaches, but the bravest's rite rides the next offer as a guaranteed card (D-RITECARD). D-SCHEMA's list of request kinds keeps invention, evolution, teaching and the offer, and the invention kind is reached only from the offer.
- **D-TESTFLOOR — A test floor is assessed, never banked.** On a boss floor and a miniboss floor (D-CADENCE) the body's play is assessed and credited as everywhere else, but no crossing there is banked for an offer. The reward offer after the fight draws on what was banked before it.
- **D-OFFERGEN — Upgrades are generated into the offer.** An offer's candidates may be new skills, evolutions of a held skill that met `EVOLVE_USAGE_GATE`, or fusions of a held pair that met `FUSE_PAIR_COUNT`. Each is generated, validated and balance-checked before the menu shows it. A fusion candidate deletes nothing until it is picked, and the pick retires both parents in the grant's transaction. RFC 0015's proposals D-EVOLVEPICK and D-FUSE are reworded: the bare `evolve` and `fuse` entries and their post-pick model request are retired.
- **D-SKILLXP — A skill XP track decides when an offer opens.** Skill XP is separate from the player's level. It fills from newly banked patterns (a motif not banked before, or a stronger crossing of one that was) and not from repetition. An offer opens when it reaches the next threshold, `skill_xp_required(n)`. Floors 1 to 10 are tuned to open an offer near floor 5 and near floor 10. Past floor 10, earned and required skill XP both inflate, and a seeded jitter on the threshold widens with depth (starting values, tuning). The curve has golden vectors in `contract/fixtures/skill_xp/`.
- **D-HELDCAP — What a body holds is capped, and the offer leans to upgrades as it fills.** `held_cap(deepest_floor)` starts at 3 through floor 10 and grows past it (starting values, tuning), with golden vectors in `contract/fixtures/held_cap/`. When an upgrade is available the offer shows at least one. A passed-on upgrade is replaced by a different one in the next offer when others exist. The share of upgrade cards rises with `held / held_cap`, and at the cap every card is an upgrade. Nothing is evolved or fused without the player's pick. D-KEEP's "nothing caps what a body holds" (as RFC 0016 rewords it) becomes "D-HELDCAP caps what a body holds; D-ARMED caps what fires". The word "slot" stays D-KEEP's.
- **D-RITECARD — The bravest's rite rides the next offer.** Besting the bravest (D-BRAVEST) banks its rite as a guaranteed card of the body's next offer, instead of granting it on the spot. The rite is still invented in the bravest's name or the Chorus's (D-BRAVEST unchanged otherwise), and it still counts toward D-HELDCAP when picked.
- **D-PLACED — Level-ups give attribute points the player places.** A player level-up gives attribute points, placed on a stat screen outside combat. Placed points are a layer beside the use-derived attributes; the oracle sums the two on the neutral scale, caps each attribute's placed points (tuning), and decays placed points at death at the use-derived rate. D-ATTR's "absolute and derived from use" becomes "derived from use, plus points the player places". D-VITALS' "There is no stat screen; the bars are the display" is reworded to admit the stat screen. A later oracle-proposed placement writes the same layer.

## Tickets

### S1 — Contract: an offer candidate can be an evolution or a fusion

- **Epic:** I
- **Wave:** 0
- **Sprint:** 1
- **Depends on:** none
- **Context:** The `offer` frame (`contract/schema/link_message.json:334-364`) carries `candidates` plus bare `evolve` and `fuse` entries (RFC 0015 S4); add an optional `upgrade` object on a candidate naming `kind` (`evolve` or `fuse`) and the parent ids it retires on pick, retire the bare `evolve`/`fuse` entries and the `evolve_id`/`fuse_ids` pick fields behind the `offer_entries` capability, keep `exhausted` meaning no candidate, and record the reader-first deploy order in `contract/README.md`.
- **Scope:** D-OFFERGEN
- **Acceptance:**
  - Both sides validate an offer whose candidates include an evolution and a fusion, and refuse an `upgrade` with an unknown kind or the wrong parent count.
  - The contract round-trip job passes on new golden fixtures under `contract/fixtures/`.
  - `contract/README.md` states the deploy order and what an older game build does with an `upgrade` candidate.

### S2 — Contract: the skill XP, held cap and upgrade share curves

- **Epic:** II
- **Wave:** 0
- **Sprint:** 1
- **Depends on:** none
- **Context:** Add `contract/fixtures/skill_xp/`, `contract/fixtures/held_cap/` and `contract/fixtures/upgrade_share/` vector files, and one pure function per curve on each side (`game/run/` and `oracle/isekai_oracle/domain/`), each held to its vectors by a test, the same pattern as `contract/fixtures/pool_on_defeat/` and RFC 0016's `armed_cap`; `skill_xp_required` takes the offer ordinal and the deepest floor and is tuned so a typical run opens offers near floors 5 and 10, `held_cap` takes the deepest floor and is 3 through floor 10, and `upgrade_share` takes held and cap and is 1.0 at the cap.
- **Scope:** D-SKILLXP, D-HELDCAP
- **Acceptance:**
  - Both runtimes read the three vector files in CI and fail on any row they disagree with.
  - `held_cap` is 3 for every floor from 0 to 10, and `upgrade_share(held_cap, held_cap)` is 1.0.
  - The threshold jitter is a pure function of seed and ordinal, with vectors for two seeds.

### S3 — Contract: placed attributes on the link

- **Epic:** III
- **Wave:** 0
- **Sprint:** 1
- **Depends on:** none
- **Context:** Add a game-to-oracle frame that places a body's attribute points (body, attribute, points, its level-up ordinal) and a `placed` object beside `attributes` in the refresh frame's vitals delivery (D-VITALS, D-ATTR), with the per-attribute placed ceiling as a contract constant and fixtures; reader-first like every other new field, recorded in `contract/README.md`.
- **Scope:** D-PLACED
- **Acceptance:**
  - Both sides validate the placement frame and the refresh's `placed` object, and refuse a placement over the ceiling or to an unknown attribute.
  - The contract round-trip job passes on the new fixtures.

### A1 — Oracle: a crossing banks a candidate and grants nothing

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** none
- **Context:** `link_service.ingest_events` enqueues an invention grant on a crossing (`oracle/isekai_oracle/services/link_service.py:958`); bank the crossing instead (actor, motif, score, floor, rotation) in a new table with a migration, skip the bank on a boss or miniboss floor (`curves.is_boss_floor`, `is_miniboss_floor`), leave proficiency credit and the passive evolution at `EVOLUTION_THRESHOLD` (`services/skill_service.py:315`) unchanged, and keep `_partition_held_crossings` (`link_service.py:1004`) and the dominant-motif skip applying to what is banked.
- **Scope:** D-ONEDOOR, D-TESTFLOOR
- **Acceptance:**
  - A crossing on an ordinary floor writes one bank row and no `invention_job`; the same crossing on floor 5 or floor 10 writes neither.
  - A held skill still evolves passively when it crosses `EVOLUTION_THRESHOLD`.
  - A migration adds the table, with one alembic head and a formatted migration file.

### A2 — Oracle: skill XP fills from new patterns

- **Epic:** II
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S2, A1
- **Context:** Accrue skill XP per body when A1 banks a motif the body has not banked before or a stronger crossing of one it has, never for a repeat, persist it with the body's run, and report `skill_xp` and the next threshold on the refresh frame so the game knows when an offer is due; the threshold is `skill_xp_required` from S2 at the body's offer ordinal and deepest floor.
- **Scope:** D-SKILLXP
- **Acceptance:**
  - A repeat crossing of a banked motif at an equal or lower score adds no skill XP.
  - A recorded fixed-seed run reaches its first threshold near floor 5 and its second near floor 10, reported by test, not asserted as tuning.
  - Skill XP is run-owned and resets with the run.

### A3 — Oracle: the placed attribute layer

- **Epic:** III
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S3
- **Context:** Store placed points per body in their own table (a migration), apply the S3 placement frame under the ceiling and the body's unspent points, sum placed and use-derived attributes on the neutral scale (`domain/vitals.py:275`, `attribute_on_neutral_scale`) wherever attributes are delivered or simulated, and decay placed points at death at the use-derived rate (D-DEATH).
- **Scope:** D-PLACED
- **Acceptance:**
  - A placement over the ceiling or past the unspent points is refused with a logged reason and changes nothing.
  - The refresh frame's `attributes` reflect placed plus use-derived, and `placed` reports the layer alone.
  - A death decays placed points at the same rate as use-derived ones, pinned by a test.

### A4 — Oracle: the offer is built from the bank, upgrades included

- **Epic:** I
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** S1, S2, A1
- **Context:** `offer_service._select_candidates` (`services/offer_service.py:851`) picks from the motif tracker and `_collect` (`:613`) lists bare evolve and fuse ids (`:743`); build candidates from the bank instead, generate evolution and fusion candidates for held skills past `EVOLVE_USAGE_GATE` and pairs past `FUSE_PAIR_COUNT` (`domain/skill_progress.py:69-70`) as ordinary offer jobs, choose the upgrade share from `upgrade_share(held, held_cap)` with at least one upgrade when one exists, rotate a passed-on upgrade out for another when others exist, and delete fusion parents only in the grant of a picked fusion; offers already miss their deadline (#918), so prefetch the offer when skill XP nears its threshold.
- **Scope:** D-OFFERGEN, D-HELDCAP
- **Acceptance:**
  - An offer for a body with a ready evolution carries a generated evolution candidate, and picking it grants the child with no further model call.
  - An unpicked fusion candidate deletes neither parent.
  - At `held == held_cap` every candidate is an upgrade, and below the cap the share follows `upgrade_share`, pinned by tests.
  - An upgrade passed on in one offer is replaced by a different available one in the next.

### A5 — Oracle: the bravest's rite rides the next offer

- **Epic:** I
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** A1, A4
- **Context:** `teaching_service._enqueue_bravest_teaching` (`services/teaching_service.py:181`) grants the rite when the bravest is bested; generate it the same way but bank it as a guaranteed card of the body's next offer instead of granting it, keep the once-per-body bravest claim (`_claim_bested`, `:220`) and the Chorus path (`maybe_enqueue_chorus_reward`, `:132`), and count a picked rite toward the held cap.
- **Scope:** D-RITECARD, D-HELDCAP
- **Acceptance:**
  - Besting the bravest grants nothing on the spot, and the body's next offer carries the rite.
  - A body bested twice is claimed once, as today.

### B1 — Game: the skill offer comes after combat, and a level-up gives attribute points

- **Epic:** I
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** S1, S2, S3
- **Context:** Start after #1037 merges (same file); `RunState.add_experience` emits `level_up_ready` (`game/run/run_state.gd:205-214`) and `run_level_up.gd` opens a skill menu on it (`:850`); split them so a level-up grants attribute points and a skill offer opens when the refresh's `skill_xp` reaches its threshold, presented when the current combat ends and never mid-fight, render `upgrade` candidates with what they evolve or fuse, and keep the canned upgrades (`game/run/run_upgrades.gd:23`) only as the skill offer's offline fallback; `run_level_up.gd` is large, so the new presentation lives in new files.
- **Scope:** D-ONEDOOR, D-OFFERGEN, D-PLACED
- **Acceptance:**
  - A level-up in a fight grants attribute points and opens no skill menu.
  - A skill offer that becomes due mid-fight is presented when the fight ends.
  - An evolution or fusion candidate shows its parents, and picking it grants with no grant wait beyond the round trip.

### B2 — Game: the stat screen

- **Epic:** III
- **Wave:** 2
- **Sprint:** 2
- **Depends on:** S3, B1
- **Context:** A stat screen reachable outside combat from the HUD on desktop and touch shows each attribute's use-derived and placed parts and the unspent points, and sends the S3 placement frame; the touch controls sit near gdlint's line cap (`game/ui/touch_controls.gd`), so the touch entry goes in a new file, and the screen is designed alongside the vitals HUD design (#1042).
- **Scope:** D-PLACED
- **Acceptance:**
  - The screen opens only outside combat, on keyboard and touch, and shows use-derived, placed and unspent points per attribute.
  - Placing a point sends one placement frame and the screen reflects the refresh that answers it.

### E1 — Docs: playtest the one door

- **Epic:** none
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** A1, A2, A3, A4, A5, B1, B2
- **Context:** File a dated report under `docs/playtests/` from an operator run and fixed-seed bot runs, reporting per floor the skills held, offers opened, upgrade share taken, skill XP at each offer and placed attributes, with a keep or change recommendation per starting value (`skill_xp_required`, `held_cap`, `upgrade_share`, the placed ceiling); the report decides nothing.
- **Scope:** D-SKILLXP, D-HELDCAP, D-PLACED
- **Acceptance:**
  - The report states skills held at floors 5 and 10 against the target of at most 3, 2 if fused.
  - Each starting value gets a keep or change recommendation with its evidence.

### C1 — Docs: carry these decisions into ARCHITECTURE.md

- **Epic:** none
- **Wave:** 3
- **Sprint:** 3
- **Depends on:** E1
- **Context:** The operator's pull request: add D-ONEDOOR, D-TESTFLOOR, D-OFFERGEN, D-SKILLXP, D-HELDCAP, D-RITECARD and D-PLACED, and reword D-ATTR, D-VITALS, D-KEEP, D-BRAVEST, D-SCHEMA and D-ALIVE as the decisions above state, after RFC 0015's C1 (#990) and RFC 0016's C1 (#1031), which carry the D-EVOLVEPICK, D-FUSE and D-ARMED wording this RFC rewords.
- **Scope:** D-ONEDOOR, D-TESTFLOOR, D-OFFERGEN, D-SKILLXP, D-HELDCAP, D-RITECARD, D-PLACED
- **Acceptance:**
  - Each decision above appears in ARCHITECTURE.md, and each reworded entry cites this RFC.
  - The operator merges it.

## References

- `oracle/isekai_oracle/services/link_service.py:958` — `ingest_events` enqueues an invention grant on a crossing; A1 banks it instead.
- `oracle/isekai_oracle/services/link_service.py:1004` — `_partition_held_crossings`, the held-motif and dominant-skip filter that keeps applying to banked crossings.
- `oracle/isekai_oracle/services/skill_service.py:315` — the passive evolution at `EVOLUTION_THRESHOLD`, which stays.
- `oracle/isekai_oracle/domain/skill_progress.py:69-71` — `EVOLVE_USAGE_GATE` (25.0), `FUSE_PAIR_COUNT` (5), `EVOLUTION_THRESHOLD` (75.0).
- `oracle/isekai_oracle/services/offer_service.py:169` — `request_offer`, which carries the body's `level`.
- `oracle/isekai_oracle/services/offer_service.py:613` — `_collect`, the offer's collection loop.
- `oracle/isekai_oracle/services/offer_service.py:743` — the bare `OfferEntries(evolve, fuse)` this RFC retires.
- `oracle/isekai_oracle/services/offer_service.py:851` — `_select_candidates`, today's candidate choice.
- `oracle/isekai_oracle/services/teaching_service.py:181` — `_enqueue_bravest_teaching`, the rite's grant path.
- `oracle/isekai_oracle/services/teaching_service.py:220` — `_claim_bested`, the once-per-body claim.
- `oracle/isekai_oracle/domain/vitals.py:275` — `attribute_on_neutral_scale`, where placed and use-derived attributes are summed.
- `contract/schema/link_message.json:334-364` — the offer frame's `candidates`, `evolve` and `fuse`.
- `game/run/run_state.gd:205-214` — `add_experience` and `level_up_ready`.
- `game/run/run_level_up.gd:78` — `GRANT_TIMEOUT_MS`, the post-pick wait D-OFFERGEN removes the need for.
- `game/run/run_level_up.gd:850` — `_on_level_up_ready`, which opens the skill menu today.
- `game/run/run_upgrades.gd:23` — `UPGRADE_DEFS`, the canned upgrades kept as the offline fallback.
- `ARCHITECTURE.md:210` (D-SCHEMA), `:664` (D-ALIVE), `:810` (D-KEEP), `:934` (D-BRAVEST), `:1010` (D-VITALS), `:1131` (D-ATTR) — the entries this RFC rewords.

## Handoff Brief

**Authored:** 2026-11-14 at 5d4b8fbb
**Exit:** 1 sprint block

### Decisions

- **D-ONEDOOR, D-TESTFLOOR, D-OFFERGEN, D-SKILLXP, D-HELDCAP, D-RITECARD, D-PLACED** — as stated under Resolved decisions. Rationale: the operator's answers to questions 1 to 4 of the 2026-11-13 dialogue, recorded below. Reverses at: ticket hardening, if the code contradicts one.
- Q1: new skills come through one door, the post-combat offer; assessment stays passive; held skills still grow and evolve mid-fight; boss and miniboss floors are assessed and not banked; the passive learning loop belongs to world rotation (#1053).
- Q2: placed attribute points now ("A is probably the right option for right now"), the oracle-proposed placement later ("long-term B feels like the right LLM-inspired option").
- Q3: for floors 1 to 10 an offer near floor 5 and near floor 10, with the bravest's rite on the floor-5 offer.
- Q4: past floor 10 both earned and required skill XP inflate, with widening jitter; the "wicked" growth is the world's, through rotation that expands the world rather than only deepening it (#1053).
- The upgrade rule: "offer 1 when available and vary if not chosen but other options exist. Increase as maximum skill slots approach".

### Rejected approaches

- **Keep the passive grant routes and only slow them** — cadence spread over three knobs, and skills still arrive mid-fight without a choice, the "aggressive" feel the operator named.
- **Passive grants only, level-ups pure attributes** — the least control over the count, and fusion has no menu to live on.
- **Fully chosen attributes** — reverses D-ATTR and stops reading how the body plays for stats.
- **An offer every 10 levels with the rite granted directly** — floors 0 to 9 played on the loan alone.
- **Forced evolution or fusion without a pick** — destroys a skill the player likes; replaced by the graded upgrade share.

### Evidence

- See References. Grant counts by route come from the 2026-11-13 oracle log, by model-call kind per job id.

### Do not re-adjudicate

- **Cut from scope:** the world-expansion design and the passive learning loop (#1053); cleansed floors (#1048); the vitals HUD itself (#1042); the oracle-proposed attribute placement.
- **Deferred:** the starting values of `skill_xp_required`, `held_cap`, `upgrade_share` and the placed ceiling → E1's report, the operator sets them.
- **Exit choice:** Exit 1, because seven new decisions and six reworded standing entries need RFC provenance for the operator's ARCHITECTURE.md pull request.

### Orchestrator brief

- **Drives:** `/sprint-buildout` on this RFC, then dispatch by wave. S1 to S3 and A1 can start at once; A2 waits on S2 and A1; A4 waits on S1, S2 and A1; B1 waits on #1037 as well.
- **Gates:** sprint-buildout's Approve/Abort; the operator merges every PR, this RFC included; E1 needs the operator at the machine; C1 is the operator's ARCHITECTURE.md pull request and follows #990 and #1031.
- **Terminal state:** the tickets merged, E1's report filed, C1 merged by the operator.

## Issues

Issues: milestone [v0.14.0 — The one door](https://github.com/mattwwarren/isekai/milestone/15)

- Epics: I #1055, II #1056, III #1057
- Sprint 1: S1 #1058, S2 #1059, S3 #1060, A1 #1061, A2 #1062, A3 #1063
- Sprint 2: A4 #1064, A5 #1065, B1 #1066, B2 #1067
- Sprint 3: E1 #1068, C1 #1069
- Pulled in: #931 (with A1), #918 (gates A4 and B1), #722 (with Epic III)
