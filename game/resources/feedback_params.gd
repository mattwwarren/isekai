class_name FeedbackParams
extends Resource

## The numbers behind what a fight *looks* like — bar geometry, how hard a will
## reading is tinted, how long a lost hit-point takes to drain, and the enemy's
## wind-up pose. Playtest round 1 could read none of it, and every one of these
## is a value that wants retuning against a person rather than a test, so they
## live in a resource an operator can edit instead of as constants in four
## different scripts.

## 26x4px with 2px of clear air between them. The bars sit over a 24px body, so
## they are deliberately a little wider than the square they belong to — at 3px
## tall they read as one smeared line rather than three readings.
@export var bar_width_px: float = 26.0
@export var bar_height_px: float = 4.0
@export var bar_gap_px: float = 2.0
## Near-black rather than black: the outline is what separates a bar from the
## arena floor behind it, and a pure black reads as a hole at this size.
@export var bar_outline_width_px: float = 1.0
@export var bar_outline_color: Color = Color("101014")
## Disposition is clamped to 1.0 after this multiplies it, so at 2.0 the will
## bar reaches full red or full green at half the disposition it used to need.
@export var will_saturation_multiplier: float = 2.0

## How long the red fill takes to drop to the HP that was just lost.
@export var hp_fill_shrink_ms: int = 150
## How long the paler segment behind it takes to follow. Deliberately much
## longer than the shrink: the gap between the two *is* the reading of how much
## a hit took, and it has to stay on screen long enough to be read.
@export var hp_ghost_catchup_ms: int = 400
@export var hp_ghost_fill_color: Color = Color("e8a29c")

## Wider than it is tall, so the wind-up reads as a body loading a swing.
@export var windup_squash_scale: Vector2 = Vector2(1.15, 0.85)
## The outline grows from nothing to this over the whole tell, so how far along
## an attack is can be read off the square itself rather than off a bar.
@export var windup_outline_max_px: float = 3.0
@export var windup_outline_color: Color = Color("c0392b")
## The last moment to dodge, as a flash. Shorter than the fastest tier's tell
## (450ms) by enough that the flash is a final warning rather than the whole
## wind-up.
@export var windup_flash_window_ms: int = 150
@export var windup_flash_color: Color = Color("ff5a3c")
## Faint on purpose: the preview says which shape is coming, and a solid one
## would compete with the body's own pose for attention.
@export var windup_preview_alpha: float = 0.3
@export var windup_arc_degrees: float = 90.0
