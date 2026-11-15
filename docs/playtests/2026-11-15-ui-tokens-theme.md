# UI tokens, theme and fonts: before and after — 2026-11-15

Ticket `#1075` (RFC 0018 S2: one token set, one theme, two fonts). This report
is evidence for the operator's judgement of the text change. It decides
nothing and changes no contract. **The sharpness judgement is the operator's**,
made from the image pairs below; nothing here claims the after images are
sharper.

## What changed between the pairs

- One project theme, `game/ui/isekai_theme.tres`, built from `UITokens`
  (`game/ui/ui_tokens.gd`) and wired by `gui/theme/custom`. Default font
  Inter Regular at 14 px; Button, LineEdit and Label at 14 px; Label
  variations on the six-size type scale.
- `gui/theme/custom_font` is Inter Regular too, so `ThemeDB.fallback_font`
  (the font every `draw_string(ThemeDB.fallback_font, ...)` call uses) is the
  Inter `FontFile` (operator decision R4).
- Both fonts import with `multichannel_signed_distance_field=true` (MSDF, R2):
  one distance-field glyph atlas, drawn at any node scale.
- The mana bar draws `UITokens.POOL_MANA` (cyan) on `POOL_MANA_TRACK`.

## How it was captured

- Build: branch `dev/1075`; "before" on `a3bcf326` (unmodified `main`),
  "after" on the branch head carrying the theme commit.
- Godot 4.7.2 stable official, `--rendering-method gl_compatibility`, on a
  real X display (`DISPLAY=:0`), never `--headless` with `--write-movie`.
- Every `--write-movie` path was absolute. Each run's frame count was checked
  non-zero with `ls <dir>/f*.png | wc -l` (100 for `hud`, 70 for `modal`, 30 for
  `canvas`), and each kept PNG's header width was checked (1152 or 1920).
- 1920x1080: `--resolution` does not change the movie writer's frame size, so
  each larger run used a temporary, untracked `game/override.cfg`
  (`[display]` `window/size/viewport_width=1920`, `viewport_height=1080`),
  deleted after the run; `git status` showed no `override.cfg` afterwards.
- One PNG kept per run. Same flags, seed and frame before and after:
  - `hud`: `res://tools/play/play_main.tscn ... --fixed-fps 30 --quit-after 100 -- --horde=4 --seed=1 --skip-intro --port=7778 --world=world-1`, frame `f00000089.png`.
  - `modal`: same scene, `--quit-after 70 -- --account-frame=12 --seed=1 --skip-intro --port=7778 --world=world-1`, frame `f00000060.png`.
  - `canvas`: `res://tools/marks_proof/marks_proof.tscn --fixed-fps 30 --quit-after 30`, last frame `f00000029.png`.

The pairs compare text and placement, not pixels: two runs of the `hud`
command differ at frame 89 (hit flash, camera offset), so no pair is claimed
pixel-identical.

## hud

What to look at: the floating hit numbers `36` and `12` over the struck husk
(`DamageNumbers` Labels, 16 px, under `Camera2D.zoom` 2.0); the `×3 Husks`
turn-strip row (14 px); the battle panel header `TURN 3 • INCOMING STRIKE ×3 —
answer the tell • target: Husk` (14 px), its six action buttons and `Hold [H]`;
and `fires: none`. After the change, the battle buttons and `fires: none` draw
at the theme's 14 px instead of the engine default 16 px (they carry no size
override), buttons take the themed raised ground and border, and the mana bars
over every body are cyan. The enemy telegraph bar (a `ProgressBar` with no
style override) now draws the theme's `GROUND_DEEP` track and `INK_MUTED` fill
instead of the engine default grey.

![before 1152x648 hud](captures/2026-11-15-ui-tokens-theme/before-1152x648-hud.png)
![after 1152x648 hud](captures/2026-11-15-ui-tokens-theme/after-1152x648-hud.png)
![before 1920x1080 hud](captures/2026-11-15-ui-tokens-theme/before-1920x1080-hud.png)
![after 1920x1080 hud](captures/2026-11-15-ui-tokens-theme/after-1920x1080-hud.png)

