# Marks proof: the thirteen verb marks at phone size — 2026-11-13

Ticket `#1074` (RFC 0018 P1, epic `#1072`). Scope: D-MARKS, D-SIGIL, D-PROOF
as written in [RFC 0018](../rfcs/0018-the-plain-screen.md); none of the three
is in `ARCHITECTURE.md` yet (that is ticket C1).

This report is evidence for the operator's judgement under D-PROOF. It decides
nothing itself and changes no contract. The drawings are a first draft made to
be thrown away: the real marks become contract data in S1.

## Verdict

**Marks accepted.**

The operator chose "Marks accepted" from the three outcomes the ticket allows
(marks accepted, marks to redraw, D-MARKS reopened) after seeing the round 3
captures. The operator gave no further wording and no redraw list. The
confusion notes below are the drawing agent's read, not the operator's.

## What was drawn

A throwaway scene, `game/tools/marks_proof/marks_proof.tscn`, with its script
`marks_proof.gd`. Both are labelled throwaway and no other scene, script or
project setting references them.

- One mark for each of the thirteen verbs, a count modifier and a condition
  modifier, each a list of strokes in a unit box: polylines, arcs and dots,
  drawn with `_draw()` only.
- Three composed sigils: dodge then strike; dodge x3 (dodge with the count
  modifier); jump with the condition modifier. Each is the verb marks in order
  inside a plain rectangular frame, with the modifier at 70% of the mark size.
  The frame shape does not yet vary by effect form.
- The whole sheet at 16, 24 and 32 px, each mark labelled with its verb.
- Pale ink `#e8e2d2` on slate `#1a1e26`. Stroke width is `size / 16 * 1.1` px,
  never under 1 px. Strokes are antialiased and not snapped to the pixel grid.
- No image or font file was added. Labels use the engine's built-in fallback
  font.

## How it was captured

Godot `4.7.2.stable.official.ed1daf0bf` on Windows 11, display-backed, with an
absolute output path:

```
godot --rendering-method gl_compatibility --path game
  res://tools/marks_proof/marks_proof.tscn
  --write-movie <absolute-dir>\f.png --fixed-fps 30 --quit-after 30
```

| Capture | Frame size | Frames written, each round |
|---|---|---|
| Reference | 1152x648 | 30 |
| Phone | 844x390 | 30 |

The frame count was confirmed by listing the `f*.png` files after each run.
Each capture below is the last frame of its run, at native pixels: the project
sets no stretch mode, so a 16 px mark is 16 screen pixels.

Two things about the phone capture that a later run needs to know:

- `--resolution 844x390` does not change the movie writer's frame size. Frames
  stayed 1152x648. Resizing the window from the script made it worse: the
  writer rescaled the 844x390 image up to 1152x648, so the marks were no
  longer at native pixels.
- The phone frames were therefore taken with a temporary `game/override.cfg`
  setting `display/window/size/viewport_width=844` and `viewport_height=390`,
  deleted after each run. It is not in the tree.

844x390 is a phone's logical landscape size. It is not a capture from a
device, and it says nothing about a high-density screen where one logical
pixel is two or three physical ones.

## Captures

### Round 1

![Round 1, 1152x648](captures/2026-11-13-marks-proof/round-1/ref-1152x648.png)

![Round 1, 844x390](captures/2026-11-13-marks-proof/round-1/phone-844x390.png)

### Round 2

Redrawn: dodge, block, sneak, persuade, intimidate, soothe, count modifier.

![Round 2, 1152x648](captures/2026-11-13-marks-proof/round-2/ref-1152x648.png)

![Round 2, 844x390](captures/2026-11-13-marks-proof/round-2/phone-844x390.png)

### Round 3 (the accepted set)

Redrawn: persuade, sneak, deceive.

![Round 3, 1152x648](captures/2026-11-13-marks-proof/round-3/ref-1152x648.png)

![Round 3, 844x390](captures/2026-11-13-marks-proof/round-3/phone-844x390.png)

## The round 3 marks

