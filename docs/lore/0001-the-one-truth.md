# Lore 0001 — The One Truth

**Status:** living
**Register:** terse, concrete, no irony. Silent-film intertitle, not narration.

---

## The opening

> There is but one truth. Death is infinite and impermanent.
>
> We become one to vanquish evil. What we do from now on is entirely our own.

Four claims, in order. Each one is a mechanic the game already has, said in the
world's own voice. That is the whole design rule for this document: **no lore is
invented that the engine cannot enforce, and no mechanic is left unspoken.**

| The line | The mechanic |
|---|---|
| *There is but one truth.* | The Thirteen. A fixed verb set, never extended (D-VERBS, D-GEN). |
| *Death is infinite and impermanent.* | Selective decay, embers, scars, rebirth (D-DEATH). |
| *We become one to vanquish evil.* | The Chorus: the dead persist, watch, pay, and refill the floor (D-NPC, D-CREDIT, D-MOTIF). |
| *What we do from now on is entirely our own.* | Every skill is invented from the player's own events (D-GEN). |

The interstitial is the game's thesis read aloud before the player has done
anything. It should be legible on a second run as a promise the game kept.

---

## Cosmology

### The ground this stands on

One paragraph of this world already exists and already reaches a model: the
`world_flavor` setting in `oracle/isekai_oracle/core/config.py`, emitted as the
invention prompt's `## The world` section and pinned in the recorded snapshot.

> The descent is a stack of stone floors under a city that has forgotten it.
> Light comes from lamps someone else lit. Nothing down here was built for you,
> and most of what lives here would rather be left alone than fought.
> Somewhere below, a war between good and evil has been going on since before
> anyone alive remembers, nobody has ever won it, and the only descenders who
> have ever mattered are the ones who did something worth a name.