## modal

What to look at: the account screen's title `What the people above say`
(28 px), the paragraph (16 px), the hint line (13 px) and the `Close` button.
The panel is at scale 1.0 at 1152x648 and 1.6667 at 1920x1080, which is the
case MSDF is for. `Close` now draws at 14 px (no size override) on the themed
button ground.

![before 1152x648 modal](captures/2026-11-15-ui-tokens-theme/before-1152x648-modal.png)
![after 1152x648 modal](captures/2026-11-15-ui-tokens-theme/after-1152x648-modal.png)
![before 1920x1080 modal](captures/2026-11-15-ui-tokens-theme/before-1920x1080-modal.png)
![after 1920x1080 modal](captures/2026-11-15-ui-tokens-theme/after-1920x1080-modal.png)

## canvas

What to look at: the size headings (`16 px`, `24 px`, `32 px`) and every verb
label (`dodge`, `strike`, ...), drawn with `draw_string(ThemeDB.fallback_font,
...)` at 10 px, native pixels, no panel scale and no camera. Before, the engine's
built-in face; after, Inter. This is the evidence that `gui/theme/custom_font`
took effect. The marks themselves are strokes and do not change.

![before 1152x648 canvas](captures/2026-11-15-ui-tokens-theme/before-1152x648-canvas.png)
![after 1152x648 canvas](captures/2026-11-15-ui-tokens-theme/after-1152x648-canvas.png)
![before 1920x1080 canvas](captures/2026-11-15-ui-tokens-theme/before-1920x1080-canvas.png)
![after 1920x1080 canvas](captures/2026-11-15-ui-tokens-theme/after-1920x1080-canvas.png)

## Effective text scale (premise probe, before)

A throwaway `SceneTree` driver kept outside the repo loaded each scenario with
the same flags (no `--write-movie`) and, at the capture frame, printed each
visible Label and Button with `get_global_transform_with_canvas().get_scale()`,
its theme font size and font. Measured on the unmodified tree:

- `hud`, both sizes: `DamageNumbers` `36` and `12` at scale 2.0 (`Camera2D.zoom`
  2.0); the floor labels `STAIRS DOWN` / `CHECKPOINT` (world Labels) at 2.0;
  the battle panel header, its buttons, `fires: none` and `×3 Husks` at 1.0
  (the battle menu opts out of `UIScale`).
- `modal`: account-screen title, paragraph, hint and `Close` at 1.0 at
  1152x648 and 1.666667 at 1920x1080.
- `canvas`, both sizes: scene root at 1.0.
- Every font before: `resource_path ''` (the engine's built-in face),
  `ThemeDB.fallback_font` the same, `multichannel_signed_distance_field=false`.

The premise behind choosing MSDF holds: text the operator is likely to have
complained about (the account screen) sits under a non-integer panel scale,
1.6667, at 1920x1080, and world text sits under an integer camera zoom of 2.0.
At 1152x648 the panel scale is 1.0, as expected.

Post-change fonts (the same probe, 1920x1080, all three scenarios): every
probed Label and Button reports `res://assets/fonts/Inter-Regular.ttf`, and
`ThemeDB.fallback_font` is the Inter `FontFile` with
`multichannel_signed_distance_field == true`. Scales are unchanged.

## Not covered

- No nameplate is drawn over bodies anywhere in `game/`; `×3 Husks` stands in.
- No skill fire line was reliably produced by the scripted schedule, so none
  is captured.
- The production `draw_string(ThemeDB.fallback_font, ...)` sites (the weakness
  readout, the social radial menu, the touch HUD) are not on screen under any
  play flag tried, or are touch-mode only. The `canvas` capture uses the same
  call and the same font object and stands in for them; their suites
  (`test_observe_weakness`, `test_networking_weakness`, `test_social_radial`,
  `test_touch_controls`, `test_touch_downed_result`, `test_downed_keep*`) pass
  unchanged.
