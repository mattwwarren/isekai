# Glossary: the plain words

> **PROPOSED, awaiting operator approval.** The word list, the proposed
> replacement wordings and the `known_violations` baseline in
> `game/tests/fixtures/plain_words.json` are approved on the pull request, not
> here. Nothing in this file claims they have been.

D-PLAIN (RFC 0018, `docs/rfcs/0018-the-plain-screen.md:139`): every screen
speaks plain words, one word per concept. This file fixes the plain word for
each concept and lists the words retired from screens.

- **Not lore.** This is not the world bible (`docs/lore/`, D-LORE). It is a
  gated doc: `game/tests/test_plain_words.gd` reads it and fails if it drifts
  from `game/tests/fixtures/plain_words.json`.
- **Retired from screens only.** Card text (D-CARD) and a persona's speech keep
  the world nouns. The sweep skips two files for that reason, listed in the data
  file's `allow_files`: `ui/intro_sequence.gd` (cards) and
  `floors/record_rumors.gd` (persona rumours).
- **Contract ids stay.** `hp_max`, `body`, `motif`, `embers`, `cost_embers`,
  `rites` and the protocol keys `queued|thinking|validating` are not screen
  text and are out of scope.
- **Provenance.** The 2026-11-13 survey's inventory of collisions was never
  committed. Every collision below was read from source, with a `file:line`, so
  the operator can compare it with the survey. Three `T` uses were found, all on
  the one `talk` action.

## Fixed by the RFC

The RFC (`docs/rfcs/0018-the-plain-screen.md:139`) fixes four words. The rest of
the rows follow from the source.