Everything below extends that paragraph and contradicts none of it. *Lamps
someone else lit* is the Chorus before anyone named it; *a city that has
forgotten it* is why nobody above is coming; *would rather be left alone than
fought* is D-SOCIAL in one clause; *a war nobody has ever won* is the Rote and
the Chorus, stated below under [The war](#the-war). Where this document could
be read as disagreeing with `world_flavor`, `world_flavor` wins — it is the
text a model has actually been conditioned on, and every recorded fixture was
captured against it.

### The one truth

There is exactly one law below, and it is not moral. It is that a body can do
**thirteen things** and nothing else: dodge, strike, block, parry, sprint, jump,
crouch, sneak, observe, persuade, intimidate, deceive, soothe.

These are called **the Thirteen**. They are not learned and
cannot be taught, because they are not skills — they are the shape of having a
body in this place. A descender who has never moved before can already do all
thirteen, badly.

Everything else a person can do below is made out of the Thirteen, by doing
them in an order, or at a moment, or often enough that something notices.

> The Thirteen are the one truth because they are the only sentence the world
> will parse. Everything a player will ever earn is a phrase in that grammar.
> This is D-GEN stated as scripture, and it is why a model is safe to let loose
> here: it is writing inside a language, not inventing one.

### Death is infinite and impermanent

Death below does not remove. It **adds**.

A body that stops moving is not gone from the Descent; it is added to it. The
dead do not leave, do not rest, and do not accumulate anywhere a living person
can visit. They stay exactly where they fell, at the depth they reached, and
they go on watching.

There is no afterlife to reach and no number of deaths that ends a descent.
What death costs is **memory**: dying pulls attention off the things you had
learned to do, and a Rite nobody is watching anymore goes quiet. That toll is
the decay debt, and the player chooses where it lands.

> "Infinite" is the loop. "Impermanent" is the toll. Neither is a mercy: a
> descender cannot die out of the Descent, only further into it.

### We become one

**The Chorus** is the word for the dead, collectively. Never "the dead" in the
player's hearing — always *we*, because the Chorus is the voice of the
interstitial and it is speaking about itself.

Today every descender's Chorus is their own: the dead you carry are the ones who
died on your runs. That is a fact about **reach**, not about what the Chorus is.
Nothing in this cosmology partitions the dead by whose run ended them, and the
reserved ground below depends on it staying that way.

A descender is not one person. A body that walks below is carrying everyone who
died in front of it. The deeper the floor, the more of them there are, and the
more of them are **watching what you do**. That is the in-world account of every
system the oracle owns:

- **The Chorus watches.** Events are what the dead can see.
- **The Chorus sees figures.** When a living body repeats itself — three dodges
  inside two seconds, an observation followed by a demand — the Chorus notices a
  **figure** in it. (The engine calls this a motif.)
- **The Chorus names.** A figure watched long enough gets a name and a flavor
  from the people who watched it. A named figure is a **Rite**. Rites are why
  skills have names nobody chose in advance.
- **The Chorus remembers what it was watching.** A Rite records the figure it
  came from and the moments that made it — `provenance` carries the motif and
  the event ids, and names a teacher when there was one. *Which* of the dead
  were in earshot is a property of the moments rather than of the Rite: an
  Event carries an observer list, a Skill does not.
- **The Chorus pays.** An **ember** is one of the dead agreeing to absorb a
  death for you, so that nothing of yours goes quiet. Burn an ember and someone
  who died here takes the toll instead.
- **A scar** is a death nobody was willing to pay for. It does not fade
  before the run does.
- **The standing teach, under pressure.** A **standing** is anyone below still
  drawing breath — hostile, neutral, or friendly — and one whose will breaks can
  be made to hand over a figure of their own. That skill is stamped with their
  name (`provenance.taught_by`). This is the one thing on the list the Chorus
  does not do: the dead cannot teach, and a standing who does is not yet one of
  them.

> The Chorus is the reason a generative skill system is *diegetic* rather than a
> system bolted to a fiction. The model is not a designer sitting outside the
> world handing out powers. It is the dead, doing the only thing the dead can
> do: watch, and say what they saw.

### To vanquish evil

The evil below is called **the Rote**.

The Rote is not a monster and not a god. It is a shape — one shape — that wants
to be the shape of everyone. A figure is repetition that meant something; the
Rote is repetition that means nothing and wants everything. It is the oldest
thing in the Descent, and what it wants is not death, it is **agreement**: every
descender moving the same way, because a body that moves in the Rote's shape is
the Rote, wearing someone.

The Chorus tells a floor's grip by how alike its hollows are: a floor the Rote
holds has no figures in it, only one figure repeated in every body, and nothing
those bodies do has a name. That is how the dead describe a deep floor. Whether
a generated floor is built to bear the description out is a mechanic nobody has
written yet, and the description stands either way.

A figure is proof that a body is still its own. A Rite is a figure that survived
being watched. **This is the war**: the Rote imposes a shape; the Chorus
observes one. Same grammar, opposite direction.

> The Rote is the designed skill tree, made into a villain. The RFC's
> motivation section says point-based trees are "designed once and explored by
> everyone"; the Rote is what that sounds like from inside. Lore that argues
> for its own architecture tends to hold up under generation, because every
> generated floor is a new argument for the same claim.

### What we do from now on is entirely our own

The last line is the only one addressed to the player rather than about the
world, and it is a release, not a promise of help.

The Chorus can watch, name, and pay. It cannot act. **None of the dead** will
give a descender a plan, a build, or a next step, because none of them
completed one. Whatever shape a run takes was made by moving, and the Chorus's
entire contribution is that it was paying attention when you did.

> Say once, in the interstitial, that nothing is authored for you. Then never
> apologize for it in any other screen. A build readout that begins "no run
> upgrades yet" is the game keeping its word.

---

## The war

Every descender who walks down enters the war this page has already named: the
Rote imposing a shape, the Chorus observing one. Nobody wins it. The Rote wants
every body, and the Chorus can watch, name, and pay but cannot act, so no
descent ends it. What a descender can do is make a difference inside it: move in
a way that is still their own long enough for the Chorus to see a figure in it
and give it a name. A named figure is the only way anyone has ever mattered
here.

> No new cosmology (D-WAR). This restates the asymmetry *To vanquish evil*
> already sets out — the Rote imposes a shape, the Chorus observes one — as the
> frame a player stands inside, and mints no sides, no armies, and no shared
> history. It is the paragraph `world_flavor`'s war sentence is drawn from, so
> a skill named for a floor-ten player sounds earned rather than found.

---

## The First Loan

At the mouth of the Descent the Chorus has nothing of yours to read. You have
never moved here; there are no events, no figures, and nothing to name. So it
lends.

**The First Loan** is two things, offered once, before the first floor:

- **A leaning** — the shape of the body the Chorus lends you. Someone below was
  quick, or hard to kill, or hard to hear coming, and that much of them can be
  given to a body that has done nothing yet.
- **A borrowed Rite** — one named figure, from one of the dead, still carrying
  their name and their flavor. It is *not yours.* It fires when their figure
  appears in your play, which means it will only ever fire if you happen to move
  the way they moved.

The loan is designed to be outgrown. A borrowed Rite works at a fraction of its
strength in a body that has not earned it, and it gets stronger only by being
used — by you, making that figure yourself, until the thing in your hands is
something you did rather than something you were handed.

> The First Loan is the one place in isekai where authored content touches a
> player's skill list, and the lore is deliberately built so the mechanic argues
> against itself: the loan exists to be replaced. It also solves the cold-start
> problem honestly — a player with zero events has nothing to invent from, and
> "the dead lend you one of theirs" is a better answer than a tutorial.

---

## Reserved ground: the shared world

Nothing in this section is implemented and nothing in it should be built from
yet. It is written down because the lore above is already shaped for it, and a
claim left implicit now is a claim that has to be walked back later. Shared world
between players is out of scope for v0.1.0 (D-SCOPE) and has its own RFC number
reserved — RFC 0002 — since RFC 0001 was written.

**The opening card is already a shared-world sentence.** *We become one to
vanquish evil* means, today, that you carry your own dead. It will mean, later,
that the dead are not sorted by whose run ended them. Both readings are true of
the same words, which is why the card never needs revising — but the widening
should be a decision someone made, not a reinterpretation someone noticed.

**What the cosmology already licenses, unchanged:**

- The Descent is a place, not an instance. The dead "stay exactly where they
  fell, at the depth they reached" — per-location memory, shared geography.
- A floor is named by what happened on it, and refills itself out of its own
  memory. Neither sentence says *whose* memory.
- The Rote is a population-scale antagonist. "It wants every descender to move
  the same way" is a threat that is only *observable* once there are descenders
  to compare — convergent builds across players would be the villain's thesis
  made visible instead of asserted. The antagonist was written for a shared
  world without anyone deciding it would be.
- A rumor is already an object rather than a line, already carries `about:
  player` as a category, and is already described in the oracle's own source as
  the seam for this.

**The cheapest first surface is the First Loan.** A borrowed rite is already a
figure that carries the name of a dead descender, stamped in
`provenance.taught_by`. In a shared world that name is a real player who died on
that floor, and nothing else changes: not the card, not the screen, not the
grant path, not the contract. *Your first skill was someone else's last one.*

**What a shared world must not be allowed to break:** the fourth line. "What we
do from now on is entirely our own" is the whole thesis, and a shared world that
lets one descender hand another a build would spend it. The constraint that
protects it is already scoped narrowly and on purpose — **none of the dead**
completes a plan for you, and a standing teaches only one figure, only under
pressure, only stamped with their name. A living descender who could do more
than a standing can would be the line worth refusing.

## Places and register

- **The Descent** — the whole stack. Never "the dungeon," never "the labyrinth."
- **A floor** — one stratum. Floors are counted downward from zero and are named
  by what happened on them, not by theme: floors take their names from the
  Chorus's own account of them, which is why no two runs name a floor alike.
- **A checkpoint** — a place where enough of the Chorus stands that a body can
  be put back together. Not holy, not safe; just crowded.
- **A hollow** — a hostile body the Rote holds. Hollows have no figures.
- **A standing** — anyone below still drawing breath. The word exists because
  the Thirteen include four ways of talking, and most of what you do below you
  do to someone who is still alive.
- **A persona** — a standing with a name and a way of speaking. When one of them
  falls, the floor does not return them; it produces someone new, and what that
  person knows is drawn from what actually happened there. The Descent refills
  itself out of its own memory, which is why a floor's people talk about that
  floor's events.
- **A rumor** — something a standing knows about this place and can be talked or
  frightened out of. A rumor is an object rather than a line of dialogue because
  it is meant to travel further than one conversation one day. Nothing travels
  between descenders yet; a rumor is the seam where it will.

### Writing rules

1. **The Chorus says "we".** The interstitial and any Chorus-voiced text are
   first person plural. Personas say "I" — a persona is one of them, speaking
   alone.
2. **Never explain a system in Chorus voice.** The Chorus states; UI explains.
   "Death is a toll" belongs on a screen. "We become one" belongs on a card.
3. **Concrete nouns, no abstractions.** Hands, lamps, stairs, breath, the floor.
   Not fate, essence, or destiny.
4. **No effect magnitudes in flavor.** Counted things are fine and often good —
   two floors, four hollows off a stairwell, the fifth one. What never appears is
   a number the effect owns: no milliseconds, no percentages, no power values. A
   Rite's flavor says what someone did; the effect says how much.
5. **Short.** Two sentences is a card. Four is a speech.

---

## Staging: the opening interstitial

Silent film, themed for a descent. Not a cutscene — a **card**, held.

- Black ground. No art, no motion behind the text.
- The text arrives by iris-in from the centre and leaves by iris-out, slow
  enough to read twice.
- A serif face, letterspaced wide, centred, white going slightly grey at the
  edges of the vignette.
- A faint, irregular flicker on the ground — the sense of a reel, not a strobe.
  It must never make the text harder to read.
- Silence. No audio in v0.1.0 (D-SCOPE); the card is designed to work without
  it and should still work when audio lands.
- Two cards, in order:
  1. *There is but one truth. Death is infinite and impermanent.*
  2. *We become one to vanquish evil. What we do from now on is entirely our own.*
- Skippable at any point, from the first frame, by any input. A player on their
  ninth run should be able to get past the thesis in under a second, and the
  game should not make them feel bad about it.

The card ends into the **First Loan** screen, which is the opposite register:
lit, plain, and explicitly a piece of UI. The world speaks on the card; the game
speaks on the screen. Keeping that line clean is what lets the card stay short.
