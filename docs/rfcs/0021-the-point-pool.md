# RFC 0021 — The point pool

**Status:** shipped — [v0.18.0](https://github.com/mattwwarren/isekai/milestone/19), issues #1277–#1292 (+#1274 and the follow-ups #1299, #1300, #1306, #1314, #1320, #1322, #1330); C1 #1292; open remainder: #611 (hostiles seen overlapping and vibrating, cause unconfirmed; moved out of the milestone on 2026-12-31)

## Summary

Ordinary hostiles are uniform today. A floor picks one HP, one strike power and
one head-count from its depth, and every chamber gets the same pack with a
different archetype. This RFC gives each floor a pool of points instead. The
floor spends the pool on encounters, groups that fight together, and each body
in an encounter spends its own points on what it is good at.

A body has a rank. A grunt is worth 1 point and falls to one clean strike. A
heavy is worth 2 and takes two. A rare is worth 3, takes five, and exaggerates
what its archetype already does. A unique is a rare with a name. The rank's
points also decide how hard the body presses in a clash and what beating it pays
back, so difficulty, danger and reward move together.

Depth makes a floor harder through more points, larger encounters and the
strike and attribute growth that already ship. It no longer turns ordinary
hostiles into long bars.

## Motivation

- **Every fight on a floor is the same fight.** `generate_roster`
  (`oracle/isekai_oracle/floors/roster.py:62`) makes one spawn entry per chamber
  with the floor's one `hp_max`, `strike_power` and `count`. Only the archetype
  and the stat block that follows from it vary.
- **The upper rungs of the clash cannot be reached.** The clash playtest
  (`docs/playtests/2026-12-22-1224-clash-pace.md`) saw 74 turned, 11 stumble, 0
  chip and 0 backlash in 85 counters on floors zero to four. With three equal
  bodies a room, pressure stops at 1.5 and chip starts at 2.0.
- **More HP would not fix that.** `Clash._press_of` (`game/combat/clash.gd:292`)
  gives weight 5 to the boss and 1 to every other body. A 180 HP bravest presses
  like a husk.
- **Rewards are per body.** On floors zero to four any kill heals to full, so a
  large hostile with four grunts beside it would come with four full heals. XP
  already met this problem and answers it with a fixed division by three
  (`game/run/run_state.gd:263`), which only holds while every room has three.
- **Ordinary HP outgrows the player's strike.** At a plain strike of 12, today's
  curve takes four strikes on floor five and eight or nine on floor nine. The
  operator's direction is that heavier hitters stay swattable.
- **The idea is already half recorded.** RFC 0005 proposed D-POOL, a floor
  budget, and was never filed. #240 waits on it. This RFC takes up the idea and
  changes its currency.

## Design

### Epic I — A floor spends points

A floor has a point budget that grows with depth. The generator draws a bias for
the floor, toward grunts, heavies or a rare, then fills encounters from the
budget, each drawing its own mix tilted by that bias. At least one encounter on
every floor that has ordinary hostiles can press a neutral player hard enough
for the chip rung.

An encounter is a group with an id. The room it stands in is only where it is
placed, so replacing the room map changes placement and nothing else in this
design.

### Epic II — A body spends points

A body's rank gives it 1, 2 or 3 points, and it spends each on might, speed,
guard or one big blow. A fast grunt has spent its only point and hits at base
strength. A big blow is one strong strike a fight, with its own tell, after which
the body stumbles. A stumbling body cannot react, so answering the blow well
earns a free hit.

The parts of an advantage triangle exist already: a high `dex` striker draws
fewer counters, a high `con` body blunts a weak hitter, and a high `str` striker
punishes a low `con`. Builds expose these. No advantage table is added until a
playtest shows the existing pairs are not enough.

### Epic III — Pressure and pay follow points

A body presses in a clash by its points, and pays back heal, pool refund and XP
by its points. The same body is worth the same wherever it stands. The operator's
direction is that a kill gently rewards a finish and is not the source of
healing; the per-point heal is one number that can be lowered alone.

### Epic IV — Measure before tuning

The full-run bot reports what a fight costs and what it gives back, and gains a
policy that dodges and blocks, because a bot that only strikes cannot show the
cost of acting. The strike a player is expected to have on each floor is
measured, since every rank's HP rests on it.

## Phasing

| Wave | Track A (oracle, contract, docs) | Track B (game) |
|------|----------------------------------|----------------|
| 0 (seams) | S1 — the spawn fields | T1 — what a fight costs |
| 1 | A1 — the pool and the encounters | B1 — rank, pressure and pay · T2 — the expected strike |
| 2 | A2 — world moves on the pool | B2 — the big blow · T3 — encounters in the report |
| 3 | — | B3 — the offline mirror · B4 — ranks on screen |
| 4 | E1 — playtest the pool | — |
| 5 | C1 — ARCHITECTURE.md | — |

Sprint 1 is waves 0 to 2. Sprint 2 is waves 3 to 5. Nothing here is dispatched
before RFC 0020's C1 (#1228) merges: B1 edits `game/combat/clash.gd`, which
RFC 0020's B5 (#1227) also edits, and this RFC's C1 rewords the D-FODDER entry
that #1228 rewords first.

## Resolved decisions

These are proposals until an `ARCHITECTURE.md` pull request merges (C1). Each is
reversible at ticket hardening if the code contradicts it. Every number is a
starting value and tuning, not contract.

C1 (#1292) carries D-FLOORPOINTS through D-POINTLATER into `ARCHITECTURE.md` as
shipped. `ARCHITECTURE.md` records the shipped balance numbers, and they remain
tuning, not contract. Where a shipped value differs from the text below,
`ARCHITECTURE.md` says what shipped: a rare or unique falls to 3 clean strikes,
not 5, and reacts at 2 and 1 times its row, not 4 and 2 (#1320), and a newly
generated floor holds at most `floor + 2` heavies, rares and uniques, at most
`1 + floor // 2` of them rare or unique (#1330). The text below is the design as
approved.

- **D-FLOORPOINTS — A floor spends a pool of points on its ordinary hostiles.** The pool grows with depth (starting `20 + 2 * floor`, near today's 21 bodies on a generated floor zero) and is spent on encounters until it is empty or placement runs out; what cannot be placed is dropped and logged, never squeezed in. The floor document states the points it placed as `point_total`. A boss floor has no pool, and a bravest is outside it. A bravest's room is taken out of placement before the pool is spent, so no point is lost to it. This rewords D-CADENCE's "every other chamber keeps its spawn": a chamber may now stand empty. D-BRAVEST is unchanged. This takes up RFC 0005's D-POOL and replaces it. The pool is not in the player's attribute points: one of those moves strike damage by about 2%, too little to define a body.
- **D-ENCOUNTER — An encounter is a group with an id, and a room is only where it stands.** Each encounter draws one of three mixes: grunts, heavies with or without grunts, or one rare with one to four grunts. A floor draws one bias that makes one mix likelier; every mix stays possible. An encounter holds at most 4 points on floors zero and one, 6 on floors two to four, and 7 deeper. Every floor with a pool has one encounter of at least 4 points, holding a heavy or a rare, whose summed pressure against a neutral `con` reaches the chip threshold; if attribute draws leave it short, its largest body's `str` is raised by the least that suffices, with no further draw. All draws use keyed streams of their own (D-FLOOR). Membership is authoring and measurement: it changes no aggro, turn or resolution rule (D-GROUP and D-TURN unchanged).
- **D-RANK — A rank is a number of clean strikes at any depth.** Grunt is 1 point and falls to 1 clean strike, heavy 2 and 2, rare 3 and 5, unique the same as rare. `hp_max` is five sixths of the strikes times the expected strike for that floor, rounded down: 10, 20 and 50 at an expected strike of 12. The margin keeps an archetype's lean and the attribute jitter from adding a strike. The expected strike is what a player on that floor is measured to deal to a body whose `con` equals the floor's attribute base (T2), and is 12 on every floor until then. A player who deals less than it will see grunts survive. `strike_power`, telegraph tier and the attribute base keep today's depth curves. This rewords D-FODDER: an ordinary hostile no longer grows to the player's 100 HP near floor ten, and a room no longer holds three.
- **D-SPEND — A body's points buy what it is good at.** Each point buys one of four things: `might` (`str` +8 and `strike_power` +3), `speed` (+0.5 to a speed of 1.0, at most twice), `guard` (`con` +8) or `big_blow` (D-BIGBLOW, at most once). A grunt's `con` never exceeds the floor's base by more than 8 in total, or the one-strike promise breaks. The generator resolves them: it writes the raised `attributes`, `strike_power` and `speed` on the spawn, starting from a neutral block when the body has none. The game applies those values as written and reads `spends` only to arm the big blow and to name the build, so nothing is applied twice. Speed reaches the clock through D-SPEED's existing field and is no longer 1.0 for everything; D-CLOCK, D-PACE and D-GROUP are unchanged, and D-TEMPO stays unbuilt.
- **D-RARE — A rare exaggerates its archetype's lean.** A rare's reaction rates are its archetype's with the leading reaction times 4 and the others times 2 (starting values). Every row stays at or below 0.5 in total, as `Clash.BASE_RATES` requires. Observe already names the lean, so reading a rare pays off. A unique is a rarer draw of the same body with a name from the shared pool. Neither teaches a skill or pays anything beyond its points.
- **D-BIGBLOW — One strong strike a fight, then a stumble.** A body that bought it strikes once per fight at double power, on its second prepared strike of that fight, with a tell distinct from its ordinary one. It stumbles afterward whether the blow landed or not, by the stumble that already exists and in place of a parry's stagger, so a parried blow costs a fast body no more than one action, and a stumbling body does not react. It is a fixed variant of `strike`, not a verb and not a skill, so D-VERBS, D-GEN and the rule on which bodies may hold skills are unchanged. Dodge, block and parry answer it as they answer any strike (D-TURN).
- **D-POINTPRESS — A body presses by its points.** D-PRESSURE's weight becomes the rank's points: 1, 2 or 3. A boss keeps 5, and a body with no rank keeps 1. The ladder's thresholds do not move, so at equal attributes 3 points in reach stumble a striker, 4 chip and 6 bring a backlash.
- **D-POINTPAY — A defeat pays by points.** One point pays a third of the floor's `heal_on_kill`, of its `pool_on_defeat` shares and of its defeat XP, so a rare pays a whole one. The three thirds are separate constants. This replaces the fixed division by `FODDER_HOSTILES_PER_ROOM` for ranked bodies and rewords D-HEAL and D-DEFEATPAY. A boss, a bravest and any body with no rank pay as they do today.
- **D-POINTMETER — The cost of acting is measured, never gated.** The bot reports, per fight, HP lost, HP healed, heal wasted at full HP, body spent and refunded, and downings, and from T3 the encounter's points, the builds met and peak pressure. An opt-in policy dodges and blocks. No threshold in the report fails a run, as D-FIGHTPACE has it.
- **D-POINTWRITER — Every game applies the fields before anything writes them.** The fields travel on the floor document, and an older game or oracle refuses a floor with an unknown key. Accepting them is not enough: a game with S1 alone would play a rare at a grunt's pressure and pay. The oracle writes them only under `ISEKAI_FLOOR_POINTS`, default off; off, generation is byte-identical to before. The order is S1 on every oracle, then B1, B2 and B4 on every installed game, then the setting. A floor stored before the setting is on carries no rank and plays as it does today. Turning the setting off changes future floors only: a floor stored with ranks keeps them, so rolling an oracle back below S1, or a game below B2, is unsafe once one is stored. Offline, a host sends its floor to joining peers, so every peer needs B1, B2 and B4 before a host runs B3.
- **D-POINTLATER — Deferred.** The new home of healing (a floor function, a cooldown item, which D-SCOPE excludes today, or magic), an advantage table, rares that hold or teach a skill (#870), lineage between bodies (#240), an encounter that aggroes as one (#406), more pressure from a bravest, and stating the floor below's points at the stairs (RFC 0005's D-GATE) are each a later decision.

## Tickets

### S1 — Contract: rank, encounter, spends, speed and name on a spawn

- **Epic:** none
- **Wave:** 0
- **Sprint:** 1
- **Depends on:** none
- **Context:** Add optional, never-null spawn fields to `contract/schema/floor.json` (`encounter`, `rank`, `spends`, `speed`, `name`) and an optional integer `point_total` on the floor, with fixtures, the oracle's `Spawn` model (`oracle/isekai_oracle/contract/floor.py:202`) and the game's validator (`game/autoload/contract_floor_checks.gd:176`). Nothing writes or applies them yet.
- **Scope:** D-ENCOUNTER, D-RANK, D-SPEND, D-FLOORPOINTS, D-POINTWRITER
- **Acceptance:**
  - A floor with none of the fields validates on both sides exactly as before, and a floor with all of them round-trips on both sides.
  - Both sides refuse a null field, an unknown rank or spend, a non-positive speed, more spends than the rank's points, more than two `speed` or one `big_blow`, a `name` on any rank but unique, and any of the fields on a body that is not hostile.
  - `rank` and `encounter` appear together or not at all, and `point_total` equals the sum of rank points times `count` when present.
  - `contract/README.md` states D-POINTWRITER's deploy order, what turning the setting off leaves behind, and the point past which a rollback is unsafe.

### T1 — Game: the bot reports what a fight costs

- **Epic:** IV
- **Wave:** 0
- **Sprint:** 1
- **Depends on:** none
- **Context:** Extend `game/tools/bot/full_run_pace.gd` with HP lost, HP healed, heal wasted at full HP, body spent, body refunded and downings per fight, and the damage of each landed plain strike with its floor and target, which T2 needs, and give `FullRunBot._fight` (`game/tools/bot/full_run_bot.gd:689`) an opt-in policy that answers some tells with a dodge or a block.
- **Scope:** D-POINTMETER
- **Acceptance:**
  - Each new figure appears per fight and per floor, and two runs on one seed produce identical reports.
  - Without the new policy flag the bot makes the same decisions as before on a fixed seed.
  - With the policy on, a fixed-seed run records at least one chosen dodge, one chosen block and one spent opening.
  - No figure in the report fails a run.

### T2 — Docs: measure the expected strike per floor

- **Epic:** IV
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** T1
- **Context:** Report under `docs/playtests/` what a plain player strike deals to an ordinary body on each floor zero to nine over fixed seeds, separating attribute growth on both sides from skill and proficiency effects, and propose the expected-strike table D-RANK reads.
- **Scope:** D-RANK, D-POINTMETER
- **Acceptance:**
  - The report names its commit, seeds and commands, and what the bot cannot show, such as attribute points a person would place.
  - It proposes one integer per floor zero to nine and a stated rule for deeper floors, with the evidence beside each.
  - It changes no code and no tuning value.

### A1 — Oracle: a floor spends its pool on encounters

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** Behind `ISEKAI_FLOOR_POINTS`, replace the one-pack-per-chamber loop in `generate_roster` (`oracle/isekai_oracle/floors/roster.py:62`) with the pool, the floor bias, the encounter draws, ranks and spends, and key each attribute block on its encounter and entry instead of its room (`oracle/isekai_oracle/floors/stat_block.py:157`), since two entries can now share a room.
- **Scope:** D-FLOORPOINTS, D-ENCOUNTER, D-RANK, D-SPEND, D-POINTWRITER
- **Acceptance:**
  - With the setting off, every existing golden floor digest is unchanged.
  - With it on, a floor is a pure function of its seed, `point_total` matches its roster, and no encounter exceeds its floor's cap.
  - Over at least 200 seeds a floor, each mix and each bias occurs, and every floor with a pool has an encounter whose computed pressure against `con` 50 reaches 2.0.
  - A grunt falls to one strike of the floor's expected value from a player whose `str` equals the floor's attribute base, after the gap against the grunt's own `con`, for every archetype and every attribute draw.
  - A boss floor still holds no ordinary hostile, and a bravest's room is excluded before the pool is spent, so `point_total` and the chip guarantee hold on a miniboss floor.
  - A spawn carries resolved `attributes`, `strike_power` and `speed`, and `spends` lists what was bought.
  - The pool, cap, expected-strike and spend values are one block of named constants with a parity fixture for the offline mirror.

### B1 — Game: a body fights and pays by its rank

- **Epic:** III
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** Apply the fields at spawn (`game/scenes/arena.gd:402`), read the rank's points as the weight in `Clash._press_of` (`game/combat/clash.gd:292`) and the rare's rates beside `BASE_RATES`, set `speed` on the body (`game/actors/actor.gd:67`), and pay heal, pool refund and XP by points in `record_defeat` (`game/run/run_state.gd:263`), `_heal_victor` (`:352`) and `DefeatRefund.pay` (`game/run/defeat_refund.gd:15`). The oracle's twin of the reaction rates, added by RFC 0020 A2, gains the rare rows in the same change.
- **Scope:** D-RANK, D-SPEND, D-RARE, D-POINTPRESS, D-POINTPAY
- **Acceptance:**
  - At equal attributes a counter with 3 points in reach stumbles the striker, with 4 chips and with 6 brings a backlash, each asserted through real bodies.
  - A grunt, a heavy and a rare pay one third, two thirds and all of the floor's heal, refund and XP, from three separate constants.
  - A body with no rank, a boss and a bravest press and pay exactly as before, on every floor.
  - A body at speed 1.5 takes three actions for every two of a body at 1.0, through the real clock, and the replay harness reproduces the run.
  - No rare row of reaction rates sums above 0.5, and both runtimes hold the same rows.
  - Every peer holds the same rank, encounter, spends, speed and name for a body, including a peer that joins mid-floor.
  - A body's `attributes` and `strike_power` are applied as written, and its `spends` never raise them again.

### A2 — Oracle: world moves act on the pool

- **Epic:** I
- **Wave:** 2
- **Sprint:** 1
- **Depends on:** A1
- **Context:** `apply_roster_shift` (`oracle/isekai_oracle/floors/roster.py:175`) scales each pack's head-count, which would break encounter caps and the chip guarantee; with the setting on, a `roster_mix` shift scales the pool before it is spent. The world's answer keeps tilting archetypes and raising attributes.
- **Scope:** D-FLOORPOINTS, D-ENCOUNTER
- **Acceptance:**
  - With the setting on, a shift of 0.25 scales the pool by 1.25, rounded half up, and every cap and the chip guarantee still hold.
  - An answer still tilts the archetype draw and raises its attribute, and a grunt's `con` still stays inside D-SPEND's limit.
  - With the setting off, both moves produce the floors they produce today.
  - `contract/schema/rotation.json` keeps its op and clamp; only the description of `roster_mix` changes.

### B2 — Game: the big blow

- **Epic:** II
- **Wave:** 2
- **Sprint:** 1
- **Depends on:** B1
- **Context:** A hostile whose spends hold `big_blow` makes its second prepared strike of a fight a big blow, through `prepare_turn_attack` and `resolve_turn_attack` (`game/actors/enemy_square.gd:128`, `:147`), with its own tell, then stumbles by the path `Clash._stumble` uses (`game/combat/clash.gd:275`).
- **Scope:** D-BIGBLOW
- **Acceptance:**
  - The blow deals double strike power once per fight, never twice, and is available again in a new fight.
  - Its tell differs from an ordinary one in shape as well as colour, and every peer sees it before the player's decision.
  - The body loses exactly its next action afterward, whether the blow landed, was dodged, was blocked or was parried, and is not drawn for a reaction while it stumbles.
  - A cancelled attack does not spend the blow, and the fight never stalls on the stumble.
  - The blow's Event is an ordinary `strike` with no new verb and no fired skill id.

### T3 — Game: the bot reports encounters

- **Epic:** IV
- **Wave:** 2
- **Sprint:** 1
- **Depends on:** T1, B1
- **Context:** Add to the bot's report, per fight, the points and ranks met, the spends met, the encounter ids and the highest pressure any counter reached, so E1 can say which mixes reach which rung.
- **Scope:** D-POINTMETER, D-ENCOUNTER
- **Acceptance:**
  - Each figure appears per fight and per floor, and a floor with no ranks reports them as absent rather than zero.
  - A fight that drew in two encounters is reported with both ids.
  - The rung counts can be split by points in reach from the report alone.

### B3 — Game: the offline mirror and the bundled floors

- **Epic:** I
- **Wave:** 3
- **Sprint:** 2
- **Depends on:** A1, B1, B2, T2
- **Context:** Mirror the pool, encounters, ranks and spends in `LocalFloorGenerator.build` (`game/floors/local_floor_generator.gd:229`) against A1's parity fixture, author ranked encounters into the bundled `game/floors/local/floor_0.json` to `floor_2.json`, and set the expected-strike table T2 proposed in both runtimes together (D-SPLIT). The offline game has no setting, so D-POINTWRITER's rule for joining peers is this ticket's to state in `README.md`.
- **Scope:** D-FLOORPOINTS, D-ENCOUNTER, D-RANK, D-SPEND
- **Acceptance:**
  - Offline floors three to nine meet the same caps, chip guarantee and one-strike rule as the oracle's, over at least 200 seeds a floor.
  - Each bundled floor validates and holds an encounter that can reach chip, and floor zero's is a heavy with two grunts, not a rare.
  - Both runtimes hold the same constants through the parity fixture.
  - `scripts/gameplay-test.sh` and the full-run bot pass, and the pull request reports the bot's figures before and after.

### B4 — Game: ranks on screen

- **Epic:** II
- **Wave:** 3
- **Sprint:** 2
- **Depends on:** B1, B2
- **Context:** Mark a heavy, a rare and a unique on the body in plain words and size, show a unique's name through `persona_name` as the bravest's is, and have observe name what a body spent its points on beside the lean it already names. New words go to `docs/glossary.md` and `game/tests/fixtures/plain_words.json`.
- **Scope:** D-RANK, D-SPEND, D-RARE, D-BIGBLOW
- **Acceptance:**
  - A heavy, a rare and a unique can each be told from a grunt before the first exchange, on desktop and touch, without relying on colour alone.
  - Observe names each spend of the observed body in one plain word.
  - No points, rates or pressure figure reaches a screen, and `game/tests/test_plain_words.gd` passes with the new words.
  - Larger bodies still path through every door and corridor of the generated floors.
  - A capture of one encounter of each mix is attached under `docs/playtests/captures/`.

### E1 — Docs: playtest the pool

- **Epic:** IV
- **Wave:** 4
- **Sprint:** 2
- **Depends on:** A2, B3, B4, T3
- **Context:** Run the bot on fixed seeds with and without the defending policy, before and after this RFC, and one operator playtest of floors zero to nine, and report on every starting value: the pool, caps, bias, ranks, spends, rare rates, big blow and the three pay thirds.
- **Scope:** D-FLOORPOINTS, D-ENCOUNTER, D-RANK, D-SPEND, D-RARE, D-BIGBLOW, D-POINTPRESS, D-POINTPAY
- **Acceptance:**
  - A dated report gives, per floor, how often each rung was reached and by which mix, strikes to fell each rank, HP and body spent against what defeats paid back, and deaths.
  - It says whether heavies stay swattable to floor nine, and whether kill healing alone keeps a player up.
  - It says whether any build is always right or never matters, which is the evidence for or against an advantage table.
  - It carries the operator's notes, and names each value it recommends changing with its current and proposed value.

### C1 — Docs: carry these decisions into ARCHITECTURE.md

- **Epic:** none
- **Wave:** 5
- **Sprint:** 2
- **Depends on:** E1
- **Context:** Restate this RFC's resolved decisions in `ARCHITECTURE.md` as they shipped, rewording D-FODDER, D-CADENCE, D-HEAL, D-SPEED and D-GROW's `roster_mix` sentence, and D-PRESSURE and D-DEFEATPAY if they stand there by then. The operator approves and merges this pull request; no agent merges it.
- **Scope:** D-FLOORPOINTS, D-ENCOUNTER, D-RANK, D-SPEND, D-RARE, D-BIGBLOW, D-POINTPRESS, D-POINTPAY, D-POINTMETER, D-POINTWRITER, D-POINTLATER
- **Acceptance:**
  - Each decision that shipped has an entry, and each that did not is named with its reason.
  - Each reworded entry quotes the sentence it replaces.
  - RFC 0005's status line says D-POOL is replaced by D-FLOORPOINTS, and this RFC's reads `shipped` with any open remainder named by issue number.

## References

- `oracle/isekai_oracle/floors/roster.py:62` — `generate_roster`, one pack per chamber; A1 replaces its loop.
- `oracle/isekai_oracle/floors/roster.py:162` — `vacate_rooms`, which keeps the bravest's room empty.
- `oracle/isekai_oracle/floors/roster.py:175` — `apply_roster_shift`, which scales head-counts; A2.
- `oracle/isekai_oracle/floors/curves.py:203` — `hostile_hp_max`, the curve D-RANK replaces for ranked bodies.
- `oracle/isekai_oracle/floors/curves.py:210` — `hostile_strike_power`, unchanged.
- `oracle/isekai_oracle/floors/curves.py:261` — `hostiles_per_room`, unused for a floor with a pool.
- `oracle/isekai_oracle/floors/stat_block.py:157` — `hostile_fields`, keyed on the room id today.
- `oracle/isekai_oracle/contract/floor.py:202` — the `Spawn` model.
- `game/autoload/contract_floor_checks.gd:176` — the game's spawn validator, which refuses unknown keys.
- `game/floors/local_floor_generator.gd:229` — `build`, the offline mirror.
- `game/floors/floor_spawner.gd:304` — `_dispatch_spawns`, which already loops over several entries in one room.
- `game/scenes/arena.gd:402` — `_apply_spawn_toughness`, where a spawn's numbers reach the body.
- `game/combat/clash.gd:52` — `BASE_RATES`; a row may sum to at most 0.5.
- `game/combat/clash.gd:80` — `CHIP_PRESSURE`, 2.0, unchanged.
- `game/combat/clash.gd:292` — `_press_of`, where a body's weight is chosen.
- `game/combat/strike_swing.gd:102` — `opposition_multiplier`, `str` against `con`; what might and guard move.
- `game/combat/horde_grouping.gd:14` — groups split by archetype and speed band, so a faster body already leaves its group.
- `game/actors/actor.gd:67` — `speed`, 1.0 on every body today.
- `game/actors/enemy_square.gd:128` — `prepare_turn_attack`, where the big blow's tell starts.
- `game/run/run_state.gd:263` — `record_defeat` and its fixed division by three.
- `game/run/run_state.gd:352` — `_heal_victor`.
- `game/run/defeat_refund.gd:15` — `DefeatRefund.pay`.
- `game/tools/bot/full_run_pace.gd` — the report T1 and T3 extend.
- `docs/playtests/2026-12-22-1224-clash-pace.md` — the evidence that chip and backlash are out of reach.

## Handoff Brief

**Authored:** 2026-12-22 at 61c9047
**Exit:** 1 sprint block

### Decisions

- **D-FLOORPOINTS through D-POINTLATER** — as stated under Resolved decisions. Rationale: the operator's answers in the 2026-12-22 dialogue. Reverses at: ticket hardening, if the code contradicts one.
- The operator chose: encounters that each draw a mix under a floor bias, with a guaranteed chip encounter; pay per point; rares that exaggerate a lean, and uniques that add a name; ranks as fixed strike counts at any depth.
- The operator's direction, in their words: "Healing is just a balancing mechanic"; "I want to \"reward\" (gently) getting a finish"; "a grunt can do a fancy move but maybe only once and it gets stunned briefly"; "a speedy grunt can't really hit hard because its skill point went into speed and not damage".
- Set while writing and not discussed: the five-sixths HP margin (so 20 and 50 HP, where the dialogue said 24 and 60), the pool formula, the size of each spend, the rare multipliers, the big blow falling on the second strike, and the name `ISEKAI_FLOOR_POINTS`. All are tuning or technical calls.

### Rejected approaches

- **One mix for a whole floor** — strong identity, but monotonous, and a floor of lone heavies never passes the lowest rung.
- **Independent encounters with no floor bias** — simplest, but floors read alike and nothing promises chip is reachable.
- **A fixed reward per encounter, split among its bodies** — closes the healing hole tightest, but the same grunt would pay differently in different groups and the game would have to track encounter totals.
- **Reward only when an encounter ends** — drops heal on kill as a rule and makes the longest fights the harshest.
- **Rares that are only larger numbers** — a longer version of the same fight.
- **Rares that teach a skill** — D-BRAVEST keeps teaching to floor five's bravest, and #870 has no design yet.
- **Heavies on today's HP curve** — nine strikes by floor nine, which is not swattable.
- **Budgeting in the player's attribute points (RFC 0005)** — one point is about 2% of strike damage, too fine to define a body.
- **Lowering the clash thresholds** — the playtest report notes that a chip threshold low enough for three bodies removes stumble at three.

### Evidence

- `game/combat/clash.gd:292` — only the boss has a weight above 1, so HP alone never raises pressure.
- `game/combat/gap_curve.gd` — at a scale of 25, a body with `con` 9 above the striker's `str` takes under 10 from a 12-power strike; the source of D-SPEND's limit on grunts.
- `game/floors/floor_spawner.gd:304` — several spawn entries in one room already work, so mixed encounters need no spawner change.
- `docs/playtests/2026-12-22-1224-clash-pace.md` — 85 counters in 1,606 strikes, so a reachable rung is still rare without D-RARE's higher rates.

### Do not re-adjudicate

- **Cut from scope:** a new map, aggro rules, an advantage table, items, skills on ordinary bodies.
- **Deferred:** the expected strike per floor → T2's report, applied in B3.
- **Deferred:** every starting value → E1's report and the operator, before C1.
- **Deferred:** where healing comes from once kills pay less → its own design.
- **Exit choice:** 1, because this spans the contract, the oracle and the game, and the repository lands designs as an RFC and a milestone.

### Orchestrator brief

- **Drives:** `sprint-buildout` on this RFC, then dispatch by wave.
- **Gates:** RFC 0020's C1 (#1228) merges before any dispatch; the buildout's approve step; the operator merges every pull request; the operator turns on `ISEKAI_FLOOR_POINTS` after confirming every installed game has B1, B2 and B4; E1 needs the operator's playtest; C1 touches `ARCHITECTURE.md`.
- **Terminal state:** C1 merged, with `ISEKAI_FLOOR_POINTS` on or its remaining blocker named by issue number.

Issues: #1277–#1292 under [milestone v0.18.0](https://github.com/mattwwarren/isekai/milestone/19).

- Epics I–IV are #1277, #1278, #1279 and #1280.
- Sprint 1 covers S1 #1281, T1 #1282, T2 #1283, A1 #1284, B1 #1285, A2 #1286, B2 #1287 and T3 #1288.
- Sprint 2 covers B3 #1289, B4 #1290, E1 #1291 and C1 #1292.
- The milestone also includes #1274 (stumble after soothing) and #611 (overlapping hostiles).
