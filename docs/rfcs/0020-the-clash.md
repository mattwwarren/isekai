# RFC 0020 — The clash

**Status:** shipped — [v0.17.0](https://github.com/mattwwarren/isekai/milestone/18), issues #1210–#1228 (+#936 pulled in); C1 #1228; open remainder: E1 #1224 (operator playtest and tuning verdicts), X1 #1223 (Windows start, Android start and the oracle floor not run), #1272 (the balance sim lets a shocked body react), #1271 (D-CLASHSIM's record-mode clause), #1253 (the mining model does not see the clash fields), epics #1210–#1214 (milestone still open)

## Summary

A strike in this game is decided before it is swung. `StrikeSwing.resolve` reads
the target's i-frames, its height, and its guard, and nothing in it is drawn.
The only bodies that ever set a guard are players, because a hostile only
strikes. So a player's strike on an ordinary hostile always lands, three of them
always kill it, and the hostile's whole part in the fight is to be a bar that
empties.

This RFC adds the clash: the moment a blow meets a body. A strike that reaches a
body the authority drives is met by a reaction the authority draws for that body
from a seeded stream: nothing, a block, a dodge, or a counter. The odds come
from the two bodies' live attributes through the gap curve, so the same strike
is near certain against a husk and uncertain against a boss. A counter gathers
pressure from every hostile that has the striker in reach, and the pressure
decides what the lost clash costs: nothing from one husk, a stumble from three,
a backlash from a boss. A player's own chosen dodge or block, when it works,
leaves an opening, and the opened attacker cannot react to the next strike.

Ordinary hostiles on the opening floors then fall to one clean strike and come
in greater numbers. The fight is decided by the clash and by how a player
manages a crowd, not by how long a bar takes to empty. The RFC also carries the
two things needed to put that in front of people: a build for friends and a
public page.

## Motivation

- **Ordinary hostiles do nothing a player has to answer for.** `EnemySquare`
  resolves one verb, `strike` (`game/actors/enemy_square.gd:157`), and one
  intimidate on first aggro. It never dodges, blocks or parries, so
  `StrikeSwing.resolve` (`game/combat/strike_swing.gd:44`) never takes its
  i-frame, parry or block branch for a hostile target.
- **A floor-zero fight is arithmetic.** D-FODDER ships hostiles on floors zero
  to four at 30 HP against a player strike of 12
  (`oracle/isekai_oracle/floors/curves.py:94`), one hostile to a room through
  floor five (`curves.py:254`). Three presses, no decision.
- **The defensive verbs pay off only as damage not taken.** A dodge or a parry
  avoids a blow and changes nothing about the next exchange. The operator's
  direction, 2026-12-21: "A dodge means that you are more likely to get more
  continuous hits, and that is no longer a function of having to have a skill.
  It is a function of executing on basic functions in the game that later on can
  contribute to a skill."
- **The elements have nothing to bite on.** RFC 0014's riders lower a body's
  `dex` or `con` for a few turns. Against a body that never dodges or blocks,
  lowering its `dex` changes nothing a player can see. The riders' playtest
  (#951) was never run, and the operator has not seen an element matter in play.
- **The pieces exist.** The gap curve (`game/combat/gap_curve.gd:30`), a seeded
  per-resolution draw (`game/combat/red_roll.gd`), the stagger a parry already
  gives (`game/actors/guarded_body.gd:70`), and the canned backlash set
  (`game/actors/verb_controller.gd:503`) are all shipped. The clash is a new
  rule joining them, not a new system.

## Design

### Epic I — The clash

A strike that passes its gate and reaches a body the authority drives (a
hostile, a boss, a bravest, an NPC) is met. Before `StrikeSwing.resolve` reads
the target's guard, the authority draws that body's reaction from a stream
seeded by the run seed and the event sequence, as the red roll is. The reaction
is one of four: none, block, dodge, counter. A player body is never drawn for:
a player answers by spending a decision, as D-TURN has it.

Each reaction's chance is the archetype's base rate times twice the gap curve
on one attribute pair, so the base rate is the chance between equals, both read live through `ActorAttributes.effective`: a dodge
sets the target's `dex` against the striker's `dex`, a block its `con` against
the striker's `str`, a counter its `str` against the striker's `dex`. A husk's
base rates are low and a boss's are high.

A reaction is not a decision. It resolves on a path of its own, modelled on
`VerbController.resolve_parry`, and never through `_resolve`: it spends none of
the body's turns, moves no momentum, fires no skill, and is not remapped by a
backlash. It pays the body cost of the verb it stands for, and a body that
cannot pay does not react; there is no roll in the red for a reaction. A body
reacts at most once between two of its own actions. A body that is staggered,
broken (D-SOCIAL), or has not noticed the striker (D-NOTICE) does not react at
all, so a break opens a body. Sneaking does not yet: the smallest notice radius
today is still wider than strike reach.

A block softens the blow by the block column and the strike still lands. A
dodge is a miss. A counter turns the blow aside and gathers pressure: every
standing hostile that has the striker inside its own strike reach, the
countering body first, adds a gap term of its `str` against the striker's
`con`, times its weight: 1 for an ordinary body, more for a boss. Summed pressure picks a rung of a ladder. Below the first threshold the
blow is only turned, with no stagger. Past it the striker stumbles: the stagger
a parry gives today, one action long. Past the next it stumbles and takes chip
damage. At the top it takes a backlash from the canned set. One husk turns a
blow and costs nothing; three around a careless player make it stumble; a boss
reaches the top alone.

### Epic II — The opening and the read

When a player's chosen dodge avoids a blow, or their chosen block parries one,
that body holds an opening on the attacker for a few of its own turns. The
opened attacker is not drawn for when that body next strikes it, and the
opening is spent by the strike. This is a rule of the basic verbs. It needs no
skill, and it is what a later invented skill can lean on.

The clash is shown where it happens. The reaction is named in a plain word on
the body that made it, the rung is named on the striker, and the status strip
shows a held opening. Observe, which already reveals will, disposition,
attention and weakness, also names the reaction a body leans toward. No odds
are shown as numbers.

### Epic III — Fodder that falls and crowds

On floors zero to four an ordinary hostile's `hp_max` is at or below one plain
player strike at equal attributes, and a room holds more of them. The oracle's
curves and the offline mirror change together, as D-SPLIT requires. The
full-run bot reports what the clash does to a fight on fixed seeds, before and
after.

### Epic IV — The record of a clash

After the build: the clash is stamped on the Event as flat fields a motif's
`where` can read, the odds table moves into the contract with golden vectors
both runtimes read, the oracle's balance simulator gets its literal twin of the
draw, and a body under a `shock` delay stops reacting. This is what lets a
skill be invented from how a player clashes.

### Epic V — Out the door

A build for friends and family, and a public page at
`isekai.publiclibrary.software` that says what the game is and points at the
repository.

## Phasing

| Wave | Track A (oracle, scripts, site) | Track B (game) |
|------|---------------------------------|----------------|
| 0 (seams) | A1 — fodder falls and crowds · X2 — the public page | S1 — the clash odds and the draw · T1 — the bot's clash report |
| 1 | — | B1 — a driven body reacts |
| 2 | — | B2 — pressure and the ladder · B3 — the opening |
| 3 | — | B4 — the clash on screen |
| 4 | X1 — the friends build | E1 — playtest the clash |
| 5 (after the build) | S2 — the clash in the contract · A2 — the sim's twin | B5 — the stamp and the shocked body |
| 6 | C1 — ARCHITECTURE.md | — |

Sprint 1 is waves 0 to 4 and is the build. Sprint 2 is waves 5 and 6. B2 and B3
both hang off the seam B1 leaves in `game/combat/clash.gd`; neither edits
`strike_swing.gd` beyond the calls B1 adds.

## Resolved decisions

These are proposals until an `ARCHITECTURE.md` pull request merges (C1). Each is
reversible at ticket-hardening if the code contradicts it. Every number named
below is a starting value and tuning, not contract.

C1 (#1228) carries D-CLASH through D-CLASHSIM into `ARCHITECTURE.md` as shipped;
D-ONEHIT is carried by the reworded D-FODDER. Not carried: D-CLASHSIM's
record-mode clause, because the gate defaults to `enforce` (#1271). Also not
carried, being outside C1's scope: D-BUILDGATE (a dated fallback for one build),
D-PAGE (one static page's content), D-CLASHFLAGS (what this RFC's own changes
leave alone) and D-CLASHLATER (a list of deferrals).

- **D-CLASH — A strike on a driven body is met by a drawn reaction.** When a strike passes its gate and reaches a body the authority drives, the authority draws that body's reaction (none, block, dodge or counter) before the strike resolves, from a stream seeded by the run seed and the event sequence (D-WALL: a run stays a pure function of its seed). A player body is never drawn for; it answers by decision, and D-TURN, D-WINDOW and D-INPUT are unchanged for it. Social verbs are not clashed in this RFC.
- **D-ODDS — A reaction's chance is a base rate times twice the gap curve.** Twice the gap is exactly 1.0 at equal attributes, as D-OPPOSE's factor is, so a base rate is the chance between equals; the product is held to a ceiling below 1.0. The pairs are dodge `dex` against `dex`, block `con` against `str`, counter `str` against `dex`, target first, each read live so a timed attribute modifier moves the odds. Base rates are per archetype. In sprint 1 the pairs and rates are game constants; S2 moves the pairs into a contract table with golden vectors, as the opposition table is (D-OPPOSE), and it is a new table, not rows added to that one.
- **D-REACT — A reaction is not a decision.** It resolves on its own path and never through `VerbController._resolve`: it spends no turn, changes no momentum, fires no skill, pays no skill mana and is not remapped by a backlash. A dodge stands for `dodge`, a block for `block` and a counter for `parry`; it pays that verb's cost column once as a flat body charge (block's too, though a held block drains at that rate) and emits that verb's Event from the reacting body with no fired ids; a body that cannot pay does not react, and D-RED's roll past empty stays a rule about decisions. A body reacts at most once between two of its own actions. A staggered body, a broken body (D-SOCIAL) and a body that has not noticed the striker (D-NOTICE) do not react.
- **D-PRESSURE — A counter gathers pressure from every hostile in reach.** Pressure is the sum, over the countering body and each standing hostile that has the striker inside its own strike reach, of the gap of that body's `str` against the striker's `con` times that body's weight (starting 1, and 5 for a boss). The weight is needed because each gap term is below 1.0, so an unweighted sum of three husks always outweighs a lone boss. Joining is by reach at the moment of the strike and never by horde group, so D-GROUP is unchanged. A joining body pays nothing and emits no Event.
- **D-LADDER — Pressure picks what a lost clash costs.** Four rungs in rising order: turned (no stagger), stumble (the existing stagger, one action), stumble with chip damage, and a backlash from the canned set (D-BACKLASH unchanged). The thresholds and the chip are tuning. A drawn counter uses the ladder in place of the fixed parry stagger; a player's chosen parry keeps today's stagger on the attacker.
- **D-OPENING — A chosen answer that works leaves an opening.** A body whose chosen dodge avoided a blow, or whose chosen block parried one, holds an opening on that attacker for a tuned number of its own turns (starting 2). The opened attacker is not drawn for on that body's next strike against it, and that strike spends the opening. It is authority-only state on the body, as momentum is, and it needs no skill.
- **D-ONEHIT — Fodder falls to one clean strike and comes in numbers.** D-FODDER is reworded: on floors zero to four an ordinary hostile's `hp_max` is at or below one plain player strike at equal attributes (starting 10 against 12), and a room on those floors holds more of them (starting 3). The player's starting numbers do not change, and the oracle's curves and the offline mirror move together.
- **D-ELEMENT — The riders need no new mechanic to matter.** A `chill` rider lowers `dex`, so the chilled body dodges less; a `heat` rider lowers `con`, so it blocks less. Nothing is added to RFC 0014 for either. A body under a `shock` delay does not react, and that waits for B5 because a delay leaves no state today.
- **D-READOUT — The clash is named, never numbered.** The reaction and the rung are each shown as one plain word on the body they happened to (D-PLAIN), the status strip shows a held opening, and observe names the reaction a body leans toward. No odds, rates or pressure figures reach a screen.
- **D-CLASHFIELDS — The Event names a clash in flat fields.** S2 adds three optional Event context fields, `met_by` (none, block, dodge, counter), `pressure` and `opening`, populated only once the verb resolves and so legal in a motif's `where` only (D-READ). Reader-first: the oracle ships before a game build that sends them. No Effect target is added in this RFC.
- **D-CLASHSIM — The balance simulator gets its twin after the build.** Sprint 1 ships the game side alone, and the oracle's verdicts do not model a reaction until A2 lands; the gate stays in record mode (D-RECORDGATE), so no grant is refused on a blind verdict. A2 writes the twin literally beside the game's, as the red roll's is.
- **D-BUILDGATE — The build ships from a green tree, with or without the clash.** If sprint 1 is not green on the merge gate by 2026-12-24, the friends build is cut from the last green `main` and the clash follows in the next one.
- **D-PAGE — The public page explains and points, and serves nothing else.** `isekai.publiclibrary.software` is a static page: what the game is, how a skill comes to exist, how to point an agent at the repository, and a place for a support link. It carries no download, no server address and nothing about how friends reach a running oracle.
- **D-CLASHFLAGS — This RFC flips no setting.** `ISEKAI_TYPED_EFFECTS`, `ISEKAI_SHAPE_EFFECTS` and `ISEKAI_ROTATION_MOVES` keep their defaults.
- **D-CLASHLATER — Deferred.** A drawn reaction for a player body, a clash on a social verb, Effect targets that shift clash odds, a delay that costs a player time (#959), a strike or dodge that carries movement (#1168) and picking a target on purpose (#1049) are each a later decision.

## Tickets

### S1 — Game: the clash odds and the seeded draw

- **Epic:** I
- **Wave:** 0
- **Sprint:** 1
- **Depends on:** none
- **Context:** Add `game/combat/clash.gd`, a stateless static module in the shape of `RedRoll` (`game/combat/red_roll.gd`): the chance of each reaction from a base rate and `GapCurve.gap` (`game/combat/gap_curve.gd:30`) on D-ODDS's pairs, and the draw of one reaction from a `RandomNumberGenerator` the caller seeds. Nothing calls it yet.
- **Scope:** D-CLASH, D-ODDS
- **Acceptance:**
  - Equal attributes give each reaction exactly its base rate, and a stronger target never has a lower chance than a weaker one against the same striker.
  - The draw is a pure function of the stream it is handed: the same seed and inputs give the same reaction, proven by a vector fixture under `game/tests/fixtures/`.
  - The four chances never sum past 1.0 for any attribute pair inside the attribute range, and `none` takes the remainder.
  - No file outside `game/combat/clash.gd` and its tests changes.

### T1 — Game: the bot's clash report

- **Epic:** III
- **Wave:** 0
- **Sprint:** 1
- **Depends on:** none
- **Context:** The full-run bot's pace report (`game/tools/bot/full_run_pace.gd`, D-FIGHTPACE) gains, per floor on fixed seeds, the count of player strikes by outcome and the turns per fight, so E1 can compare the tree before and after the clash; before B1 lands every strike on a hostile reports as landed.
- **Scope:** D-CLASH, D-ONEHIT
- **Acceptance:**
  - The report lists per floor: strikes landed, softened, missed and turned, turns per fight, and hostiles per fight.
  - Two runs on one seed produce byte-identical reports.
  - The report is measured, never gated: no threshold in it fails a run.

### A1 — Oracle and game: fodder falls to one strike and crowds a room

- **Epic:** III
- **Wave:** 0
- **Sprint:** 1
- **Depends on:** none
- **Context:** Retune the fodder band in both runtimes together: `FODDER_HP_MAX` and the head-count for floors zero to four in `oracle/isekai_oracle/floors/curves.py:94` and `:254`, their mirror in `game/floors/local_floor_generator.gd:163`, and the bundled `game/floors/local/floor_0.json` to `floor_2.json`. No schema changes; a floor document only carries different numbers. Defeat XP is not on the floor document: `record_defeat` (`game/run/run_state.gd`) pays it per body, so holding a room's XP means changing that award for floors zero to four. Three hostiles on floors zero to four against one on floor five is an intended drop, so the `hostiles_per_room` docstring and the two curve tests that assert it never falls are updated.
- **Scope:** D-ONEHIT
- **Acceptance:**
  - A hostile on floors zero to four has `hp_max` 10 and a room on those floors spawns 3, in the oracle's floor documents and in the offline mirror alike.
  - A plain player strike at equal attributes kills such a hostile in one blow, asserted in a game test.
  - The ticket's plan states what a fodder room pays in XP, heal and pool refund before and after, and holds the room's XP total within rounding of today's.
  - Floors five and deeper generate exactly as before for a fixed seed.
  - `scripts/gameplay-test.sh` and the full-run bot still pass.

### X2 — Site: the public page

- **Epic:** V
- **Wave:** 0
- **Sprint:** 1
- **Depends on:** none
- **Context:** Add `site/` at the repository root: one static page and a `wrangler.jsonc` for a Worker named `publiclibrary-isekai` with the custom domain `isekai.publiclibrary.software`. The page is written from `README.md` and `docs/lore/` in plain prose for a reader who has never seen the project. The deploy itself is the operator's: it needs a Cloudflare login and makes a hostname live.
- **Scope:** D-PAGE
- **Acceptance:**
  - `site/index.html` says what the game is, how a skill comes to exist, what is playable today, and how to point a coding agent at the repository, with a link to it.
  - The page has a marked place for a support link and ships without one.
  - The page names no server address, no download and no way to reach a running oracle.
  - `site/wrangler.jsonc` points `assets.directory` at the folder holding `index.html` and declares only the one custom domain route.
  - The pull request does not deploy; its description gives the operator the one deploy command and the index entry to add.

### B1 — Game: a driven body reacts

- **Epic:** I
- **Wave:** 1
- **Sprint:** 1
- **Depends on:** S1
- **Context:** Wire the draw into a strike: before `StrikeSwing.resolve` (`game/combat/strike_swing.gd:44`) reads the target's guard, a non-player target that may react is drawn for, and the reaction resolves on a new path beside `VerbController.resolve_parry` (`game/actors/verb_controller.gd:562`) that never enters `_resolve`. `strike_swing.gd` gains the draw call, plus a call on its player-target i-frame branch and one on its parry branch so B3 can see a chosen dodge or block that worked; the hooks B2 and B3 need are left in `clash.gd` as named functions.
- **Scope:** D-CLASH, D-REACT, D-ELEMENT
- **Acceptance:**
  - A drawn dodge makes the strike a `fail` with no damage, a drawn block lands it at the block column, a drawn counter makes it a `fail`, and `none` resolves exactly as today.
  - A reaction emits the reacting body's own Event for that verb with no fired ids, pays that verb's body cost, and leaves the body's turn count, momentum, cooldowns and clock entry untouched.
  - A body that cannot pay, is staggered, is broken, has not noticed the striker, or has already reacted since its own last action is not drawn for.
  - A player target is never drawn for, and a player's chosen dodge, block and parry resolve exactly as before.
  - A hostile carrying a `chill` rider is drawn a dodge less often than the same hostile without one, on a fixed seed.
  - The replay harness reproduces a run with reactions from its seed.

### B2 — Game: pressure and the ladder

- **Epic:** I
- **Wave:** 2
- **Sprint:** 1
- **Depends on:** B1
- **Context:** A drawn counter gathers pressure from the countering body and every standing hostile with the striker in its own strike reach, and the sum picks a rung: turned, stumble (`GuardedBody.stagger`, `game/actors/guarded_body.gd:70`), stumble with chip damage through `StrikeSwing.deal`, or a canned backlash through `BacklashCatalog.pick` (`game/actors/verb_controller.gd:503`). The fixed `parry_stagger_ms` at `strike_swing.gd:57` stays for a chosen parry only. A stagger is a clock-tick deadline and the clock moves during the beat, and no shipped path staggers a player, so calling `stagger` at strike time is not by itself proof the striker loses an action. B2 also adds per-rung counts to T1's report.
- **Scope:** D-PRESSURE, D-LADDER
- **Acceptance:**
  - One floor-zero husk countering a starting player yields the turned rung: no stagger, no damage.
  - Three such husks in reach yield the stumble rung, and no higher, on the same strike.
  - A boss countering alone can reach the backlash rung.
  - A stumbled player can spend no verb on its next turn and can on the one after, and the fight never stalls on it, proven through real turn-mode beats.
  - The bot report lists per floor how often each rung was reached.
  - A joining body pays nothing, emits no Event and is unaffected by horde grouping.
  - A player's chosen parry still staggers its attacker for `parry_stagger_ms`.
  - Each rung is reachable in a test by setting pressure directly, and the thresholds are named constants.

### B3 — Game: the opening

- **Epic:** II
- **Wave:** 2
- **Sprint:** 1
- **Depends on:** B1
- **Context:** Add an authority-only component in the shape of `VerbMomentumComponent` (`game/actors/verb_momentum_component.gd`) that records, per attacker, an opening earned when the body's chosen dodge avoided that attacker's blow or its chosen block parried it, counted in the body's own turns. `clash.gd` skips the draw for an opened attacker and the strike spends the opening.
- **Scope:** D-OPENING
- **Acceptance:**
  - After a chosen dodge avoids a hostile's strike, the player's next strike on that hostile is not drawn for and resolves as `none`.
  - The opening lapses after 2 of the body's own turns and is spent by the first strike on that attacker.
  - An opening on one attacker does not open another.
  - The component has no RPC and is written only on the authority; the owning peer reads it through `StatusFeed`.

### B4 — Game: the clash on screen

- **Epic:** II
- **Wave:** 3
- **Sprint:** 1
- **Depends on:** B2, B3
- **Context:** Show the clash where it happens: a plain word for each reaction and each rung through `game/actors/hit_feedback_component.gd`, a held opening on `game/ui/status_strip.gd`, and the reaction a body leans toward in observe's readout beside the weakness word. Each new word is added to `docs/glossary.md` and `game/tests/fixtures/plain_words.json` so the plain-words sweep covers it.
- **Scope:** D-READOUT
- **Acceptance:**
  - Each of the three reactions and four rungs shows one word on the body it happened to, on every peer.
  - The status strip shows a held opening and clears it when spent or lapsed.
  - Observe names the reaction with the highest base rate for the observed body, or nothing when all are equal.
  - No number for odds, rates or pressure appears on any screen, and `game/tests/test_plain_words.gd` passes with the new words.
  - A capture of a floor-zero fight is attached under `docs/playtests/captures/`, taken per the runbook.

### X1 — Scripts: the friends build

- **Epic:** V
- **Wave:** 4
- **Sprint:** 1
- **Depends on:** A1, B4
- **Context:** Cut desktop and Android builds from a green `main` with `scripts/build-desktop.sh` and `scripts/export-android.sh`, smoke each offline and against an oracle, and write a one-page note for a first-time player. If sprint 1 is not green by 2026-12-24 the build is cut from the last green `main` instead and this ticket's dependencies are waived by D-BUILDGATE.
- **Scope:** D-BUILDGATE, D-CLASHFLAGS
- **Acceptance:**
  - Linux and Windows release builds and an Android debug build exist under `builds/` from one named commit, and each starts and reaches floor zero offline.
  - One build completes a floor against a running oracle, with the commit and the oracle's model named in the report.
  - `docs/playtests/` gains a dated report naming the commit, what was smoked and what a player needs to know to start.
  - No build embeds a host address, and no address is committed.
  - Each build carries the fonts' OFL texts (`game/assets/fonts/`) and Godot's license notice; the export presets' `include_filter` packs only `contract` today, so the ticket says how they travel.
  - `README.md` says in one line that the fonts and `game/addons/gdUnit4/` keep their own licenses beside the repository's Unlicense.

### E1 — Docs: playtest the clash

- **Epic:** III
- **Wave:** 4
- **Sprint:** 1
- **Depends on:** T1, A1, B4
- **Context:** Run T1's report on fixed seeds at the sprint's base (the last commit before A1 and B1, with the report tool applied in a scratch worktree) and at the sprint's head, and one operator playtest of floors zero to five, and report what the clash and the fodder retune do to a fight; the base rates, thresholds, chip, opening length, fodder HP and head-count are all tuning this report is the evidence for.
- **Scope:** D-ODDS, D-LADDER, D-OPENING, D-ONEHIT
- **Acceptance:**
  - `docs/playtests/` gains a dated report with both bot runs side by side and the operator's notes.
  - The report states, for floors zero to four, turns per fight before and after, and how often each rung was reached after (there are no rungs before).
  - Each tuning value the report recommends changing is named with its current and proposed value.

### S2 — Contract: the clash on the Event and the odds table

- **Epic:** IV
- **Wave:** 5
- **Sprint:** 2
- **Depends on:** E1
- **Context:** Add three optional Event context fields (`met_by`, `pressure`, `opening`) to `contract/schema/` and the condition-field enum as `where`-only fields, and a clash table of D-ODDS's attribute pairs with golden vectors under `contract/fixtures/`, read by both runtimes. The oracle accepts the fields before any game build sends them.
- **Scope:** D-CLASHFIELDS, D-ODDS
- **Acceptance:**
  - An Event with and without the three fields validates, and both runtimes round-trip the new fixtures.
  - `met_by`, `pressure` and `opening` are legal in a Motif's `where` and refused in an Effect's `when`.
  - The clash table is a new contract table; the opposition table and its schema are unchanged.
  - The prompt hash moves only if a model-facing schema changed, and the ticket's plan says whether it did.

### A2 — Oracle: the balance simulator's twin of the clash

- **Epic:** IV
- **Wave:** 5
- **Sprint:** 2
- **Depends on:** S2
- **Context:** `oracle/isekai_oracle/balance/fight.py` models a strike's hit as `strike_hit_chance` (`fight.py:209`) with no reaction from the enemy; add the literal twin of `clash.gd`'s chances and draw order, reading S2's table and vectors, so a verdict models a hostile that reacts.
- **Scope:** D-CLASHSIM
- **Acceptance:**
  - The simulator and the game agree on every golden vector in S2's clash fixtures.
  - An arena whose enemy has no attribute block reacts at the archetype's base rates, as the game draws for a neutral body.
  - The recorded verdicts that change are listed in the pull request with the size of each change.

### B5 — Game: stamp the clash, and a shocked body does not react

- **Epic:** IV
- **Wave:** 5
- **Sprint:** 2
- **Depends on:** S2
- **Context:** Stamp S2's three fields on the striker's Event from `clash.gd`, read D-ODDS's pairs from the contract table in place of the sprint 1 constants, and give a `shock` delay a readable state on the body (`game/combat/blow_rider.gd`) so a delayed body is not drawn for until its pushed-back action comes due.
- **Scope:** D-CLASHFIELDS, D-ELEMENT, D-ODDS
- **Acceptance:**
  - A strike's Event carries `met_by` for every drawn reaction, `pressure` on a counter and `opening` when one was spent, and none of the three otherwise.
  - The game's chances match S2's golden vectors with the constants removed.
  - A hostile under a `shock` delay is not drawn for, and is drawn for again after its delayed action.
  - A replay of a run recorded before this ticket, with no landed `shock`, is unchanged apart from the three fields.

### C1 — Docs: carry these decisions into ARCHITECTURE.md

- **Epic:** none
- **Wave:** 6
- **Sprint:** 2
- **Depends on:** E1, A2, B5
- **Context:** Restate this RFC's resolved decisions in `ARCHITECTURE.md` as they shipped, rewording D-FODDER for D-ONEHIT and noting what E1 retuned. The operator approves and merges this pull request; no agent merges it.
- **Scope:** D-CLASH, D-ODDS, D-REACT, D-PRESSURE, D-LADDER, D-OPENING, D-ONEHIT, D-ELEMENT, D-READOUT, D-CLASHFIELDS, D-CLASHSIM
- **Acceptance:**
  - Each decision that shipped has an entry, and each that did not is named as not carried with its reason.
  - D-FODDER's reworded sentence quotes what it replaces.
  - This RFC's status line reads `shipped` with any open remainder named by issue number.

## References

- `game/combat/strike_swing.gd:44` — `StrikeSwing.resolve`, the fixed order (i-frames, height, parry, block, damage) the draw is placed in front of.
- `game/combat/strike_swing.gd:57` — the fixed parry stagger D-LADDER replaces for a drawn counter.
- `game/actors/verb_controller.gd:562` — `resolve_parry`, the one existing reaction that is not a requested verb; the model for D-REACT's path.
- `game/actors/verb_controller.gd:290` — `resolve`, which refuses a player outside its turn; why a reaction cannot go through it.
- `game/actors/verb_controller.gd:503` — `BacklashCatalog.pick`, the canned backlash the top rung uses.
- `game/actors/enemy_square.gd:157` — the only verb a hostile resolves today.
- `game/actors/guarded_body.gd:70` — `stagger`, the stumble rung.
- `game/actors/verb_momentum_component.gd` — authority-only per-body state with no RPC; the pattern for the opening.
- `game/combat/red_roll.gd` — a seeded, stateless, per-resolution draw with a literal twin in the oracle; the pattern for `clash.gd`.
- `game/combat/gap_curve.gd:30` — `GapCurve.gap`, the one curve D-ODDS and D-PRESSURE read.
- `game/combat/blow_rider.gd` — riders; a `shock` delay pushes `next_at` and leaves no state, which B5 adds.
- `game/combat/turn_based_combat.gd:776` — `_prepare_attacks`, where a beat's hostile strikes and groups are built; pressure does not read its groups.
- `oracle/isekai_oracle/floors/curves.py:94` — `FODDER_HP_MAX` and the fodder band constants.
- `oracle/isekai_oracle/floors/curves.py:254` — `hostiles_per_room`, one to a room through floor five.
- `game/floors/local_floor_generator.gd:163` — the offline mirror of the hostile curves.
- `oracle/isekai_oracle/balance/fight.py:209` — `strike_hit_chance`, where the simulator's twin attaches.
- `game/tools/bot/full_run_pace.gd` — the fight-pace report T1 extends.
- `game/tests/fixtures/plain_words.json` — the plain-word data B4 adds to.
- `scripts/build-desktop.sh`, `scripts/export-android.sh` — the build helpers X1 runs.

## Handoff Brief

**Authored:** 2026-12-21 at d83ca9a
**Exit:** 1 sprint block

### Decisions

- **D-CLASH through D-CLASHLATER** — as stated under Resolved decisions. Rationale: the operator's direction of 2026-12-21 and the brief answered the same day, defaults taken. Reverses at: ticket hardening, if the code contradicts one.
- The operator's direction, in their words: "an attack is clashed either by a block or a dodge or a counter strike"; "a standard player character could one-hit a goblin. But if the clash doesn't go their way, the goblin parries. There is no penalty necessarily for the player because the goblin is exceptionally weak"; "multiple goblins could theoretically add up to a return clash"; "Boss battle, things are more equal or perhaps more one-sided in favor of the boss"; "The fodder should not be Soulsborne-esque".
- The repository goes public by the operator's choice of 2026-12-21, after a once-over.

### Rejected approaches

- **Drawing a reaction for a player body** — spends a player's body pool on something the player did not choose, against D-TURN's "the player spends one decision". Deferred (D-CLASHLATER).
- **Running a reaction through `VerbController._resolve`** — it increments the turn count, settles momentum, can fire armed skills and returns nothing for a player outside its turn; found by the brief's validation.
- **Joining a counter by horde group** — D-GROUP says grouping is "never a change to resolution". Reach at the moment of the strike gives the same crowd without touching it.
- **Forcing presses plain (D-HOLD) as the top rung** — closer to "drops their weapon", but does nothing to a body with no armed skill. A backlash works on every player body and already exists.
- **Adding rows to the opposition table** — it is keyed by the striker's governing attribute and two clash pairs share `dex`; its schema is a constant.
- **Keeping fodder at 30 HP** — a hostile that reacts and still takes three blows makes floor zero longer, not livelier.
- **Building both runtimes before the build ships** — the simulator's twin is a week of work the gate in record mode does not need first.

### Evidence

- `game/actors/enemy_square.gd:157` — a hostile resolves only `strike`, so no strike on a hostile is ever answered.
- `game/combat/strike_swing.gd:54` — a parry is a blocking target with a fresh press that can afford it; in turn mode a chosen block is always fresh, so a chosen block is a parry.
- `oracle/isekai_oracle/floors/curves.py:254` — one hostile to a room through floor five, so pressure from a crowd needs D-ONEHIT's head-count.
- `oracle/isekai_oracle/core/config.py:264` — `ISEKAI_TYPED_EFFECTS` defaults off, so a player deals a typed blow only on a development oracle; hostiles can still carry one.

### Do not re-adjudicate

- **Cut from scope:** a clash on social verbs, Effect targets on clash odds, player-side drawn reactions, movement on a verb.
- **Deferred:** the tuning values → E1's report and the operator, before C1.
- **Deferred:** RFCs 0013 to 0019 are not yet in `ARCHITECTURE.md`; this RFC builds on their proposals (D-OPPOSE, D-RIDER, D-MOMENTUM, D-HOLD) as if standing. → the operator, at each RFC's own C1.
- **Exit choice:** 1, because the repository lands designs as an RFC and a milestone.

### Orchestrator brief

- **Drives:** `sprint-buildout` on this RFC, then dispatch of sprint 1 by wave; sprint 2 only after E1.
- **Gates:** the buildout's approve step; every pull request is merged by the operator; X2's deploy and its Cloudflare login are the operator's; C1 touches `ARCHITECTURE.md`.
- **Terminal state:** sprint 1 merged and X1's builds cut, or D-BUILDGATE's fallback build cut from the last green `main` by 2026-12-24.

## Issues

Issues: #1210–#1228 under [milestone v0.17.0](https://github.com/mattwwarren/isekai/milestone/18). Epics I–V are #1210–#1214; S1 #1215, T1 #1216, A1 #1217, X2 #1218, B1 #1219, B2 #1220, B3 #1221, B4 #1222, X1 #1223, E1 #1224, S2 #1225, A2 #1226, B5 #1227, C1 #1228. Pulled in: #936.