| Mark | Drawn as |
|---|---|
| dodge | a straight path that swings wide round a point and carries on |
| strike | one long diagonal thrust ending in a point |
| block | a dot set behind a square bracket |
| parry | two crossed strokes |
| sprint | a double chevron |
| jump | a tall arch rising from a planted dot |
| crouch | a chevron pressed down onto a ground line |
| sneak | three separate dots on a rising diagonal |
| observe | a ring with a centre dot |
| persuade | two overlapping rings |
| intimidate | a jagged bolt |
| deceive | a stem that branches one way, with a detached dot where the other branch would be |
| soothe | a wave that settles to a line |
| count | three upright ticks |
| condition | a diamond |

## Confusion at 16 px, per mark

Each cell names the mark it is most easily mistaken for at 16 px in that
round's capture. This is the drawing agent's read of its own captures.

| Mark | Round 1 | Round 2 | Round 3 |
|---|---|---|---|
| dodge | block (dot beside a bracket shape) | block | block (curved bracket against a square one with a dot) |
| strike | parry (shares the diagonal) | intimidate (both a slanted stroke) | intimidate |
| block | dodge | dodge | dodge |
| parry | strike | strike | strike |
| sprint | none close | none close | none close |
| jump | intimidate (tall peak with a dot) | persuade (same curve, flipped) | none close |
| crouch | none close; small | persuade (both a low V) | none close; uses only the lower half of the box |
| sneak | count at sigil scale; faint | deceive's dotted branch; still faint | deceive (both carry a detached dot) |
| observe | none close | none close | persuade (both are rings) |
| persuade | soothe (both small horizontal squiggles) | deceive (V with dots against a Y) | observe |
| intimidate | jump; also read as a letter A | strike | strike |
| deceive | read as a plain Y; the feint was lost | persuade | sneak |
| soothe | persuade | none close | none close |
| count | sneak at sigil scale; a blob inside the 16 px sigil | none close | none close |
| condition | none close | none close | none close |

Sigils: the frame and the two-mark sequence read in every round. The count
modifier collapsed to a blob inside the 16 px sigil in round 1 and resolves as
three ticks from round 2 on.

### What changed between rounds, and why

- **dodge and block** shared a dot-and-wall shape in round 1. Dodge lost its
  dot in round 2, so block is the only mark with that shape.
- **jump and intimidate** were both a tall peak with a dot in round 1.
  Intimidate became a jagged bolt in round 2.
- **persuade** was a small hook in round 1 (collided with soothe), two dots on
  a sagging line in round 2 (collided with deceive and crouch), and two
  overlapping rings in round 3.
- **soothe** was enlarged in round 2 to fill the box.
- **sneak** went from four small dots to four heavier dots to three larger
  dots.
- **deceive** kept its stem and solid branch; the dotted false branch, which
  merged into a plain Y at 16 px, became one detached dot in round 3.
- **count modifier** ticks were spread to the full box in round 2 and the
  modifier scale inside a sigil went from 60% to 70%.

### Closest pairs left in the accepted set

Recorded for S1, which redraws the marks as contract data. None of these was
raised by the operator.

- **persuade and observe** are the only pair that shares a primitive (rings).
  They differ by width and by observe's centre dot.
- **dodge** is distinct but reads more as a bracket glyph than as a body
  swinging wide.
- **crouch** is distinct but looks smaller than its neighbours.

## What this does not show

- Not captured on a device or at a device pixel ratio above 1.
- Marks were judged on the slate ground alone, not over a floor, a panel or a
  pool hue.
- Only the plain rectangular frame was drawn. The five effect-form frames
  (simple, chain, convert, aura, shape) and the fallback mark for a trigger
  with no verb sequence are untested.
- Only three sigils were composed. A trigger of three or more verbs at 16 px
  is untested.
- No test suite was run; the scene has no tests and is referenced by nothing.
  The `game` job's lint steps pass locally with `gdtoolkit==4.5.0`, the
  version `ci.yml` pins: both `gdlint` passes report no problems and
  `gdformat --check game/` leaves all 450 files unchanged. The captures were
  taken before `gdformat` removed one blank line from the script; no drawing
  code changed.
