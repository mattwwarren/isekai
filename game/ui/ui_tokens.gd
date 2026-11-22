class_name UITokens
extends RefCounted

## The one token set every screen draws from (RFC 0018 S2, #1075): grounds,
## ink, pool hues, the type scale, spacing, panel and button sizes. This is the
## only script under `game/ui/` allowed a colour literal
## (`test_ui_color_literals.gd`). `isekai_theme.tres` duplicates the values a
## theme needs, since a `.tres` cannot import a script constant;
## `test_ui_tokens.gd` pins the two against each other.
##
## Hex values are the opaque colour a token renders as. Contrast figures are
## WCAG 2.x against opaque `GROUND_PANEL`.

## Behind a modal: the world, dimmed.
const BACKDROP := Color(0.02, 0.02, 0.04, 0.8)
## A panel's ground (#1c1f2b), the colour `ModalFrame` always drew.
const GROUND_PANEL := Color(0.11, 0.12, 0.17, 0.98)
## `GROUND_PANEL` at alpha 1.0, for an overlay that must hide what lies under it: the status
## strip's open list (RFC 0018 H2, R2′), so a summary line never shows through its text.
const GROUND_PANEL_SOLID := Color(0.11, 0.12, 0.17, 1.0)
## Under a panel: text fields, pressed buttons, bar tracks.
const GROUND_DEEP := Color("12141c")
## The game-over panel's ground (#241a21), the one panel ground of its own.
## The game-over backdrop is the shared `BACKDROP`.
const GROUND_GAME_OVER := Color(0.14, 0.1, 0.13, 0.98)
## A button at rest.
const GROUND_RAISED := Color("2b3042")
const GROUND_HOVER := Color("384057")
const GROUND_DISABLED := Color("242633")
const BORDER := Color("4d546e")

## Body text, 12.7:1 on the panel; the pale ink of the accepted D-MARKS proof.
const INK := Color("e8e2d2")
## Captions and read-only text, 7.2:1 on the panel and 8.0:1 on deep. Used on
## those two grounds only.
const INK_MUTED := Color("a8abb8")
## Disabled text, 4.2:1 on the panel; exempt from the 4.5 text floor.
const INK_DISABLED := Color("7c8091")
const INK_SELECTION := Color(0.9098, 0.8863, 0.8235, 0.3)
## Titles only (`ModalFrame._title_label`), 9.95:1 on the panel. Pale gold, told
## apart from `POOL_BODY` by saturation, not hue (D-POOLHUE).
const ACCENT := Color("d6c99e")

## A pool hue drawn on the panel must read at least this well (H4, #1086, puts the hues
## on cost chips and damage numbers).
const MIN_POOL_CONTRAST := 4.5
## 4.87:1. The HP bar itself still draws `Actor.HP_BAR_FILL_COLOR` until H1.
const POOL_HP := Color("e8604f")
const POOL_HP_TRACK := Color("3d1c18")
## 5.63:1. The will bar itself still draws `Actor.WILL_BAR_FILL_COLOR`, tinted by disposition.
## H4 (#1086) leaves it, because D-POOLHUE says bodies keep their colours until the second block.
const POOL_WILL := Color("4f9be8")
const POOL_WILL_TRACK := Color("182a3d")
## 8.99:1. Cyan. The mana-gate flash lights the mana bar's track in this hue when mana was the
## short pool.
const POOL_MANA := Color("5fd0d6")
const POOL_MANA_TRACK := Color("183739")
## 8.73:1.
const POOL_BODY := Color("e0b92a")
const POOL_BODY_TRACK := Color("3b3110")
## 5.16:1. Not a pool: the colour of something going wrong now.
const ALARM := Color("ff4d79")

## Bespoke surfaces (A2, #1079). Values are the literals these surfaces drew
## before, moved here verbatim.
## The downed panel's ground: a reddish dark, distinct from `GROUND_PANEL`.
const GROUND_DOWNED := Color(0.1, 0.04, 0.05, 0.94)
## A translucent overlay ground: the turn strip and the touch status plate.
const GROUND_OVERLAY := Color(0.06, 0.07, 0.1, 0.88)
## Something that may go wrong, not one going wrong now (`ALARM`): the break
## status line and the infusion affordability hint. 7.68:1 on the panel, 6.11:1
## on `GROUND_RAISED` and 4.81:1 on `GROUND_HOVER`, the grounds a button renders
## it on.
const CAUTION := Color(0.95, 0.62, 0.32, 1.0)
## Floor sign accents: the stairs down, the stairs up, a cleared stairs, and a
## checkpoint.
const SIGN_STAIRS_DOWN := Color(0.25, 0.86, 0.96, 1.0)
const SIGN_STAIRS_UP := Color(1.0, 0.76, 0.3, 1.0)
const SIGN_CLEARED := Color(0.35, 1.0, 0.65, 1.0)
const SIGN_CHECKPOINT := Color(0.78, 0.52, 1.0, 1.0)

## Touch overlay (A2): the pad, the stick, the buttons and their text.
const TOUCH_PAD := Color(0.08, 0.1, 0.14, 0.52)
const TOUCH_STICK_BASE := Color(0.12, 0.15, 0.2, 0.72)
const TOUCH_RING := Color(0.72, 0.78, 0.9, 0.9)
const TOUCH_BUTTON := Color(0.12, 0.15, 0.2, 0.78)
const TOUCH_BUTTON_ACTIVE := Color(0.35, 0.55, 0.82, 0.96)
const TOUCH_TEXT := Color(0.92, 0.94, 1.0, 0.98)
const TOUCH_TEXT_SHADOW := Color(0.0, 0.0, 0.0, 0.9)