| Concept | Plain word | Say |
| --- | --- | --- |
| an ability | skill | Choose a skill. |
| what fires a skill | trigger | Triggers when you are hit. |
| the downed payer's pool | max HP | Pays from your max HP. |
| a hostile actor | enemy | An enemy is near. |
| a non-hostile actor | NPC (already on screen, `actors/verb_telegraph_component.gd:286`, `ui/conversation_screen.gd:188`) | The NPC is listening. |
| the four pools | HP, will, mana, body (bare, as the pool's name; `actors/body_component.gd:15`) | Body 12/12 |
| the points a level-up gives to place on the six attributes | attribute point | Attribute points to place: 3 |
| an attribute's two parts | from play, placed | Strength: 57 (from play 52, placed 5) |

## Retired from screens

One row per retired id in the data file. The Pattern column is the effective
regular expression, with every alternation pipe written `\|`. A pattern is
case-insensitive unless the id says otherwise below the table. Bare `T`, bare
`point`, bare `turn` and bare `body` are not retired: the specific patterns
catch the collisions.

| id | Plain word | Pattern | Where used |
| --- | --- | --- | --- |
| `rite` | skill | `\brites?\b` | `floors/record_rumors.gd:25` (persona text, allow-listed) |
| `reward` | skill pick | `\brewards?\b` | `ui/level_up_screen.gd:437`, `run/run_state.gd:872` |
| `things_named` | these skills | `\bthe things it named\b` | `ui/level_up_screen.gd:396` |
| `motif` | trigger | `\bmotifs?\b` | `autoload/motif_catalog.gd:63` |
| `pattern` | trigger | `\bpatterns?\b` | no string today; a guard for A3 |
| `figure` | skill | `\bfigures?\b` | `ui/origin_screen.gd:244`, `:255` |
| `ceiling` | max HP (payer), max level (upgrade cap) | `\bceilings?\b` | `combat/downed_result.gd:97`, `ui/downed_panel.gd:193`, `:501`, `ui/touch_controls.gd:100`, `run/run_upgrades.gd:105`, `:171` |
| `point` | upgrade point | `%d point` (case-sensitive) | `ui/build_screen.gd:52` |
| `build_point` | upgrade point | `\bbuild point` | `ui/run_event_screen.gd:173` |
| `oracle` | no word; describe the state | `\boracles?\b` | `ui/level_up_screen.gd:28`, `:34`, `:35`, `:396`, `:398`, `:399`, `run/level_up_entries.gd:22`, `net/conversation_client.gd:20`, `:63`, `:105`, `:113`, `:121`, `:126`, `scenes/conversation_flow.gd:60`, `floors/floor_loader.gd:158`, `:282`, `:289`, `:293`, `net/skill_ledger.gd:247` |
| `the_dead` | no word | `\bthe dead\b` | no string today; a guard for A3 |
| `body_self` | you / your character | `\b(your\|this) body\b` | `run/run_armed.gd:28`, `resources/social_params.gd:120`, `run/run_state.gd:508`, `:719` |
| `body_other` | enemy, NPC or another player | `\b(nearest\|another\|other) bod(y\|ies)\b` | `resources/social_params.gd:98` |
| `body_origin` | leaning | `\b(the\|a) body\b` | `ui/origin_screen.gd:209`, `:242`, `:253` |
| `turn_counter` | round | `\bTURN\s+%d` (case-sensitive) | `ui/battle_action_menu.gd:137` |
| `press_t` | Talk [T] | `\bpress T\b` (case-sensitive) | `ui/teach_prompt.gd:54` |

Notes on the table:

- The sweep is lexical, so some `oracle` hits may be log or error text rather
  than screen text (`floors/floor_loader.gd`, `net/conversation_client.gd`,
  `scenes/conversation_flow.gd`). They sit in the baseline and A3 (#1080) settles
  each. `net/skill_ledger.gd:247` is a factored-out log line (`trim_log_line`),
  the one hit read as log text for certain.

## Replacement wordings

Each row is a string a screen carries today and the plain wording that replaces
it. The rewriting itself is A3 (#1080), not this change.

| Where | Today | Say |
| --- | --- | --- |
| `ui/level_up_screen.gd:437` | `%d reward(s) waiting` | %d skill pick(s) waiting |
| `run/run_state.gd:872` | `Choose %d level-up reward(s)` | Pick %d new skill(s) |
| `ui/build_screen.gd:52` | `%d point(s)` | %d upgrade point(s) |
| `ui/run_event_screen.gd:173` | `%d build point(s)` | %d upgrade point(s) |
| `ui/origin_screen.gd:209` | `Backspace goes back to the body.` | Backspace goes back to your leaning. |
| `ui/origin_screen.gd:242` | `We have nothing of yours to read yet. Take the shape of a body one of us had.` | There is nothing of yours to read yet. Choose a leaning to start with. |
| `ui/origin_screen.gd:253` | `Step 1 of 2   •   the body` | Step 1 of 2   •   your leaning |
| `ui/origin_screen.gd:244` | `And one figure, still carrying the name of whoever made it. It is not yours. Use it until it is.` | And one skill to start with, still carrying the name of whoever made it. It is not yours. Use it until it is. |
| `ui/origin_screen.gd:255` | `Step 2 of 2   •   the figure   •   %s` | Step 2 of 2   •   your starting skill   •   %s |
| `run/run_armed.gd:28` | `This body has nothing to arm.` | Your character has nothing to arm. |
| `resources/social_params.gd:120` | `Your body is no longer yours` | You are no longer in control |
| `run/run_state.gd:508`, `:719` | `That player does not own this body.` | That player does not own this character. |
| `resources/social_params.gd:98` | `turning on the nearest body` | turning on the nearest enemy |
| `ui/battle_action_menu.gd:137` | `TURN %d  •  ...` (the shared counter) | ROUND %d  •  ... |
| `ui/teach_prompt.gd:54` | `%s can be taught — press T` | %s can teach you — Talk [T] |
| `run/run_upgrades.gd:105` | `Everything is already at its current ceiling.` | Everything is already at its max level. |
| `run/run_upgrades.gd:171` | `Every run upgrade is already at its ceiling.` | Every run upgrade is already at its max level. |
| `ui/downed_panel.gd:193`, `:501`, `combat/downed_result.gd:97`, `ui/touch_controls.gd:100` | `ceiling` (the downed payer) | max HP |

## Caps

"Ceiling" has two senses. The sweep keeps one retired id and one baseline row
per file for both; the glossary gives each its own word. The split was settled
in the operator's resolution round 3. The upgrade cap's word, "max level", is
PROPOSED and the operator settles it when approving the word list.

| Sense | Plain word | Where | Say |
| --- | --- | --- | --- |
| the downed payer, which spends `hp_max` | max HP | `ui/downed_panel.gd:193`, `:501`, `combat/downed_result.gd:97`, `ui/touch_controls.gd:100` | Paying with max HP |
| the run-upgrade cap (`"level": RunState.MAX_UPGRADE_LEVEL`) | max level (PROPOSED) | `run/run_upgrades.gd:105`, `:171` | Everything is already at its max level. |

The contract prose (D-SACRIFICE, D-DEATH, D-MEDITATE) calls max HP "ceiling"
(`ARCHITECTURE.md:723`). None of it prescribes screen text. The C1 restatement
(#1089) can reword it.

## Downed answers

One row per answer (ids from `combat/downed_resolver.gd:16-23`, order from
`OPTIONS` at `:28`). A label has three surfaces: the panel button
(`DownedPanel._label_for`, `ui/downed_panel.gd:513-514`, which capitalises the
id), the result line (`DownedResult._LABELS`, `combat/downed_result.gd:14-19`,
used at `:49`) and the touch button (`BUTTON_LABELS`, `ui/touch_controls.gd:74`,
entries `:86-90`). No retired word appears in any of them, so every plain word
below keeps the current word. All are PROPOSED.

| Answer | Panel | Result line | Touch | Say |
| --- | --- | --- | --- | --- |
| `struggle` | Struggle (`ui/downed_panel.gd:513`) | Struggle (`combat/downed_result.gd:15`) | Struggle (`ui/touch_controls.gd:86`) | Struggle |
| `aggress` | Aggress | Aggress (`combat/downed_result.gd:16`) | Aggress (`ui/touch_controls.gd:87`) | Aggress |
| `escape` | Escape | Escape (`combat/downed_result.gd:17`) | Escape (`ui/touch_controls.gd:88`) | Escape |
| `call_out` | Call out | Call out (`combat/downed_result.gd:18`) | Call out (`ui/touch_controls.gd:89`) | Call out |
| `let_go` | Let go (`ui/downed_panel.gd:204`, drawn disabled while `_keep.can_let_go()` is false, `:205`) | none: `_LABELS` has no `let_go`, so `DownedResult.line` returns an empty line (`combat/downed_result.gd:49-51`); the run ends with `GAME_OVER_LET_GO` (`scenes/game_over_flow.gd:24`) | let go (`ui/touch_controls.gd:90`) | Let go |

- The operator may prefer a different word than "Aggress"; no retired word is
  involved.
- The three surfaces spell "call out" and "let go" three ways ("Call Out" and
  "Let Go" from `capitalize()`, "Call out" in the result line, lowercase on
  touch). The proposal is sentence case for the button and the result. Any
  unification is A3's.
- The call-out's cost reads "ember" today: see the held section below.

## Level-up wait states

The protocol keys `queued|thinking|validating` (`autoload/contract_link_checks.gd:117`)
stay. No wording names an agent.

| State | Where | Say |
| --- | --- | --- |
| queued | `ui/level_up_screen.gd:33` | Your skill offer is waiting in line. |
| thinking | `ui/level_up_screen.gd:34` | Working out your skills… |
| validating | `ui/level_up_screen.gd:35` | Checking the offer… |
| listening, explaining | `ui/level_up_screen.gd:398` | Working out your skills from how you have been playing… |
| offer ready | `ui/level_up_screen.gd:396` | These skills come from how you fought. Take one. |
| pick sent | `ui/level_up_screen.gd:28` | Saving your pick… |
| forging | `run/level_up_entries.gd:22` | Making your new skill… |
| fallback | `ui/level_up_screen.gd:399` | Skill offers are unavailable. Choose one for now. |

"Your request is waiting its turn." (`ui/level_up_screen.gd:33`) used "turn" in
a queue sense. The queue sense is retired, so "turn" means only a body's own go.

## Break states

`resources/social_params.gd:91-102`.

| State | Say |
| --- | --- |
| yield | standing still |
| flee, extract | fleeing |
| betray | turning on the nearest enemy |
| follow | following |
| default | being driven |

## Collisions read from source

The count and the readings are a reconstruction, not the survey's list.

### Body, six readings

1. The pool: `actors/body_component.gd:15` (`POOL := "body"`), `actors/body_bar.gd`.
   Kept as "body".
2. The player's own character: `run/run_armed.gd:28`,
   `resources/social_params.gd:120`, `run/run_state.gd:508`, `:719`. Say "you"
   or "your character".
3. Another actor: `resources/social_params.gd:98`. Say "enemy", "NPC" or
   "another player".
4. Origin step one, the lent shape: `ui/origin_screen.gd:209`, `:242`, `:253`
   (`OriginCatalog.leanings()`, `ui/origin_screen.gd:72`). Say "leaning". The
   contract already says "leaning" (`ARCHITECTURE.md:860`).
5. A dead player's left-behind body: class `Body` at `floors/body.gd:1`, mounted
   at `floors/corpse_ledger.gd:84`, where `body.name = "Body:%s" % actor_id` is a
   node name, not text. The label shows only a number (`floors/body.gd:69`). No
   player-facing string exists today; the word for screens is "corpse".
6. The engine's generic "any actor": the `body` parameter at
   `combat/timeline_clock.gd:71` and `combat/hazard_tick.gd:115`. It is never on
   screen.

Readings 5 and 6 have no on-screen string, which is why the sweep carries no
entry for them.

### Turn, two

The shared counter (`combat/turn_based_combat.gd:45`,
`ui/battle_action_menu.gd:137`) is "round". A body's own go is "turn" ("YOUR
TURN", `ui/battle_action_menu.gd:131`, `:260`; "Your turn.",
`ui/conversation_screen.gd:146`; "%d turns left", `ui/break_status.gd:70`). Bare
"turn" cannot be banned, hence the `turn_counter` pattern.

### The T key, three uses, one action

All three are the `talk` action bound to `KEY_T` (`game/project.godot:119-123`,
pinned by `game/tests/test_input_map.gd:17`):

1. In battle it opens the four social verbs: button "Talk [T]",
   `ui/battle_action_menu.gd:279`, handler `:182`.
2. Outside battle it starts a conversation: `actors/player_actor.gd:747`
   calling `open_conversation()` (`:852`).
3. The teach prompt advertises the same key for being taught:
   `ui/teach_prompt.gd:54` ("press T").

Also searched and not player-visible: the touch buttons carry no key letter
(`ui/touch_controls.gd:80`, `:81`); the harness maps `social_menu` to `KEY_T`
for the battle panel (`tools/play/play_driver.gd:55`); `scripts/lib/demo_banner.sh:45`
is a shell banner. `social_menu` itself is Q or the middle mouse button
(`game/project.godot:98`), a different action.

Rule: a key hint names the action first and the key in brackets (`Talk [T]`,
`Hold [H]`, `Strike [1]`). "Press K or Esc to close" (`ui/armed_screen.gd:32`)
and "Press R or click..." (`ui/game_over_screen.gd:150`) name key and action and
are left for A3. The sweep bans only the bare `press T`.

### Point, build point, reward

Three words for two concepts. The run-upgrade currency ("%d point(s)" at
`ui/build_screen.gd:52`, "%d build point(s)" at `ui/run_event_screen.gd:173`) is
**upgrade point**; the contract already says so (`ARCHITECTURE.md:862`,
`:1100-1101`). The level-up pick ("%d reward(s) waiting",
`ui/level_up_screen.gd:437`; "Choose %d level-up reward(s)",
`run/run_state.gd:872`) is **skill pick**.

### Ember, two readings (held, below)

The run's count (`ui/build_screen.gd:52`, `ui/run_event_screen.gd:173`) and the
call-out's cost (`ui/downed_panel.gd:480`, `combat/downed_result.gd:86-87`).

## Held: ember — pending D-DOWNED/D-EMBER restatement (C1 #1089)

"Ember" is **not retired and not enforced**. D-DOWNED (`ARCHITECTURE.md:741-742`)
says call out shows "ember" in its place, and D-EMBER (`:852`) keeps the word, so
only the operator's `ARCHITECTURE.md` change (RFC 0018 C1, #1089) can retire it
from screens. A3 (#1080) or C1 adds the `ember` entry to the data file together
with that restatement. The word stays the diegetic noun for card and persona
text (D-CHORUS `:365-366`, D-EMBER `:852-856`).

The proposal is one word for both readings, so no screen carries two words for
one currency: **call-out charge**.

| Reading | Where | Today | Proposed |
| --- | --- | --- | --- |
| the run's count | `ui/build_screen.gd:52`, `ui/run_event_screen.gd:173` | `%d ember(s)` | %d call-out charge(s) |
| the call-out's cost | `ui/downed_panel.gd:480` | `ember` | charge |
| the call-out's result | `combat/downed_result.gd:86-87` | `an ember` | a call-out charge |

## Standing on-screen wording

"go back" and "go on" are D-BOTTOM's choice-screen wording
(`ARCHITECTURE.md:1070`, `:1078`; strings `ui/bottom_screen.gd:32-33`). They are
standing on-screen wording that no retired entry touches, so nothing is held for
them. This holds for the patterns as written above; a later entry that matches
them is held out the way "ember" is.

World nouns left off the retired list: the RFC also names "the Descent" and
"breath" (`docs/rfcs/0018-the-plain-screen.md:73`). Neither is retired. "Breath"
has no string in `game/`; "descent" appears at `ui/bottom_screen.gd:41`, `:43`
and `floors/local_floor_generator.gd:157`, in card or world-voice text. The
operator can add either at approval.

## Effect lines, stat names and status wording

RFC 0018 A3 (#1080). Every literal an effect line, a stat name or a status state
prints lives in this section and in one code table each: `ui/condition_text.gd`
(the condition words), `ui/effects_summary.gd` (`NAMES`) and `ui/turn_status.gd`
(the states). A wording change edits the row here, its one code entry and the
pinned test literal, and nothing structural. The attributes section of the build
screen (RFC 0017 B2, #1067) reads its names from the Names table, so two screens
never name one concept differently.

### Names

| Contract name | Say |
| --- | --- |
| attr.str | Strength |
| attr.dex | Dexterity |
| attr.wis | Wisdom |
| attr.cha | Charisma |
| attr.con | Constitution |
| attr.lck | Luck |
| cost | cost |
| range | reach |
| cooldown_turns | cooldown |
| power | power |
| resource.mana.max | max mana |
| resource.body.max | max body |
| resource.hp.max | max HP |
| resource.hp.regen | HP regeneration |
| resource.will.max | max will |
| resource.will.regen | will regeneration |
| hp | HP |
| will | will |

A verb stat composes its verb: `verb.dodge.cooldown_turns` reads "dodge cooldown".
No abbreviations on any screen.

### Condition fields

| Field | Say | Unit |
| --- | --- | --- |
| hp_pct | your HP | % |
| mana_pct | your mana | % |
| exhaustion | your exhaustion state | none |
| distance | the distance to the target | pixels |
| enemies_in_range | the number of enemies in range | none |
| ms_since_last_verb | the time since your last verb | ms |
| telegraph_tier | the tier of the enemy's tell | none |
| floor | the floor number | none |
| target_kind | the target | none |
| last_verbs | your last three verbs | none |
| target_will_pct | the target's will | % |
| social_break | the target | none |
| red | the verb's red roll | none |
| infused_type | your infusion | none |
| streak | your streak | none |
| terrain | the ground under you | none |
| last_damage_type | the type of the last hit | none |
| opponents_in_reach | the number of enemies in reach | none |

The `exhaustion` leaf shows no number (D-NUMERIC, RFC 0018), so it reads through
the Words table below. An exhaustion stage is named only by its checkpoint, on the
status strip (see "The status strip" below), and never with a number. Below the
first checkpoint the strip shows an early cue, Tiring. Exhaustion rises only on a
failed red roll (D-EXHAUST); a hit taken adds none.

### Comparisons

| Op | Say |
| --- | --- |
| lt | is below |
| le | is at most |
| gt | is above |
| ge | is at least |
| eq | is |
| ne | is not |
| in | is |

### Words

| Key | Say |
| --- | --- |
| lead:when | When |
| lead:unless | Unless |
| join:all | and |
| join:any | or |
| join:list | or |
| not:nested | is not true |
| fallback | certain conditions hold |
| unknown | unknown |
| verb:any | anything |
| verb:then | then |
| last_verbs:is | were |
| terrain:is | is marked with |
| terrain:is_not | is not marked with |
| exhaustion:high | you are exhausted |
| exhaustion:low | you are not exhausted |
| target_kind:hostile | an enemy |
| target_kind:neutral | an NPC |
| target_kind:friendly | an ally |
| target_kind:none | absent |
| social_break:none | the target has not broken |
| social_break:any | the target has broken |
| red:none | the verb did not roll in the red |
| red:rolled | the verb rolled in the red |

### Clause shapes

Documentation for the walk test in `game/tests/test_effects_summary_plain.gd`.
A multiplier is a percentage change: whole percents, with one decimal only when
a whole percent would show 0%. A nested `not` reads "(X) is not true", never
"it is not the case that X".

| Shape | Say |
| --- | --- |
| add | Increases dodge cooldown by 1 turn |
| conditional | When your HP is below 30% or the target is an enemy or an NPC, increases strike power by 15% for 4 turns |
| unless | Unless the number of enemies in range is at least 3, sets HP regeneration to 12.50 while held |
| chain | Dodge chains into strike within 1 turn |
| convert | Turns will into HP at a rate of 0.35 |
| aura | When the tier of the enemy's tell is at least 2, makes every enemy and NPC within 120 pixels 0.30 more hostile |
| attribute | Increases Constitution by 4 while held |
| multiplier | Increases strike power by 5% |
| per-turn | Increases strike power by 15% for 100 turns |

### Status states

The battle bar and the touch status line read the same states (R4). The battle
bar adds `ROUND n` and the target; the touch line does not, for phone width.

| State | Say |
| --- | --- |
| wait | ENEMY RESPONSE  •  wait |
| away | AWAY  •  act to rejoin |
| incoming | INCOMING STRIKE ×%d  •  answer the tell |
| your turn | YOUR TURN  •  choose an action |
| round | ROUND %d |
| separator | • |

## Fire preview wording

#1172. The battle bar's one preview line says why a held skill did not fire, for the local
player's own skills only (D-SELF). The first skill that will not fire shows as
`name: reason`, then `+N more` when others follow; the tooltip lists every one. The touch status
line carries the same first reason and count, without the verb. Hold hides all of it.

"pattern" and "motif" stay retired, so the screen says "trigger". A reason that names a verb adds
`, needs <verb>` after `trigger not met yet`, only when exactly one verb would complete the
trigger. It never says the skill fires at once.

#1190. The full form above stays wherever the whole line fits. When it would not, the line
switches to the short words below, and the count leads its segment: `+N · name: short`. If that
still does not fit after `fires:`, the segment moves to the front, so a clip can only cut the
`fires:` part, never the count or the reason. One reason carries no count. The tooltip always
lists every reason in the full form. Touch has no tooltip and no verb, so its not-yet reason
reads `not yet`, never `needs <verb>`.

| Key | Say |
| --- | --- |
| not_armed | not armed |
| no_mana | not enough mana |
| next_turn | fires next turn |
| not_yet | trigger not met yet |
| needs | , needs %s |
| row | %s: %s |
| more | +%d more |
| separator | • |
| short_not_armed | unarmed |
| short_no_mana | no mana |
| short_next_turn | next turn |
| short_not_yet | not yet |
| short_needs | needs %s |
| count | +%d |
| count_sep | · |

## The clash

> **PROPOSED**, with the rest of this file: the operator approves these words on
> the pull request.

RFC 0020 B4 (#1222). When an enemy or NPC answers a strike, one word floats over
it: what it did. When it counters, a second word floats over the striker: what the
counter cost, one row higher so two bodies side by side do not print one word over
the other. A player's own chosen dodge or block gets no word. No odds, rate or
pressure is shown.

While observe's window runs, an enemy whose three base rates are not all equal also
shows the reaction it leans to, above its weakness when it has one.

The words over a body live in `ui/clash_words.gd` (`WORDS`), the lean phrases in
`actors/weakness_readout.gd` (`lean_text_for`), and `clash_words` in
`game/tests/fixtures/plain_words.json` lists them all;
`game/tests/test_plain_words.gd` holds the three alike. The
opening a player's own dodge or parry leaves is a row of the status strip below.

| Key | Say |
| --- | --- |
| `dodge` | Dodged |
| `block` | Blocked |
| `counter` | Countered |
| `turned` | Turned |
| `stumble` | Stumbled |
| `chip` | Hurt |
| `backlash` | Backlash |
| `lean_dodge` | leans to dodge |
| `lean_block` | leans to block |
| `lean_counter` | leans to counter |

## Ranks and builds

> **PROPOSED**, with the rest of this file: the operator approves these words on
> the pull request.

RFC 0021 B4 (#1290). A ranked enemy is drawn larger and carries one word at its
lower right corner, before any fight. The word gives way while a blow's own word or
number crosses it. A plain one, the boss and the bravest carry no word. A unique's
own name shows where the bravest's does: the target line and the break banner.

While observe's window runs, an enemy also shows what its rank bought it, one word
a purchase, in order, repeats kept (`fast, fast, crushing`), above what it leans to
and its weakness. No points, rate or pressure is shown.

The words live in `ui/rank_look.gd` (`RANK_WORDS`, `SPEND_WORDS`), and `rank_words`
in `game/tests/fixtures/plain_words.json` lists them all;
`game/tests/test_plain_words.gd` holds the three alike.

| Key | Say |
| --- | --- |
| `heavy` | Heavy |
| `rare` | Rare |
| `unique` | Unique |
| `might` | strong |
| `speed` | fast |
| `guard` | tough |
| `big_blow` | crushing |

## The status strip

> **PROPOSED**, with the rest of this file: the operator approves these words on
> the pull request.

RFC 0018 H2 (#1085). The status strip is the last row of the pool panel, on the
local player's own screen only (D-SELF). It has one entry per state the player's
character is in. An entry shows its name, then its turns left where it has them
(`2 turns left`, `1 turn left`), and opens to its effect line on hover, on the
`V` key, or on a tap. At most four entries show; the rest read `+N more`. A short
callout under the rows shows the begins line of a state that just started, and
`Streak ended: <verb>` when a streak ends.

Every literal lives in this table and in one code table, `ui/status_readout.gd`
(`NAMES`); `game/tests/test_status_readout.gd` reads this table back against it,
row for row. In the Begins and Effect columns `%s` is a verb or an attribute name
and `%d%%` is the streak's discount, both filled in when the line is shown. An
exhaustion checkpoint shows its name and nothing else: no stage number and no
percent (D-NUMERIC). Below woozy, the early cue Tiring shows instead, and woozy
replaces it. Each exhaustion entry names its cause, a failed red roll, and says
how to recover: a checkpoint's effect line reads its effect, then the cause, then
the recovery, and Tiring's reads the cause and the recovery alone. An exhaustion
callout fires only when exhaustion rises, never when meditation or death lowers
it, so falling back from woozy into Tiring shows the entry with no callout. A streak reads `Streak, <verb> ×<n>`, the plain repeat
count. The regeneration names are the words the Names table above already fixes.

| Key | Say | Begins | Effect |
| --- | --- | --- | --- |
| `will_break` | Will broken | Your will broke | %s, %s. |
| `backlash:panel_shuffle` | Scrambled panel | Backlash: scrambled panel | Backlash: the verbs on your panel are shuffled. |
| `backlash:verb_substitute` | Wrong verb | Backlash: wrong verb | Backlash: %s comes out as %s. |
| `backlash:aim_drift` | Wide aim | Backlash: wide aim | Backlash: your aim drifts off target. |
| `bodily_harm` | Bodily harm | Bodily harm: failed red roll | A failed red roll can hurt you. Failed red rolls tire you. Meditate to recover. |
| `dark_energy` | Dark energy | Dark energy: failed red roll | A red verb can backfire. Failed red rolls tire you. Meditate to recover. |
| `steeper_odds` | Steeper odds | Steeper odds: failed red roll | Red rolls are harder to pass. Failed red rolls tire you. Meditate to recover. |
| `woozy` | Woozy | Woozy: failed red roll | Your next action recovers slower. Failed red rolls tire you. Meditate to recover. |
| `tiring` | Tiring | Tiring: failed red roll | Failed red rolls tire you. Meditate to recover. |
| `rider:heat` | Heat | Heat: %s lowered | A heat blow lowered your %s. |
| `rider:chill` | Chill | Chill: %s lowered | A chill blow lowered your %s. |
| `rider:shock` | Shock | Shock: slowed | A shock blow slowed you. |
| `opening` | Opening | Opening: strike back | Your next strike on the enemy you answered cannot be dodged, blocked or countered. |
| `streak` | Streak | Streak: %s | Each repeat of %s costs %d%% less. |
| `chain` | Chain open | Chain open: %s | %s after %s costs less. |
| `regen:hp` | HP regeneration | HP regeneration begins | Restores HP on each turn you take. |
| `regen:will` | will regeneration | will regeneration begins | Restores will on each turn you take. |
| `scar` | Scarred | Scarred: max HP lowered | Your scars cut max HP for this run. |

Aura and convert have no entry. Both act at the moment a skill fires or inside
one resolution, so there is no standing state with turns left to show. An open
chain and a running regeneration last across turns, so each has one.

On a short screen, or in a fight with the battle bar docked, the strip has less
room, so it shows the same names in a smaller form and never rescales the panel.
Each state takes one line, as many as fit, and a last line reads `+N more`. When
not even one state and that line fit, the strip is one summary line: the most
urgent name and `+N more`, or `N states` (`1 state`) when that would run long.
Tapping or clicking `+N more`, the summary line or a compact state opens a list of
every state, one per line, most urgent first, with `N states` as its header. The
words are unchanged: the list shows each name with its turns left, and the open
state adds its effect line under itself.
