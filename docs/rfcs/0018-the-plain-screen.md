# RFC 0018 — The plain screen

**Status:** filed — milestone [v0.15.0](https://github.com/mattwwarren/isekai/milestone/16) filed, issues #1071–#1089, with #1042 pulled in

## Summary

D-CARD says the world speaks on the card and the game speaks on the screen. The
card is specified down to its flicker. The screen is specified only as "visibly
UI", and nothing owns how it looks. So every surface chose for itself: nine
panel colours, three accents, seven button heights, five yellows, a red that
means five things, and Godot's default buttons on top. No skill, status, motif
or verb has a visual identity, and one invented ability is called four different
things on four screens.

This RFC gives the screen one language. Five rules, each chosen by the operator
from named alternatives: the player's own body is instrumented and every other
body is read; a skill's icon is composed from thirteen verb marks, never drawn;
the marks are movement notation in thin strokes; hue belongs to the pools and to
nothing else; and every screen speaks plain game words, one word per concept.

The first block ships the foundation and the player's own HUD: one token set,
two fonts, the thirteen marks, the sigil composer, a glossary, and an instrument
panel with numeric pools, a named status strip and a skill row that lights when
a skill fires. It is the design that #1042 asks for. Disposition as fill style,
type textures on bodies, the invisible concepts and the viewer follow in a
second block and are not ticketed here.

## Motivation

From a survey of the tree at `45b589eb` (six read-only passes: game UI, viewer,
contract, committed captures, a player-concept inventory, and the operator's own
words in past sessions):

- `game/` holds no image, font, shader or theme file outside `addons/`. Colour is a literal in 59 non-test files. Nine of the 26 scripts in `game/ui/` extend `ModalFrame`; the rest build their own panel.
- Red `c0392b` is the HP bar, the hostile will tint, intimidate, the wind-up outline, the strike number and the landed arc (`game/actors/actor.gd:20`, `game/resources/feedback_params.gd:200`). Hostile bodies are a second red (`game/actors/actor.gd:13`).
- Only the four social verbs have a colour (`game/resources/feedback_params.gd:199-202`). Nine verbs, shock, every motif, every skill and every status have no mark at all. The mana bar takes the engine's default colour.
- A player meets about 35 concepts in the first minutes and about 93 in all. About 18 leave no trace on screen: backlash, momentum, cooldowns, calm, hazard cells, a hostile's blow type, and the trigger that makes a skill fire.
- One ability is "skill", "rite", "reward" and "the things it named". Its trigger is "motif", "figure" or "the Pattern", and is shown nowhere in the game. "Body" has six meanings and the `T` key three.
- The card is specified as serif type (D-CARD); `game/ui/intro_sequence.gd:36` sets a size and no font. Raw ids reach the player: `target: enemy:husk_2` (`game/ui/battle_action_menu.gd:130`) and warp keys (`game/ui/warp_menu.gd:63`).
- The viewer is the unmodified template around a default React Flow canvas. It renders no effect, cost, trigger or fusion, and still types a cost as `stamina` (`viewer/src/api/types.ts:23`).

The operator's words, from playtests:

- "I got a really cool skill and I don't know if I used it or not."
- "The skills activate but I don't really know I'm using them or how to switch between them."
- "why was I also vibrating just then? ... do we need status tracking in the corner instead of just bars over the PC?"
- "we also really, seriously need to kill the garbo UX around HP/mana/etc, especially when you exceed a limit and take a debuff as a result. I'm thinking this is more MMO-ish than 'show over tell'" (#1042).

RFC 0016 and RFC 0017 both place a screen "reachable from the HUD". There is no
HUD in the code: the only always-on gauges are 26 by 4 pixel bars over each
body. This RFC supplies it.

## Design

### Epic I — One screen language

Every screen draws from one token set: a palette, a type scale, a spacing scale,
and fixed panel and button sizes, held in one Godot theme and one constants
script. `ModalFrame` reads the tokens, and the surfaces that build their own
panel move onto it or onto the same tokens. Two font files enter the repo, both
under an open licence: a sans for every screen and a serif for the card, which
makes the card match D-CARD for the first time.

Hue is owned by the pools. HP, will, mana and body each have one hue, used for
that pool's bar and for anything that spends or hits that pool: a cost chip, a
damage number, a refusal flash. Everything else is ink on slate. This block
applies the rule to the player's HUD, to costs and to numbers. Bodies keep their
current disposition colours until the second block replaces them with fill
style, so a hostile and the HP bar are both still red when this block ships.
That is known and accepted.

Every screen speaks plain game words: skill, trigger, max HP, enemy. World nouns
(rite, figure, the Descent, breath) live only on cards and in a persona's
speech, which sharpens D-CARD's line. A glossary fixes one word per concept and
a test fails when a player-facing string uses a word the glossary retires. Raw
ids leave the screen, and effect lines stop reading as code.

### Epic II — The thirteen marks and the sigil

Each of the thirteen verbs gets one mark: a short stroke figure in the manner of
fencing or dance notation, showing how a body moves. The marks are data in
`contract/`, a list of strokes per verb with a fixture, so the game today and
the viewer later draw the same thing and drift fails CI. Nothing is an image
file.

A skill's icon is a sigil composed from its trigger: the marks of the verbs the
player performed to earn it, in order, inside a frame whose shape names the
effect form (simple, chain, convert, aura, shape). Count and condition triggers
carry a modifier mark. A trigger with no verb sequence to read gets one fallback
mark. A verb mark never stands alone in a skill's place, because the Thirteen
are never presented as skills (D-TRUTH).

The marks must read at phone size, and if they do not the rule above them fails.
So the first ticket is a proof, built to be thrown away: draw all thirteen in
Godot, capture frames at the smallest size the HUD will use, and the operator
judges them before anything is planned on top.

### Epic III — The instrument panel

The player's own body gets a persistent panel, on desktop and touch. It carries
the four pools as labelled bars with current and maximum numbers, in the pool
hues. It carries a status strip: one named entry per state the body is in
(exhaustion checkpoints, riders, a break, a backlash, a streak, a living form),
each with its remaining turns where it has any, and each expandable by tap or
hover to say what it does and what caused it. Crossing a limit is announced in
words on the panel, not only by a tint. It carries a skill row: the sigil of
each held skill with its mana cost, which lights when the skill fires.

Every other body stays as it is, read from its bars, its tells and its colour.
Observe is what reads more. That keeps observe worth a turn (D-SOCIAL), and
whether observe should open a hostile's status strip is left to the second
block.

The panel is where RFC 0016's Armed screen and RFC 0017's stat screen are
reached from. The skill row shows held skills now and shows the armed set once
RFC 0016 B1 has merged.

## Phasing

| Wave | Track A (language) | Track B (marks) | Track C (panel) |
|------|--------------------|-----------------|-----------------|
| 0 (seams) | S2 — tokens and fonts · S3 — the glossary | P1 — the legibility proof | — |
| 1 | A1 — ModalFrame screens · A2 — bespoke surfaces · A3 — plain words · A4 — the card's serif | S1 — mark data in the contract | H1 — the pools |
| 2 | — | B1 — the mark renderer · B2 — the sigil | H2 — the status strip · H4 — pool hue on costs and numbers |
| 3 | — | — | H3 — the skill row |
| 4 | E1 — playtest · C1 — ARCHITECTURE.md | — | — |

P1 is a gate: S1, B1, B2 and H3 do not start until the operator has judged its
captures. A1 and H4 edit files that RFC 0016 B2/B3 (#1028, #1029) and RFC 0017
B1/B2 (#1067 and the skill offer) also edit; see the orchestrator brief.

## Resolved decisions

- **D-SELF — The player's own body is instrumented; every other body is read.** The local player's body has a persistent panel showing its pools, its named states and its held skills. No other body gains a panel, a name plate or a status row in this RFC; a body is read from its bars, its tells and what observe reveals. Draft RFC 0005's D-SHOW ("hide what is inside you") is reversed for the player's own body and stands for every other.
- **D-NUMERIC — Pools show current and maximum as numbers; hidden states show as names.** HP, will, mana and body are labelled bars with numbers on the player's panel (#1042). Exhaustion, calm and any state the engine keeps as an internal scale are shown as a named entry on the status strip, never as that scale's number.
- **D-MARKS — Thirteen verb marks, held as data in the contract.** Each verb in D-VERBS has one mark, a list of strokes in `contract/`, with a fixture both clients must draw from. A mark is never an image file. No fourteenth mark is added for anything that is not one of the Thirteen; modifier marks for count and condition are a separate, closed set.
- **D-SIGIL — A skill's icon is composed from its trigger, never drawn or chosen.** A sigil is the marks of the skill's trigger verbs in order, a frame naming its effect form, and a modifier mark for a count or a condition. A trigger with no verb sequence gets one fallback mark. The model fills no icon field (D-SCHEMA unchanged). A verb mark never stands alone where a skill is shown (D-TRUTH).
- **D-POOLHUE — Hue belongs to the pools.** HP, will, mana and body each own one hue, used for the pool's bar and for whatever spends or hits it. Damage types are told apart by stroke texture and disposition by fill style, never by hue; both land in the second block, and until then bodies keep their current colours. The four social verb colours are retired in favour of the will hue and the verb's mark.
- **D-PLAIN — Every screen speaks plain words, one word per concept.** Screens and the viewer say skill, trigger, max HP and enemy. World nouns appear only on a card (D-CARD) and in a persona's speech. A glossary in the repo fixes the word for each concept, and a test fails on a retired word in a player-facing string. No status line names an agent that writes the player's options; it describes the state (D-CHORUS).
- **D-TOKENS — One token set for every screen.** Colour, type size, spacing, panel and button sizes come from one theme and one constants script. A colour or size literal in a screen script is a defect. The viewer adopts the same values in the second block.
- **D-TYPEFACE — Two open-licence fonts; D-SCOPE's "art" means illustration.** One sans for screens and one serif for the card are committed with their licences. They are the first asset files in `game/`. D-SCOPE's exclusion of art is read as illustrated assets (sprites, portraits, textures, icons as images); type and marks drawn from data are inside scope.
- **D-PROOF — The marks are proven legible before anything is built on them.** P1's captures are judged by the operator. If the marks do not read at the HUD's smallest size, D-MARKS and D-SIGIL are reopened before S1 starts.

## Tickets

### P1 — Game: prove the thirteen marks read at phone size

- **Epic:** II
- **Wave:** 0
- **Sprint:** 1
- **Depends on:** none
- **Context:** A throwaway scene under `game/tools/` draws a first draft of all thirteen verb marks, the count and condition modifier marks and three composed sigils as `_draw()` strokes at 16, 24 and 32 px on the slate ground, and is captured as frames per the playtest runbook; nothing in it is kept, and the operator judges the captures before S1 starts.
- **Scope:** D-MARKS, D-SIGIL, D-PROOF
- **Acceptance:**
  - A dated report in `docs/playtests/` holds captures of every mark at 16, 24 and 32 px at the 1152 px reference width and at a phone viewport, with a non-zero frame count confirmed.
  - The report states, per mark, which other mark it is most easily mistaken for at 16 px.
  - The scene and its script are labelled throwaway and are referenced by no shipped scene.
  - The ticket closes only on the operator's verdict, recorded in the report: marks accepted, marks to redraw, or D-MARKS reopened.

### S2 — Game: one token set, one theme, two fonts

- **Epic:** I
- **Wave:** 0
- **Sprint:** 1
- **Depends on:** none
- **Context:** Add a constants script and a Godot theme resource holding the palette (slate grounds, ink, muted ink, the four pool hues with their tracks, one alarm), a type scale, a spacing scale and fixed panel and button sizes, commit one open-licence sans and one open-licence serif with their licence files, set the theme project-wide, and make `game/ui/modal_frame.gd` read its backdrop and panel colour from the tokens instead of `DEFAULT_BACKDROP` and `DEFAULT_PANEL_COLOR`.
- **Scope:** D-TOKENS, D-TYPEFACE, D-POOLHUE
- **Acceptance:**
  - A single script defines every token and a single theme resource is set as the project theme; default Godot buttons, line edits and progress bars render in the theme.
  - Both font files are committed with their licence text, and the type scale has no more than six sizes.
  - The four pool hues each pass a stated contrast ratio against the panel ground, and the mana bar has an explicit hue.
  - `ModalFrame` holds no colour literal, and every screen that extends it still passes its existing suite.
  - A gdUnit4 test fails when a `Color(` literal appears in a script under `game/ui/` outside the token script.

### S3 — Docs and game: the plain-word glossary and its test

- **Epic:** I
- **Wave:** 0
- **Sprint:** 1
- **Depends on:** none
- **Context:** Write a glossary under `docs/` that fixes one plain word for each concept in the survey's inventory (the ability, its trigger, the four pools, max HP, the hostile, the non-hostile, each downed answer, each break state, the currencies, the turn and a body's own turn, the level-up states) and lists the words it retires from screens, and add a data file plus a gdUnit4 sweep that fails when a player-facing string in `game/` uses a retired word.
- **Scope:** D-PLAIN
- **Acceptance:**
  - The glossary names one word per concept and resolves each collision the survey found: the six uses of "body", the two of "turn", the two of "ember", the three of `T`, and "point", "build point" and "reward".
  - The glossary gives the wording for the level-up wait states without naming an agent.
  - The retired-word list is data the sweep reads, and the sweep runs in `scripts/game-tests.sh`.
  - The sweep exempts card text and persona text by an explicit allow-list of files, and the allow-list is in the same data file.
  - The operator has approved the word list on the pull request before it merges.

### S1 — Contract: the verb marks as data

- **Epic:** II
- **Wave:** 1
- **Sprint:** 2
- **Depends on:** P1
- **Context:** Add a schema and a shipped document under `contract/` giving each of the thirteen verbs in `contract/schema/common.json` a mark as an ordered list of strokes on a unit square, plus the closed set of modifier marks and the fallback mark, with a golden fixture and a validation step in the contract job, and document it in `contract/README.md`.
- **Scope:** D-MARKS
- **Acceptance:**
  - The shipped document has exactly one mark per verb in the verb enum, and validation fails if a verb is missing or an unknown key is present.
  - Stroke kinds are a closed enum (line, arc, dot) with coordinates in the unit square.
  - The contract job validates the document and the fixture, and the game's contract loader round-trips the fixture.
  - `contract/README.md` states that a mark is drawn from this data by every client and is never an image.

### A1 — Game: the ModalFrame screens draw from the tokens

- **Epic:** I
- **Wave:** 1
- **Sprint:** 2
- **Depends on:** S2
- **Context:** The nine screens that extend `ModalFrame` (level-up, game over, run event, origin, bottom, account, conversation, join and the battle bar) each declare their own backdrop, panel, accent, muted colour, title size and button height; replace every one with a token and delete the local constants, including the three different `ACCENT` values.
- **Scope:** D-TOKENS
- **Acceptance:**
  - No script under `game/ui/` that extends `ModalFrame` declares a colour, a font size or a button height of its own.
  - Titles use one size and one accent across all nine screens, and the game-over screen keeps its distinct ground only through a named token.
  - Before and after captures of each screen are attached to the pull request.
  - Every existing suite for these screens passes unchanged in what it asserts about behaviour.

### A2 — Game: the bespoke surfaces draw from the tokens

- **Epic:** I
- **Wave:** 1
- **Sprint:** 2
- **Depends on:** S2
- **Context:** The build screen, downed panel, turn strip, break status, teach prompt, warp menu, death overlay, connection status, floor signs and touch controls build their own panels and labels with local colours and sizes; move each onto the tokens, give the warp menu a panel and a title, and put any new code for `game/ui/touch_controls.gd` in a new file because it is 988 lines against gdlint's 1000-line cap.
- **Scope:** D-TOKENS
- **Acceptance:**
  - None of the listed scripts declares a colour or font-size literal.
  - The downed panel keeps a distinct ground through a named token.
  - The warp menu has a panel and a title in the theme.
  - `game/ui/touch_controls.gd` does not grow, and both gdlint passes are clean.

### A3 — Game: plain words on every screen, no raw ids, readable effect lines

- **Epic:** I
- **Wave:** 1
- **Sprint:** 2
- **Depends on:** S3
- **Context:** Apply the S3 glossary to every player-facing string, replace `target: <actor_id>` on the battle bar with the target's name (taking #1044's wording for that line if it has merged, and changing it here only if it has not) and the raw checkpoint keys on the warp menu with names, show archetype names as words rather than slugs, make verb capitalisation and status separators the same on desktop and touch, and rewrite `game/ui/effects_summary.gd` so a clause reads as a sentence instead of a target path, an operator and a bracketed condition.
- **Scope:** D-PLAIN
- **Acceptance:**
  - The S3 sweep passes with no exemptions beyond its card and persona allow-list.
  - No player-facing string contains an actor id, a checkpoint key or a hyphenated archetype slug, checked by a test.
  - Every effect form and every condition field in `contract/schema/common.json` has a plain rendering, checked by a test that walks the shipped fixtures.
  - The origin screen speaks in the plain register with no "we", and the downed panel says max HP where it said ceiling.
  - The desktop battle bar and the touch status line use the same wording for the same state.

### A4 — Game: the card is set in serif

- **Epic:** I
- **Wave:** 1
- **Sprint:** 2
- **Depends on:** S2
- **Context:** `game/ui/intro_sequence.gd` draws the opening cards, the taunt and the offline card in the default sans with no tracking, while D-CARD specifies serif type; set the card in the S2 serif with wide letter spacing and leave its timing, iris and flicker as they are.
- **Scope:** D-TYPEFACE
- **Acceptance:**
  - Every card drawn by `IntroSequence` uses the serif token with letter spacing set, and no other surface uses the serif.
  - A 400-character taunt still wraps inside the existing margin at 1152 px and at a phone viewport, shown in captures.
  - The existing intro and taunt suites pass.

### H1 — Game: the player's panel shows the four pools as numbers

- **Epic:** III
- **Wave:** 1
- **Sprint:** 2
- **Depends on:** S2
- **Context:** Add a persistent panel for the local player only, attached in `game/actors/player_local_surfaces.gd`, showing HP, will, mana and body as labelled bars in the pool hues with current and maximum numbers, on desktop and touch, scaled by `game/ui/ui_scale.gd`, and state in the panel's own words when a pool is past empty (the red) rather than only tinting the body.
- **Scope:** D-SELF, D-NUMERIC, D-POOLHUE
- **Acceptance:**
  - The panel is visible in and out of a fight for the local body and is never created for a remote or non-player body.
  - Each of the four pools shows a label, a bar in its hue and current and maximum as integers, and updates on the frame the pool changes.
  - A pool below zero shows its deficit and a named line on the panel.
  - The panel does not cover the battle bar, the turn strip or the touch controls at 1152 px or at a phone viewport, shown in captures.
  - The bars over the player's own body are removed or reduced so the same number is not shown twice.

### B1 — Game: the mark renderer

- **Epic:** II
- **Wave:** 2
- **Sprint:** 3
- **Depends on:** S1, S2
- **Context:** Add one control that draws a verb mark from the S1 contract data with `_draw()` at any size in the ink token, with a stroke width that scales with size, and use it on the battle bar's verb buttons and the touch verb buttons beside their labels.
- **Scope:** D-MARKS
- **Acceptance:**
  - The control draws all thirteen marks and every modifier mark from the contract document with no per-verb drawing code.
  - A test fails if a verb in the enum has no mark the control can draw.
  - Battle bar and touch buttons show the mark and the word together, and a mark is never shown alone where a skill is listed.
  - Captures at 16, 24 and 32 px match P1's accepted drawings.

### B2 — Game: the sigil composer

- **Epic:** II
- **Wave:** 2
- **Sprint:** 3
- **Depends on:** B1
- **Context:** Add a function that reads a skill document's trigger and effects and returns a sigil (the trigger's verb marks in order, a count or condition modifier where the trigger has one, a frame for the effect form, and the fallback mark for a trigger with no verb sequence), and show it beside each skill on the build screen and on each skill card in the level-up or skill offer menu.
- **Scope:** D-SIGIL
- **Acceptance:**
  - Each of the ten shipped motifs in `contract/motifs/shipped.json` composes to a distinct sigil, checked by a test.
  - Each of the five effect forms has its own frame, and a skill with several effects uses the frame of its first.
  - A skill whose trigger cannot be resolved to verbs shows the fallback mark and never an empty frame.
  - The composer reads only the skill document and the motif catalogue and makes no request to the oracle.
  - The build screen and the menu show sigil, name, cost and effect line in the same order.

### H2 — Game: the status strip

- **Epic:** III
- **Wave:** 2
- **Sprint:** 3
- **Depends on:** H1, A3
- **Context:** Add a row to the player's panel with one named entry per state the body is in (each exhaustion checkpoint, a heat or chill or shock rider, a will break and its state, an active backlash, a momentum streak, a living form, a scar) with remaining turns where the state has them, each expandable by tap or hover to a line saying what it does and what caused it, and show a short callout when a state begins; the momentum streak is authority-only today (`game/actors/verb_momentum_component.gd:14`), so replicate it to the owning peer only so a remote player's panel can show it.
- **Scope:** D-SELF, D-NUMERIC, D-PLAIN
- **Acceptance:**
  - Every state listed has an entry with a glossary name, and a test walks each one on and off.
  - A remote player's own client shows its streak, the verb it applies to and a callout when it resets, and no client receives another body's streak.
  - Exhaustion appears as its checkpoint's name and never as a number from 0 to 100.
  - An active backlash names which of the three kinds it is and how many turns remain.
  - Expanding an entry works by tap on touch and by hover or key on desktop.
  - The strip shows at most a fixed number of entries and a count of the rest, and does not overflow at a phone viewport.

### H4 — Game: pool hue on costs and numbers

- **Epic:** III
- **Wave:** 2
- **Sprint:** 3
- **Depends on:** S2, B1
- **Context:** Show each verb's cost on its battle bar and touch button as a chip in the hue of the pool it draws from, colour floating damage numbers by the pool they hit, colour a refusal flash by the pool that was short, and retire the four social verb colours in `game/resources/feedback_params.gd` so a social ring and banner take the will hue and are told apart by the verb's mark.
- **Scope:** D-POOLHUE
- **Acceptance:**
  - Every verb button that has a cost shows it with the pool's hue and the number, and a verb on cooldown shows its remaining turns.
  - A verb whose cost a momentum streak discounts shows the discounted cost.
  - Damage numbers use the HP hue for HP and the will hue for will, and no other hue.
  - `social_persuade_color`, `social_intimidate_color`, `social_deceive_color` and `social_soothe_color` are deleted and nothing reads them.
  - A social ring carries the verb's mark, shown in captures of all four verbs.
  - Body disposition colours are unchanged by this ticket.

### H3 — Game: the skill row lights when a skill fires

- **Epic:** III
- **Wave:** 3
- **Sprint:** 4
- **Depends on:** B2, H1
- **Context:** Add a row to the player's panel showing the sigil and mana cost of each skill that can fire (every held skill, or the armed set once RFC 0016 B1 has merged), light the sigil on the frame its skill fires, dim one the mana pool cannot carry, and make the row the entry point to the build screen and, where they exist, the Armed screen and the stat screen.
- **Scope:** D-SELF, D-SIGIL, D-POOLHUE
- **Acceptance:**
  - Each skill that can fire shows its sigil and cost, and the row reads the same source the effect interpreter fires from.
  - A firing skill's sigil lights for a fixed presentation time, and a press that fires several lights each of them.
  - A skill the mana pool cannot carry is dimmed and a tap or hover says why.
  - The row holds the number of skills D-HELDCAP allows at floor 10 without scrolling at a phone viewport.
  - The row opens the build screen on desktop and touch, and the existing floating fire line is removed or kept by a stated reason in the pull request.

### E1 — Docs: playtest the plain screen

- **Epic:** none
- **Wave:** 4
- **Sprint:** 5
- **Depends on:** A1, A2, A3, A4, B1, B2, H1, H2, H3, H4
- **Context:** The operator plays a live run with the panel, the marks and the plain words in place, and a dated report in `docs/playtests/` records with captures whether the operator could tell that a skill fired, which state the body was in and why, what each press would cost, and whether a hostile and the HP bar sharing red caused a misread.
- **Scope:** D-SELF, D-SIGIL, D-POOLHUE, D-PLAIN
- **Acceptance:**
  - The report has captures of the panel in a fight, out of a fight, downed and on a phone viewport.
  - The report answers each of the four questions in the context with the operator's own words.
  - The report lists every mark or word the operator misread, and a ticket is filed for each.
  - The report states whether the second block (fill style, type textures, the viewer) should start as designed or be redesigned.

### C1 — Docs: carry these decisions into ARCHITECTURE.md

- **Epic:** none
- **Wave:** 4
- **Sprint:** 5
- **Depends on:** E1
- **Context:** Restate this RFC's resolved decisions in `ARCHITECTURE.md` as they stand after E1, add this RFC to the list in its header, correct D-CARD's stale "the decay screen" example, and reword D-SCOPE's exclusion of art to the reading in D-TYPEFACE; the operator approves and merges this pull request.
- **Scope:** D-SELF, D-NUMERIC, D-MARKS, D-SIGIL, D-POOLHUE, D-PLAIN, D-TOKENS, D-TYPEFACE
- **Acceptance:**
  - Each decision kept after E1 has an entry citing this RFC, and each decision E1 changed is restated as changed.
  - D-CARD names only surfaces that exist, and D-SCOPE states what "art" excludes.
  - No agent merges the pull request and no line claims the operator's confirmation.

## References

- `ARCHITECTURE.md:398` — D-CARD; the card is specified, the screen is only "visibly UI".
- `ARCHITECTURE.md:1010` — D-VITALS; "the bars are the display", as RFC 0017's D-PLACED rewords it.
- `ARCHITECTURE.md:1167` — D-SCOPE; excludes art by name.
- `docs/rfcs/0005-the-gap-the-clock-and-the-descent.md:170` — draft D-SHOW, reversed for the player's own body.
- `docs/rfcs/0015-the-body-and-the-pour.md:201` — the corner status strip, deferred there and built here.
- `docs/rfcs/0016-the-armed-hand.md:195` — the Armed screen "reached from the HUD".
- `docs/rfcs/0017-the-one-door.md:255` — the stat screen "reachable outside combat from the HUD".
- `docs/superpowers/specs/2026-10-28-menu-system-design.md` — the `ModalFrame` design (#904) the tokens land on.
- `game/ui/modal_frame.gd:23` — default backdrop and panel colours, the one shared chassis.
- `game/resources/feedback_params.gd:199` — the four social verb colours, retired by H4.
- `game/resources/feedback_params.gd:275` — `social_color`, which returns white for nine verbs.
- `game/actors/actor.gd:13` — disposition colours; unchanged in this block.
- `game/actors/actor.gd:20` — HP and will bar colours; the mana bar has none.
- `game/actors/body_bar.gd:15` — the body pool's amber.
- `game/actors/rider_mark.gd:25` — heat and chill tints; shock has none.
- `game/resources/exhaustion_tell_params.gd:15` — the four exhaustion tints, the only display of exhaustion.
- `game/actors/player_local_surfaces.gd:39` — `attach_all`, where the panel attaches.
- `game/ui/ui_scale.gd:10` — the viewport scale the panel uses.
- `game/ui/battle_action_menu.gd:26` — the five panel verbs.
- `game/ui/battle_action_menu.gd:130` — the status line that prints an actor id.
- `game/ui/warp_menu.gd:63` — raw checkpoint keys as button text.
- `game/ui/touch_controls.gd:73` — touch labels, lowercase; the file is 988 lines.
- `game/ui/effects_summary.gd:62` — effect clauses rendered from target paths.
- `game/ui/skill_readout.gd:30` — skill notices and the fire line.
- `game/ui/level_up_screen.gd:31` — wait states that name "the oracle".
- `game/ui/origin_screen.gd:242` — the origin prompt in "we".
- `game/ui/intro_sequence.gd:36` — the card's font size, with no font set.
- `game/ui/level_up_screen.gd:23` — one of three different `ACCENT` values.
- `game/autoload/damage_numbers.gd:54` — `request_text`, the one path for floating text.
- `contract/schema/common.json:10` — the verb enum the marks key on.
- `contract/motifs/shipped.json` — the ten shipped motifs B2 must compose distinctly.
- `viewer/src/api/types.ts:23` — `stamina`, the viewer's drift; second block.

## Handoff Brief

**Authored:** 2026-11-13 at 45b589eb
**Exit:** 1 sprint block

### Decisions

- **D-1 — Split display: the self is instrumented, others are read.** Rationale: it answers "I don't know if I used it" and "why am I vibrating" without making observe worthless. Reverses at: E1.
- **D-2 — A skill's icon is composed from verb marks.** Rationale: skills are invented at runtime and the repo holds no art, and a composed sigil shows why a skill fires. Reverses at: P1, on the operator's verdict.
- **D-3 — The look is notation.** Rationale: thin strokes draw as primitives, read small, and leave the card's serif to the card. Reverses at: P1.
- **D-4 — Pools own hue.** Rationale: every press and every hit refers to a pool, while typed effects are off by default in the production oracle. Reverses at: E1.
- **D-5 — Plain words on every screen.** Rationale: the operator chose it over world nouns; it keeps D-CARD's line clean. Reverses at: never for this RFC.
- **D-6 — First block is the foundation and the player's HUD.** Rationale: it answers the playtest complaints and leaves the riskiest change, hostiles no longer red, for a block that can be tested alone. Reverses at: E1.
- **D-7 — Pools are numeric.** Rationale: #1042, the operator's words. Reverses at: never for this RFC.

### Rejected approaches

- **A full instrument panel on every body** — observe loses its reason to exist (D-SOCIAL).
- **Diegetic only, the contract as written** — leaves every playtest complaint open.
- **Effect glyphs** — two skills that raise strike power get one icon, and the icon is silent on why it fires.
- **A model-picked icon field** — rewords D-SCHEMA, changes the contract and every fixture, and the icon can lie.
- **A roguelike character-cell look** — fights momentum movement and the 2x camera, and is the least distinctive.
- **The intertitle everywhere** — collapses D-CARD's split, and serif at small sizes hurts phones.
- **Types own hue** — spends the strongest channel on a feature most runs barely see.
- **Disposition owns hue** — colour does no work in menus, sigils or the viewer.
- **World nouns on screens, or both words shown** — the operator chose plain words; doubled labels do not fit a phone.
- **Foundation only, or everything at once** — the first leaves the complaints open, the second ships the riskiest change untested.

### Evidence

- See `## References` and `## Motivation`; each reference was read at `45b589eb`. The concept counts and the operator's quotes come from the 2026-11-13 survey; the quotes are from the operator's own past sessions on this repo.

### Do not re-adjudicate

- **Cut from scope:** disposition as fill style, type textures on bodies, drawing hazard cells and a hostile's blow type, a status strip on observed bodies, the viewer rebuild, a title screen and the 異世界 display name in type. All are the second block, designed after E1.
- **Deferred:** the specific two fonts → S2's pull request, operator approves. The word list → S3's pull request, operator approves. Whether observe opens a hostile's status strip → the second block's design.
- **Exit choice:** Exit 1, because the work adds eight decisions, rewords D-SCOPE, and spans the contract and the game.

### Orchestrator brief

- **Drives:** `/sprint-buildout` on this RFC, then dispatch by wave. P1, S2 and S3 are independent and start together. A1 touches `game/ui/level_up_screen.gd` and the battle bar, which RFC 0017 B1 and RFC 0016 B3 (#1029) also edit, so A1 and H4 start after those merge or take their screens last. Screens added by #1028 and #1067 adopt the tokens in A1 if merged first, otherwise by a follow-up ticket. `game/ui/touch_controls.gd` (988 lines) is at gdlint's cap, so new behaviour goes in new files. A3 shares the battle bar's `target:` line with #1044 and the level-up wait strings with #1066 (which itself waits on #1037), so A3 runs after them or takes those lines last. #992 and #1049 also touch touch input, another reason nothing here grows `touch_controls.gd`. #1042 is answered by this RFC and closes with H1 and H2: its debuff row on hostiles is answered no by D-SELF, and momentum is a status entry, not a fifth pool. #904 is the chassis A1 and A2 build on and closes when A2 lands. #866's unlabelled glyphs belong with A3 once the operator's screenshot identifies them; its misplaced shopkeeper is floor logic and stays separate.
- **Gates:** sprint-buildout's Approve/Abort; the operator's verdict on P1 before S1; the operator's approval of the fonts (S2) and the word list (S3); the operator merges every pull request, including this RFC; E1 needs the operator at the machine; C1 is the operator's `ARCHITECTURE.md` pull request.
- **Terminal state:** the tickets merged, E1's report filed, C1 merged by the operator.

## Issues

Issues: milestone [v0.15.0 — The plain screen](https://github.com/mattwwarren/isekai/milestone/16)

- Epics: I #1071, II #1072, III #1073
- Sprint 1: P1 #1074, S2 #1075, S3 #1076
- Sprint 2: S1 #1077, A1 #1078, A2 #1079, A3 #1080, A4 #1081, H1 #1082
- Sprint 3: B1 #1083, B2 #1084, H2 #1085, H4 #1086
- Sprint 4: H3 #1087
- Sprint 5: E1 #1088, C1 #1089
- Pulled in: #1042 (closes with H1 and H2)