## The six type sizes, in px. Every font size in the theme is one of these.
const FONT_CAPTION := 12
const FONT_BODY := 14
const FONT_LABEL := 16
const FONT_HEADING := 20
const FONT_TITLE := 30
const FONT_DISPLAY := 48
const TYPE_SCALE: Array[int] = [
	FONT_CAPTION, FONT_BODY, FONT_LABEL, FONT_HEADING, FONT_TITLE, FONT_DISPLAY
]
## Extra advance per glyph on an intertitle, in px: 0.10 em at `FONT_TITLE`. The
## card is set wide (D-CARD), and D-TOKENS puts spacing beside the type sizes.
const CARD_TRACKING_PX := 3

const SPACE_1 := 4
const SPACE_2 := 8
const SPACE_3 := 12
const SPACE_4 := 16
const SPACE_5 := 24
const SPACE_6 := 32
const SPACING: Array[int] = [SPACE_1, SPACE_2, SPACE_3, SPACE_4, SPACE_5, SPACE_6]

const PANEL_SM := Vector2(560.0, 300.0)
const PANEL_MD := Vector2(700.0, 360.0)
const PANEL_LG := Vector2(780.0, 470.0)
## The persistent pool panel (RFC 0018 H1, #1082): a corner HUD, not a modal,
## so no existing panel size fits it. Width is pinned so the bars never collapse.
const PANEL_POOLS := Vector2(224.0, 136.0)
const POOL_BAR_HEIGHT := 12.0
## Label and number columns of a pool row. 76 px fits "-150/150" at 14 px.
const POOL_LABEL_WIDTH := 44.0
const POOL_NUMBER_WIDTH := 76.0
## The skill row under the pool panel (RFC 0018 H3, #1087): one line per fireable skill, a
## header with the Armed entry, and a caption line for the reason a dim skill cannot fire. The
## row keeps a fixed height for `SKILL_ROW_MAX_SHOWN` lines, so the panel never rescales as
## skills come and go; any count past the cap shows as "+N" in the header.
const SKILL_ROW_WIDTH := 208.0
const SKILL_ROW_HEADER_HEIGHT := 24.0
const SKILL_ROW_LINE_HEIGHT := 24.0
const SKILL_ROW_MAX_SHOWN := 4
const SKILL_ROW_REASON_HEIGHT := 32.0
const SKILL_ROW_ARMED_WIDTH := 64.0
## One skill chip in the phone top row (#1192): its sigil and cost chip, the name left off.
const SKILL_ROW_CHIP_WIDTH := 48.0

## Heights a screen sets on its own buttons; the theme does not enforce them
## (a stylebox margin pads text, it is not a minimum size).
const BUTTON_HEIGHT_COMPACT := 30.0
const BUTTON_HEIGHT := 38.0
const BUTTON_HEIGHT_TOUCH := 44.0
const BUTTON_MIN_WIDTH := 110.0
## The hold-to-skip ring on a cutscene card (#1170), drawn beside the held control.
const HOLD_RING_RADIUS := 14.0
const HOLD_RING_WIDTH := 4.0

## The status strip under the pool rows (RFC 0018 H2, #1085). At most four entries
## show, the rest read "+N more". A row is compact on purpose: it is a full-width
## disclosure with no game effect on a miss, and 44 px rows would not fit 844x390
## at scale 1.0.
const STATUS_MAX_ENTRIES := 4
const STATUS_ROW_HEIGHT := BUTTON_HEIGHT_COMPACT
## One 12 px caption line, with slack.
const STATUS_CAPTION_LINE_PX := 16.0
## Three, not two (#1171): the woozy detail (effect, cause, recovery) is 81 characters, about
## 34 a line at 12 px in the strip's 208 px.
const STATUS_DETAIL_LINES := 3
## How long a begin or a reset callout shows, in presentation wall-clock ms.
const CALLOUT_MS := 3000
## The room at which the strip shows its full form (the operator's figure). The strip's own worst
## state is 208: a lead gap (4), four rows and their gaps (132), "+N more" (20) and one of a
## three-line callout or a three-line detail (52). The strip is no longer part of the panel's fit
## height (R-FIT): it takes the room left under the skill row, and compacts when that is short.
const STATUS_STRIP_MAX_HEIGHT := 232.0
## The compact form (RFC 0018 H2, R-FIT). A single-line entry, the compact "+N more" line, a
## summary line at full height and a list line are this tall; it matches the skill row's line.
const STATUS_COMPACT_ROW_HEIGHT := 24.0
## One compact line and the gap above it: the strip's lead gap is the first line's gap.
const STATUS_COMPACT_UNIT_PX := STATUS_COMPACT_ROW_HEIGHT + SPACE_1
## The smallest room a summary line honours: one caption line and its gap.
const STATUS_SUMMARY_MIN_ROOM_PX := STATUS_CAPTION_LINE_PX + SPACE_1
## The longest summary text before it reads "N states".
const STATUS_SUMMARY_MAX_CHARS := 26
## The fewest list lines the panel's column must offer before the status strip's open list
## stays in it (RFC 0018 H2, round 3); below that it moves clear of the touch controls.
const STATUS_LIST_MIN_LINES := 3
