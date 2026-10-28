---
status: in-progress
track: multi
tracker: github-issues
epic: 904
phases:
  1: 905
  2: 906
  3: 907
  4: 908
  5: 909
---

# Menu System Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use subagent-driven-development (recommended) or executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One shared frame (`ModalFrame`) for every local menu, with a modal and a docked presentation; the combat bar and seven modals moved onto it; and a pre-arena join screen as its first new consumer.

**Architecture:** `ModalFrame extends Control` owns the backdrop, panel, fit-to-viewport, `is_open`/`close` and a scroll region, and exposes small hooks (`_panel_size`, `_backdrop_color`, `_panel_color`, `_scales_with_viewport`, `_layout_panel`, `_reset_state`). It holds no modal ordering and no hold logic. Screens keep their own wait-out rules. The join screen is a `ModalFrame` shown before the arena exists, after `GameBootstrap._ready()` is split so the arena-building body is a separate `_launch(parsed)`.

**Tech Stack:** Godot 4.7.2 (GDScript, typed), gdUnit4 headless, `gdformat`/`gdlint`.

**Spec:** `docs/superpowers/specs/2026-10-28-menu-system-design.md`

## Global Constraints

- Godot is `~/.local/bin/godot` (4.7.2 stable). Run suites with `scripts/game-tests.sh` (add `-a tests/<suite>.gd` for one suite), in the foreground with a timeout, never in the background (`CLAUDE.md`, "Toolchain").
- A new `.gd` file needs its `.gd.uid` committed beside it. `scripts/game-tests.sh` imports first, which generates it.
- Never add a helper file under `game/tests/` that is not a suite: `scripts/game-tests.sh` runs every tracked file there except a fixed list of helper names. Put test doubles in the suite file as inner classes.
- Headless tests see a 64x64 viewport, so a test pins a viewport size through `ModalFrame._fit_to(Vector2)` and never through `get_viewport_rect()`.
- Lint: `find game -name '*.gd' -not -path 'game/tests/*' -not -path 'game/addons/*' | xargs gdlint`, then `cd game/tests && gdlint .`, plus `gdformat --check` on every touched file. Zero violations.
- No `# noqa`-style suppression and no `# gdlint:ignore` without explicit operator approval.
- No test hits a model (D-LLM). Both sides round-trip `contract/fixtures/` in CI; nothing here touches the contract.
- Nothing here adds, rewords or renames a `D-*` id, so `ARCHITECTURE.md` is not touched. If a task seems to need that, stop and escalate.
- Verbs stay thirteen (D-VERBS). The frame is content-blind: no skill, modifier or verb concept.
- The merge gate is `scripts/ci-local.sh` and `scripts/loop-test.sh`, both green on a worktree that has main merged in, until Actions is back (`CLAUDE.md`, "Merge gate"). The operator merges every PR.
- A PR over 500 lines says so in its body.

---

## File Structure

- Create `game/ui/modal_frame.gd`: the base class. One responsibility: the frame.
- Create `game/tests/test_modal_frame.gd`: the base's suite, with an inner `Probe` subclass.
- Modify the seven modal screens in `game/ui/`: `account_screen.gd`, `origin_screen.gd`, `bottom_screen.gd`, `level_up_screen.gd`, `run_event_screen.gd`, `game_over_screen.gd`, `conversation_screen.gd`. Each loses its own copy of the frame and extends `ModalFrame`.
- Modify `game/ui/battle_action_menu.gd`: docked presentation.
- Create `game/ui/join_screen.gd`: the join screen (a `ModalFrame`) and its pure helpers.
- Modify `game/net/game_bootstrap.gd`: split `_ready()` into parse plus `_launch(parsed)`, add `join_screen_armed`.
- Create `game/tests/test_join_screen.gd`.
- Modify `game/tests/test_game_bootstrap_launch_mode.gd`: arming-rule cases.

`game/net/game_bootstrap.gd` is 813 lines, past the repo's oversized-module line. This plan adds a small amount to it. Extraction of its client state machine is already tracked by #500 and is not in this plan.

---

### Task 1: `ModalFrame` (ticket 1)

**Files:**
- Create: `game/ui/modal_frame.gd`
- Create: `game/tests/test_modal_frame.gd`

**Interfaces:**
- Consumes: `UIScale.factor_for_viewport(Vector2) -> float` and `UIScale.centered_panel_position(Vector2, Vector2, float) -> Vector2` (`game/ui/ui_scale.gd`).
- Produces, for Tasks 2 to 5:
  - `enum Presentation { MODAL, DOCKED }`; `var presentation := Presentation.MODAL`; `var dock_margin_px := DOCK_MARGIN_PX`.
  - Members subclasses use: `_backdrop: ColorRect`, `_panel: ColorRect`, `_ui_scale: float`.
  - Public: `is_open() -> bool`, `close() -> void`, `scroll_content() -> VBoxContainer`.
  - Hooks a subclass overrides: `_panel_size() -> Vector2`, `_backdrop_color() -> Color`, `_panel_color() -> Color`, `_scales_with_viewport() -> bool`, `_layout_panel() -> void`, `_reset_state() -> void`.
  - Helpers a subclass calls: `_rebuild_frame() -> ColorRect` (clears children, builds backdrop and panel, returns the panel), `_fit_to(viewport_size: Vector2) -> void`, `_fit_viewport() -> void`.

- [ ] **Step 1: Write the failing suite**

Create `game/tests/test_modal_frame.gd`:

```gdscript
extends GdUnitTestSuite

## ModalFrame (menu system spec, 2026-10-28): the backdrop, panel, fit to the
## viewport and `is_open`/`close` every local menu draws on. The frame holds no
## ordering and no hold logic, so nothing here opens a second modal.

const REFERENCE_VIEWPORT := Vector2(1152.0, 648.0)
const PHONE_VIEWPORT := Vector2(2640.0, 1080.0)


class Probe:
	extends ModalFrame

	var reset_calls := 0
	var scales := true
	var panel_dims := Vector2(700.0, 360.0)

	func _panel_size() -> Vector2:
		return panel_dims

	func _scales_with_viewport() -> bool:
		return scales

	func _reset_state() -> void:
		reset_calls += 1


func _probe(presentation := ModalFrame.Presentation.MODAL) -> Probe:
	var probe := Probe.new()
	probe.presentation = presentation
	add_child(auto_free(probe))
	return probe


func test_a_modal_frame_builds_a_blocking_backdrop_and_a_panel() -> void:
	var probe := _probe()
	probe._fit_to(REFERENCE_VIEWPORT)

	probe._rebuild_frame()

	assert_object(probe._backdrop).is_not_null()
	assert_int(probe._backdrop.mouse_filter).is_equal(Control.MOUSE_FILTER_STOP)
	assert_object(probe._panel).is_not_null()
	assert_int(probe._panel.mouse_filter).is_equal(Control.MOUSE_FILTER_STOP)
	assert_int(probe.mouse_filter).is_equal(Control.MOUSE_FILTER_STOP)


func test_a_docked_frame_has_no_backdrop_and_lets_clicks_through() -> void:
	var probe := _probe(ModalFrame.Presentation.DOCKED)
	probe._fit_to(REFERENCE_VIEWPORT)

	probe._rebuild_frame()

	assert_object(probe._backdrop).is_null()
	assert_object(probe._panel).is_not_null()
	assert_int(probe._panel.mouse_filter).is_equal(Control.MOUSE_FILTER_STOP)
	assert_int(probe.mouse_filter).is_equal(Control.MOUSE_FILTER_IGNORE)


func test_a_modal_panel_is_centred_at_the_reference_viewport() -> void:
	var probe := _probe()
	probe._fit_to(REFERENCE_VIEWPORT)
	probe._rebuild_frame()

	assert_float(probe._ui_scale).is_equal_approx(1.0, 0.001)
	assert_vector(probe._panel.position).is_equal_approx(Vector2(226.0, 144.0), Vector2.ONE * 0.001)
	assert_vector(probe._backdrop.size).is_equal_approx(REFERENCE_VIEWPORT, Vector2.ONE * 0.001)


func test_a_modal_panel_scales_on_a_phone_viewport() -> void:
	var probe := _probe()
	probe._fit_to(PHONE_VIEWPORT)
	probe._rebuild_frame()

	assert_float(probe._ui_scale).is_equal_approx(2.0, 0.001)
	assert_vector(probe._panel.scale).is_equal_approx(Vector2(2.0, 2.0), Vector2.ONE * 0.001)
	assert_vector(probe._panel.position).is_equal_approx(Vector2(620.0, 180.0), Vector2.ONE * 0.001)


func test_a_frame_that_does_not_scale_keeps_scale_one_on_a_phone() -> void:
	var probe := _probe()
	probe.scales = false
	probe._fit_to(PHONE_VIEWPORT)
	probe._rebuild_frame()

	assert_float(probe._ui_scale).is_equal_approx(1.0, 0.001)
	assert_vector(probe._panel.scale).is_equal_approx(Vector2.ONE, Vector2.ONE * 0.001)


func test_a_docked_panel_sits_on_the_bottom_edge_inside_the_margin() -> void:
	var probe := _probe(ModalFrame.Presentation.DOCKED)
	probe.scales = false
	probe.panel_dims = Vector2(880.0, 132.0)
	probe._fit_to(REFERENCE_VIEWPORT)
	probe._rebuild_frame()

	assert_vector(probe._panel.position).is_equal_approx(Vector2(136.0, 496.0), Vector2.ONE * 0.001)


func test_a_docked_panel_never_leaves_the_margin_on_a_narrow_viewport() -> void:
	var probe := _probe(ModalFrame.Presentation.DOCKED)
	probe.scales = false
	probe.panel_dims = Vector2(880.0, 132.0)
	probe._fit_to(Vector2(800.0, 600.0))
	probe._rebuild_frame()

	assert_float(probe._panel.position.x).is_equal_approx(ModalFrame.DOCK_MARGIN_PX, 0.001)


func test_close_hides_the_frame_and_resets_the_subclass() -> void:
	var probe := _probe()
	probe.visible = true
	assert_bool(probe.is_open()).is_true()

	probe.close()

	assert_bool(probe.is_open()).is_false()
	assert_int(probe.reset_calls).is_equal(1)


func test_a_rebuild_replaces_the_previous_frame() -> void:
	var probe := _probe()
	probe._fit_to(REFERENCE_VIEWPORT)
	probe._rebuild_frame()
	var first_panel := probe._panel

	probe._rebuild_frame()
	await get_tree().process_frame

	assert_bool(is_instance_valid(first_panel)).is_false()
	assert_int(probe.get_child_count()).is_equal(2)


func test_scroll_content_is_made_once_and_never_scrolls_sideways() -> void:
	var probe := _probe()
	probe._fit_to(REFERENCE_VIEWPORT)
	probe._rebuild_frame()

	var first := probe.scroll_content()
	var second := probe.scroll_content()

	assert_object(first).is_same(second)
	var scroll := first.get_parent() as ScrollContainer
	assert_object(scroll).is_not_null()
	assert_int(scroll.horizontal_scroll_mode).is_equal(ScrollContainer.SCROLL_MODE_DISABLED)


func test_scroll_content_before_a_rebuild_is_null() -> void:
	var probe := _probe()

	assert_object(probe.scroll_content()).is_null()


func test_the_scroll_region_follows_a_refit() -> void:
	var probe := _probe()
	probe._fit_to(REFERENCE_VIEWPORT)
	probe._rebuild_frame()
	var content := probe.scroll_content()
	probe.panel_dims = Vector2(500.0, 200.0)

	probe._fit_to(REFERENCE_VIEWPORT)

	var scroll := content.get_parent() as ScrollContainer
	var inset := ModalFrame.SCROLL_INSET_PX * 2.0
	assert_vector(scroll.size).is_equal_approx(Vector2(500.0 - inset, 200.0 - inset), Vector2.ONE * 0.001)
```

- [ ] **Step 2: Run the suite to verify it fails**

Run: `scripts/game-tests.sh -a tests/test_modal_frame.gd`
Expected: FAIL to parse, `ModalFrame` is not declared.

- [ ] **Step 3: Write `ModalFrame`**

Create `game/ui/modal_frame.gd`:

```gdscript
class_name ModalFrame
extends Control

## The shared frame of a local menu: a backdrop, a panel, the fit to the
## viewport, `is_open`/`close`, and a scroll region for content longer than the
## panel. Menu system spec, 2026-10-28.
##
## It holds no modal ordering and no hold logic. Each screen keeps its own rule
## for waiting out other modals, and the authority's hold on a body stays keyed
## on a menu the authority itself rendered (D-ORDER). It also knows nothing of a
## skill, a modifier or a verb: it lays out what a screen gives it.
##
## `MODAL` blocks the world behind a backdrop. `DOCKED` is a panel at the bottom
## edge with no backdrop whose root lets clicks through to the rest of the
## screen; the panel itself still takes them.

enum Presentation { MODAL, DOCKED }

## The gap a docked panel keeps from the screen edge.
const DOCK_MARGIN_PX := 20.0
## The inset of the scroll region inside the panel, on every side.
const SCROLL_INSET_PX := 12.0
const DEFAULT_BACKDROP := Color(0.02, 0.02, 0.04, 0.8)
const DEFAULT_PANEL_COLOR := Color(0.11, 0.12, 0.17, 0.98)
const DEFAULT_PANEL_SIZE := Vector2(700.0, 360.0)

## Set in the subclass's `_init`, before the node enters the tree.
var presentation := Presentation.MODAL
var dock_margin_px := DOCK_MARGIN_PX

var _backdrop: ColorRect = null
var _panel: ColorRect = null
var _content: VBoxContainer = null
var _ui_scale := 1.0


func _ready() -> void:
	visible = false
	mouse_filter = (
		Control.MOUSE_FILTER_STOP
		if presentation == Presentation.MODAL
		else Control.MOUSE_FILTER_IGNORE
	)
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)


func is_open() -> bool:
	return visible


## Hides the frame, then lets the subclass drop what it was showing.
func close() -> void:
	visible = false
	_reset_state()


## The vertical list inside a scrolling region that fills the panel, made once
## per frame. Null until `_rebuild_frame` has built a panel. Content that
## outgrows the panel scrolls vertically and never sideways.
func scroll_content() -> VBoxContainer:
	if _panel == null:
		return null
	if _content != null:
		return _content
	var scroll := ScrollContainer.new()
	scroll.name = "Scroll"
	scroll.position = Vector2.ONE * SCROLL_INSET_PX
	scroll.size = _panel_size() - Vector2.ONE * SCROLL_INSET_PX * 2.0
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_panel.add_child(scroll)
	_content = VBoxContainer.new()
	_content.name = "Content"
	_content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(_content)
	return _content


## Hooks.


func _panel_size() -> Vector2:
	return DEFAULT_PANEL_SIZE


func _backdrop_color() -> Color:
	return DEFAULT_BACKDROP


func _panel_color() -> Color:
	return DEFAULT_PANEL_COLOR


## Whether the panel scales with the viewport width through `UIScale`.
func _scales_with_viewport() -> bool:
	return true


## Called by `close()` after the frame is hidden. A subclass drops its own state
## here; it does not set `visible`.
func _reset_state() -> void:
	pass


## Sizes, scales and places the panel. A subclass overrides this when its panel
## is placed by its own rule (level-up clamps to the viewport height).
func _layout_panel() -> void:
	if _panel == null:
		return
	var panel_size := _panel_size()
	_panel.size = panel_size
	_panel.scale = Vector2.ONE * _ui_scale
	if presentation == Presentation.DOCKED:
		_panel.position = Vector2(
			maxf(dock_margin_px, (size.x - panel_size.x * _ui_scale) * 0.5),
			maxf(dock_margin_px, size.y - panel_size.y * _ui_scale - dock_margin_px)
		)
	else:
		_panel.position = UIScale.centered_panel_position(size, panel_size, _ui_scale)
	_fit_scroll()


## Frees every child, then builds the backdrop (modal only) and the panel, and
## returns the panel for the subclass to fill.
func _rebuild_frame() -> ColorRect:
	for child in get_children():
		remove_child(child)
		child.queue_free()
	_backdrop = null
	_content = null
	if presentation == Presentation.MODAL:
		_backdrop = ColorRect.new()
		_backdrop.name = "Backdrop"
		_backdrop.color = _backdrop_color()
		_backdrop.size = size
		_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
		add_child(_backdrop)
	_panel = ColorRect.new()
	_panel.name = "Panel"
	_panel.color = _panel_color()
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_panel)
	_layout_panel()
	return _panel


func _fit_viewport() -> void:
	_fit_to(get_viewport_rect().size)


## The fit, with the viewport size as an argument so a test can pin it: a
## headless viewport is 64x64.
func _fit_to(viewport_size: Vector2) -> void:
	position = Vector2.ZERO
	size = viewport_size
	_ui_scale = UIScale.factor_for_viewport(viewport_size) if _scales_with_viewport() else 1.0
	if _backdrop != null:
		_backdrop.size = viewport_size
	_layout_panel()


func _fit_scroll() -> void:
	if _content == null:
		return
	var scroll := _content.get_parent() as ScrollContainer
	if scroll != null:
		scroll.size = _panel_size() - Vector2.ONE * SCROLL_INSET_PX * 2.0
```

- [ ] **Step 4: Run the suite to verify it passes**

Run: `scripts/game-tests.sh -a tests/test_modal_frame.gd`
Expected: PASS, 11 cases.

- [ ] **Step 5: Lint and format**

Run: `gdformat game/ui/modal_frame.gd game/tests/test_modal_frame.gd`, then the two `gdlint` passes from Global Constraints.
Expected: no changes after format, zero lint violations.

- [ ] **Step 6: Commit**

```bash
git add game/ui/modal_frame.gd game/ui/modal_frame.gd.uid game/tests/test_modal_frame.gd game/tests/test_modal_frame.gd.uid
git commit -m "feat(game): add ModalFrame, the shared frame for local menus"
```

---

### Task 2: Migrate the four scaling screens (ticket 2a)

Pure refactor: account, origin, bottom and level-up already fit through `UIScale`. Existing tests stay unchanged and must pass untouched. Do one screen per commit.

**Files:**
- Modify: `game/ui/account_screen.gd`, `game/ui/origin_screen.gd`, `game/ui/bottom_screen.gd`, `game/ui/level_up_screen.gd`

**Interfaces:**
- Consumes: Task 1's `ModalFrame` members, hooks and `_rebuild_frame() -> ColorRect`.
- Produces: the same public surface each screen has today (`open`, `close`, `is_open`, `PANEL_SIZE`, and the rest). No signature changes.

**The mechanical edit, applied to each screen.** In every screen:

1. Change `extends Control` to `extends ModalFrame`; keep `class_name`.
2. Delete these declarations if present: `var _backdrop: ColorRect = null`, `var _panel: ColorRect = null`, `var _ui_scale := 1.0`. Declaring them again in a subclass is a parse error.
3. Delete `_ready()`. The base's `_ready` does the same work. (Account and bottom keep their own `_init`.)
4. Delete `_fit_viewport()` and `is_open()`.
5. Rename `close()` to `_reset_state()` and delete its `visible = false` line. Keep every other line.
6. Add the three size and colour hooks:

```gdscript
func _panel_size() -> Vector2:
	return PANEL_SIZE


func _backdrop_color() -> Color:
	return BACKDROP


func _panel_color() -> Color:
	return PANEL_COLOR
```

7. In `_rebuild()`, replace the block that frees children and builds `backdrop` and `panel` with `_rebuild_frame()`, and keep every line after it unchanged by binding the local the rest of the function already uses.

- [ ] **Step 1: Run the existing UI suites green before touching anything**

Run: `scripts/game-tests.sh`
Expected: PASS. Note the case count; it must not change after this task.

- [ ] **Step 2: Migrate `AccountScreen`**

Apply the mechanical edit. The screen's `_rebuild` becomes:

```gdscript
func _rebuild() -> void:
	var panel := _rebuild_frame()
	_backdrop.gui_input.connect(_on_backdrop_input)
	panel.gui_input.connect(_on_backdrop_input)

	var title := _label(TITLE, 28, ACCENT)
	title.name = "Title"
	title.position = Vector2(28.0, 18.0)
	title.size = Vector2(PANEL_SIZE.x - 56.0, 40.0)
	panel.add_child(title)
```

and the `_reset_state` is:

```gdscript
func _reset_state() -> void:
	_backdrop = null
	_panel = null
```

Run: `scripts/game-tests.sh -a tests/test_account_screen.gd`
Expected: PASS. Then commit:

```bash
git add game/ui/account_screen.gd
git commit -m "refactor(game): move AccountScreen onto ModalFrame"
```

- [ ] **Step 3: Migrate `OriginScreen`**

Apply the mechanical edit. `_rebuild` begins:

```gdscript
func _rebuild() -> void:
	_buttons.clear()
	var panel := _rebuild_frame()
```

followed by the unchanged `var title := _label("The First Loan", 30, ACCENT)` onward. `_reset_state` is the old `close` body minus `visible = false`:

```gdscript
func _reset_state() -> void:
	_buttons.clear()
	_status_label = null
	_backdrop = null
	_panel = null
	_status_override = ""
	_awaiting_result = false
```

Run: `scripts/game-tests.sh -a tests/test_first_loan.gd`
Expected: PASS. Commit with `refactor(game): move OriginScreen onto ModalFrame`.

- [ ] **Step 4: Migrate `BottomScreen`**

Apply the mechanical edit. `_rebuild` begins:

```gdscript
func _rebuild() -> void:
	_buttons.clear()
	var panel := _rebuild_frame()

	var offline := arena.run_bottom.is_offline_for(player)
```

`_reset_state`:

```gdscript
func _reset_state() -> void:
	_buttons.clear()
	_status_label = null
	_backdrop = null
	_panel = null
	_status = ""
	_answer_in_flight = false
	_ticks_waiting = 0
```

Run: `scripts/game-tests.sh -a tests/test_run_bottom.gd`
Expected: PASS. Commit with `refactor(game): move BottomScreen onto ModalFrame`.

- [ ] **Step 5: Migrate `LevelUpScreen`, the one with its own layout**

Apply the mechanical edit, except as follows. Its fields are `_panel` and `_ui_scale` only (no `_backdrop`); delete those two. Keep `var _panel_height := PANEL_SIZE.y`.

Replace `_apply_panel_layout()` with the layout override, and add the size hook that reads `_panel_height`:

```gdscript
func _panel_size() -> Vector2:
	return Vector2(PANEL_SIZE.x, _panel_height)


## The viewport-height clamp runs only for a panel that actually grew past
## `PANEL_SIZE.y`; the canned and listening panels keep the width-only scale and
## centring they always had, at any window height.
func _layout_panel() -> void:
	if _panel == null:
		return
	var panel_size := _panel_size()
	var panel_scale := _ui_scale
	if _panel_height > PANEL_SIZE.y:
		panel_scale = fit_scale(size, panel_size, _ui_scale)
	_panel.size = panel_size
	_panel.scale = Vector2.ONE * panel_scale
	_panel.position = UIScale.centered_panel_position(size, panel_size, panel_scale)
```

Replace the one remaining call site `_apply_panel_layout()` (after `_panel_height = maxf(PANEL_SIZE.y, hint_y + 28.0)`) with `_layout_panel()`. `_rebuild` begins:

```gdscript
func _rebuild() -> void:
	_buttons.clear()
	_panel_height = PANEL_SIZE.y
	_rebuild_frame()
```

and the rest of the function keeps using `_panel`. `_reset_state` is the old `close` body minus `visible = false`.

`test_level_up_panel.gd` assigns `screen._ui_scale` and calls `screen._rebuild()` (its `_fit_screen`); both still exist on the base, so that suite is unchanged.

Run: `scripts/game-tests.sh -a tests/test_level_up_panel.gd`, then `-a tests/test_level_up_listening.gd`, `-a tests/test_level_up_offers.gd`
Expected: PASS. Commit with `refactor(game): move LevelUpScreen onto ModalFrame`.

- [ ] **Step 6: Full gate for the task**

Run: `scripts/game-tests.sh`
Expected: PASS with the same case count as Step 1. Run `gdformat --check` on the four files and the two `gdlint` passes.

---

### Task 3: Migrate the three non-scaling screens (ticket 2b)

These three centre their panels by hand and never scale, so after this task they scale on a phone. The PR body states it.

**Files:**
- Modify: `game/ui/run_event_screen.gd`, `game/ui/game_over_screen.gd`, `game/ui/conversation_screen.gd`
- Create: `game/tests/test_modal_frame_adoption.gd`

**Interfaces:**
- Consumes: Task 1's `ModalFrame`; Task 2's mechanical edit.
- Produces: the same public surface per screen.

- [ ] **Step 1: Write the failing suite**

Create `game/tests/test_modal_frame_adoption.gd`:

```gdscript
extends GdUnitTestSuite

## The three screens that used to centre their own panel and never scale
## (RunEventScreen, GameOverScreen, ConversationScreen) now draw on ModalFrame, so
## on a phone they scale as the other four do. `_fit_to` pins the viewport: a
## headless one is 64x64.

const PHONE_VIEWPORT := Vector2(2640.0, 1080.0)
const REFERENCE_VIEWPORT := Vector2(1152.0, 648.0)


func _scale_after_fit(screen: ModalFrame, viewport: Vector2) -> float:
	add_child(auto_free(screen))
	screen._fit_to(viewport)
	return screen._ui_scale


func test_the_run_event_screen_scales_on_a_phone() -> void:
	assert_float(_scale_after_fit(RunEventScreen.new(), PHONE_VIEWPORT)).is_equal_approx(2.0, 0.001)


func test_the_game_over_screen_scales_on_a_phone() -> void:
	assert_float(_scale_after_fit(GameOverScreen.new(), PHONE_VIEWPORT)).is_equal_approx(2.0, 0.001)


func test_the_conversation_screen_scales_on_a_phone() -> void:
	assert_float(_scale_after_fit(ConversationScreen.new(), PHONE_VIEWPORT)).is_equal_approx(
		2.0, 0.001
	)


func test_all_three_are_unscaled_at_the_reference_viewport() -> void:
	for screen: ModalFrame in [RunEventScreen.new(), GameOverScreen.new(), ConversationScreen.new()]:
		assert_float(_scale_after_fit(screen, REFERENCE_VIEWPORT)).is_equal_approx(1.0, 0.001)


func test_an_opened_run_event_panel_is_centred_and_scaled_on_a_phone() -> void:
	var screen := RunEventScreen.new()
	add_child(auto_free(screen))
	screen._fit_to(PHONE_VIEWPORT)

	screen.open_event({"id": "e", "title": "A room", "text": "It waits."}, [], null)

	assert_vector(screen._panel.scale).is_equal_approx(Vector2(2.0, 2.0), Vector2.ONE * 0.001)
	var expected := UIScale.centered_panel_position(PHONE_VIEWPORT, RunEventScreen.PANEL_SIZE, 2.0)
	assert_vector(screen._panel.position).is_equal_approx(expected, Vector2.ONE * 0.001)
```

- [ ] **Step 2: Run it to verify it fails**

Run: `scripts/game-tests.sh -a tests/test_modal_frame_adoption.gd`
Expected: FAIL to parse, the three screens have no `_fit_to` or `_ui_scale`.

- [ ] **Step 3: Migrate `RunEventScreen`**

Apply Task 2's mechanical edit with these specifics. Its fields: delete only `var _panel: ColorRect = null` (it has no `_backdrop` or `_ui_scale` field). Delete `_ready`, `_fit_viewport` and `is_open`. Its `close()` becomes:

```gdscript
func _reset_state() -> void:
	_event = {}
	_buttons.clear()
	_status_label = null
	_status_override = ""
	_awaiting_result = false
```

`cancel_event` still calls `close()`. `_rebuild(choices)` becomes:

```gdscript
func _rebuild(choices: Array) -> void:
	_buttons.clear()
	_panel = _rebuild_frame()
```

then the existing `var title := _label(...)` onward, unchanged (it already uses `_panel`). Delete the local `backdrop` and the hand-built `_panel` block it replaces.

- [ ] **Step 4: Migrate `GameOverScreen`**

Same edit. It has no frame fields. Its `close()` was only `visible = false`, so `_reset_state()` is `pass` and need not be overridden: delete `close()` entirely. `_fit_viewport` (which found `Backdrop` and `Panel` by name) is deleted. `_rebuild` becomes:

```gdscript
func _rebuild() -> void:
	var panel := _rebuild_frame()

	var title := _label("Game over", 34, ACCENT)
```

followed by the unchanged remainder, which already uses a local `panel`.

- [ ] **Step 5: Migrate `ConversationScreen`**

Same edit, plus: its `_ready` also called `set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)`. Its parent is a `CanvasLayer` (`player_local_surfaces.gd:_attach_conversation_screen`), so the base's absolute `position`/`size` fit is equivalent; drop the preset call. Delete `var _panel: ColorRect = null`. Its `_rebuild` becomes:

```gdscript
func _rebuild() -> void:
	_transcript = null
	_input = null
	_send = null
	_status = null
	_panel = _rebuild_frame()

	var title := _label(
		_npc.persona_name if not _npc.persona_name.is_empty() else "NPC", 28, NPC_COLOR
	)
```

and `close()` becomes `_reset_state()` with its four lines (`_pending_request_id`, `_ticks_waiting`, `_npc`, `_history`), minus `visible = false`.

- [ ] **Step 6: Run the new and existing suites**

Run: `scripts/game-tests.sh -a tests/test_modal_frame_adoption.gd`, then `-a tests/test_conversation.gd`, `-a tests/test_game_over.gd`, then `scripts/game-tests.sh`
Expected: PASS. The full-run case count rises by exactly the new suite's cases.

- [ ] **Step 7: Commit and say what changed in the PR body**

```bash
git add game/ui/run_event_screen.gd game/ui/game_over_screen.gd game/ui/conversation_screen.gd game/tests/test_modal_frame_adoption.gd game/tests/test_modal_frame_adoption.gd.uid
git commit -m "feat(game): move run-event, game-over and conversation onto ModalFrame, scaling them on a phone"
```

The PR body must state: these three screens scale on a phone after this change, which is a visible difference, not a refactor.

---

### Task 4: `BattleActionMenu` onto the docked presentation (ticket 3)

**Files:**
- Modify: `game/ui/battle_action_menu.gd`
- Modify: `game/tests/test_modal_frame.gd` (one case)

**Interfaces:**
- Consumes: Task 1's `Presentation.DOCKED`, `dock_margin_px`, `_rebuild_frame()`.
- Produces: the same public surface (`PANEL_SIZE`, `is_open`, `is_talk_open`, `main_actions`, `social_actions`, `refresh`, `answer_target`, `touch_controls_active`).

The root used to be a full-viewport `MOUSE_FILTER_STOP` control. Nothing in the world reads mouse clicks (the only mouse-button handler in `game/` outside tests is `intro_sequence.gd:162`), so a docked root that lets clicks through changes nothing a player can do.

- [ ] **Step 1: Run its suites green first**

Run: `scripts/game-tests.sh -a tests/test_battle_action_menu.gd`
If that file name does not exist, list the suites that reference it with `grep -l BattleActionMenu game/tests/*.gd` and run each with `-a`.
Expected: PASS. Note the cases.

- [ ] **Step 2: Add the failing case**

Append to `game/tests/test_modal_frame.gd`:

```gdscript
func test_the_battle_menu_is_docked_and_keeps_its_old_position() -> void:
	var menu := BattleActionMenu.new()
	add_child(auto_free(menu))
	menu._fit_to(REFERENCE_VIEWPORT)

	assert_int(menu.presentation).is_equal(ModalFrame.Presentation.DOCKED)
	assert_int(menu.mouse_filter).is_equal(Control.MOUSE_FILTER_IGNORE)
	assert_object(menu._backdrop).is_null()
	assert_vector(menu._panel.position).is_equal_approx(Vector2(136.0, 496.0), Vector2.ONE * 0.001)
```

Run: `scripts/game-tests.sh -a tests/test_modal_frame.gd`
Expected: FAIL (`BattleActionMenu` is not a `ModalFrame`).

- [ ] **Step 3: Migrate**

In `battle_action_menu.gd`:

- `extends Control` becomes `extends ModalFrame`.
- Delete `var _panel: ColorRect = null`, `_fit_viewport()` and `is_open()`.
- Add, near the top of the methods:

```gdscript
func _init() -> void:
	presentation = Presentation.DOCKED
	dock_margin_px = PANEL_MARGIN_PX


func _panel_size() -> Vector2:
	return PANEL_SIZE


func _panel_color() -> Color:
	return PANEL_COLOR


func _scales_with_viewport() -> bool:
	return false
```

- Replace `_ready()` so the base wires the fit and the build follows it:

```gdscript
func _ready() -> void:
	super()
	_build()
```

- At the top of `_build()`, replace the hand-built `_panel` block (the `ColorRect.new()` through `add_child(_panel)`, including the `position` expression) with:

```gdscript
func _build() -> void:
	_rebuild_frame()
```

and keep every line from `_status = _label("YOUR TURN", 14)` onward unchanged.

`BattleActionMenu` does not scale today (touch hides it on a phone), so it opts out with `_scales_with_viewport()`; its position formula is the base's docked formula with `dock_margin_px = PANEL_MARGIN_PX`, giving the same `(136, 496)` at 1152x648.

- [ ] **Step 4: Run the suites**

Run: `scripts/game-tests.sh -a tests/test_modal_frame.gd`, the battle-menu suites from Step 1, then `scripts/game-tests.sh`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add game/ui/battle_action_menu.gd game/tests/test_modal_frame.gd
git commit -m "refactor(game): dock BattleActionMenu on ModalFrame"
```

---

### Task 5: The join screen (ticket 4)

**Files:**
- Create: `game/ui/join_screen.gd`
- Create: `game/tests/test_join_screen.gd`
- Modify: `game/net/game_bootstrap.gd`
- Modify: `game/tests/test_game_bootstrap_launch_mode.gd`

**Interfaces:**
- Consumes: Task 1's `ModalFrame`; `GameBootstrap.parse_launch_mode(args, token, default_host, default_port) -> Dictionary`.
- Produces:
  - `JoinScreen.parse_entry(text: String) -> Dictionary` with keys `ok: bool`, `args: PackedStringArray`, `error: String`.
  - `JoinScreen.remembered_host() -> String`, `JoinScreen.remember_host(host: String) -> void`.
  - `signal chosen(args: PackedStringArray)` on `JoinScreen`.
  - `GameBootstrap.join_screen_armed(args, default_connect_host, suppressed, args_injected, display_name) -> bool`, static and pure.
  - `GameBootstrap._launch(parsed: Dictionary) -> void`.

**Behavior.** On an interactive launch the screen shows two choices: "Play here" (the old default, focused) and "Join" with a host entry. "Play here" emits `chosen([])`. "Join" validates the entry, remembers it, and emits `chosen(["--connect=<host[:port]>"])`. The bootstrap re-parses those args with `parse_launch_mode`, so the screen produces exactly what the command line would. It never appears for a scripted, headless, test or argument-bearing launch (D-ASK).

- [ ] **Step 1: Write the failing helper tests**

Create `game/tests/test_join_screen.gd`:

```gdscript
extends GdUnitTestSuite

## The join screen (menu system spec, 2026-10-28): one host entry, remembered,
## producing the arguments the command line would. It is shown only on an
## interactive launch (D-ASK).


func test_a_bare_host_becomes_a_connect_argument() -> void:
	var result := JoinScreen.parse_entry("192.168.1.50")

	assert_bool(result["ok"]).is_true()
	assert_array(Array(result["args"])).is_equal(["--connect=192.168.1.50"])


func test_a_host_with_a_port_keeps_it() -> void:
	var result := JoinScreen.parse_entry("  host.example:7788 ")

	assert_bool(result["ok"]).is_true()
	assert_array(Array(result["args"])).is_equal(["--connect=host.example:7788"])


func test_an_empty_entry_is_refused_with_a_reason() -> void:
	var result := JoinScreen.parse_entry("   ")

	assert_bool(result["ok"]).is_false()
	assert_str(result["error"]).is_equal(JoinScreen.EMPTY_HOST_TEXT)


func test_a_non_numeric_port_is_refused() -> void:
	var result := JoinScreen.parse_entry("host:abc")

	assert_bool(result["ok"]).is_false()
	assert_str(result["error"]).is_equal(JoinScreen.BAD_PORT_TEXT)


func test_a_host_with_a_space_in_it_is_refused() -> void:
	assert_bool(JoinScreen.parse_entry("my host")["ok"]).is_false()


func test_the_parsed_arguments_round_trip_through_the_launch_parser() -> void:
	var args: PackedStringArray = JoinScreen.parse_entry("10.0.0.7:9000")["args"]

	var parsed := GameBootstrap.parse_launch_mode(args)

	assert_int(parsed["mode"]).is_equal(GameBootstrap.LaunchMode.REMOTE_CLIENT)
	assert_str(parsed["host"]).is_equal("10.0.0.7")
	assert_int(parsed["port"]).is_equal(9000)


func test_play_here_emits_no_arguments() -> void:
	var screen := JoinScreen.new()
	add_child(auto_free(screen))
	var emitted: Array = []
	screen.chosen.connect(func(args: PackedStringArray) -> void: emitted.append(args))

	screen.play_here()

	assert_int(emitted.size()).is_equal(1)
	assert_int(emitted[0].size()).is_equal(0)


func test_join_with_a_bad_entry_stays_open_and_says_why() -> void:
	var screen := JoinScreen.new()
	add_child(auto_free(screen))
	screen.open()
	var emitted: Array = []
	screen.chosen.connect(func(args: PackedStringArray) -> void: emitted.append(args))

	screen.join("")

	assert_int(emitted.size()).is_equal(0)
	assert_bool(screen.is_open()).is_true()
	assert_str(screen.status_text()).is_equal(JoinScreen.EMPTY_HOST_TEXT)
```

- [ ] **Step 2: Run it to verify it fails**

Run: `scripts/game-tests.sh -a tests/test_join_screen.gd`
Expected: FAIL to parse, `JoinScreen` is not declared.

- [ ] **Step 3: Write `JoinScreen`**

Create `game/ui/join_screen.gd`:

```gdscript
class_name JoinScreen
extends ModalFrame

## The screen a player sees before an arena exists, on an interactive launch with
## no arguments and no default host (menu system spec, 2026-10-28). One entry for
## `host[:port]`, remembered for next time, producing the arguments the command
## line would, so `GameBootstrap` parses the same thing either way. It decides
## nothing about the connection: D-JOIN's waits, reconnects and status overlay
## are the bootstrap's and are untouched.

signal chosen(args: PackedStringArray)

const PANEL_SIZE := Vector2(560.0, 300.0)
const TITLE := "Where to?"
const PLAY_HERE_TEXT := "Play here"
const JOIN_TEXT := "Join"
const HOST_PLACEHOLDER := "host or host:port"
const EMPTY_HOST_TEXT := "Enter a host to join."
const BAD_PORT_TEXT := "The port must be a number."
const BAD_HOST_TEXT := "A host has no spaces."
const REMEMBER_PATH := "user://join.cfg"
const REMEMBER_SECTION := "join"
const REMEMBER_KEY := "last_host"

var _entry: LineEdit = null
var _status_label: Label = null
var _status := ""


## Pure: the arguments for what the player typed, or the reason they cannot be
## used. An empty `args` on a success never happens; "play here" is its own path.
static func parse_entry(text: String) -> Dictionary:
	var entry := text.strip_edges()
	if entry.is_empty():
		return {"ok": false, "args": PackedStringArray(), "error": EMPTY_HOST_TEXT}
	if " " in entry or "\t" in entry:
		return {"ok": false, "args": PackedStringArray(), "error": BAD_HOST_TEXT}
	var colon := entry.rfind(":")
	if colon != -1 and not entry.substr(colon + 1).is_valid_int():
		return {"ok": false, "args": PackedStringArray(), "error": BAD_PORT_TEXT}
	return {"ok": true, "args": PackedStringArray(["--connect=%s" % entry]), "error": ""}


static func remembered_host() -> String:
	var config := ConfigFile.new()
	if config.load(REMEMBER_PATH) != OK:
		return ""
	return String(config.get_value(REMEMBER_SECTION, REMEMBER_KEY, ""))


static func remember_host(host: String) -> void:
	var config := ConfigFile.new()
	config.set_value(REMEMBER_SECTION, REMEMBER_KEY, host)
	config.save(REMEMBER_PATH)


func open() -> void:
	_status = ""
	visible = true
	_rebuild()


func status_text() -> String:
	return _status


## The old default: host a listen server and play in it.
func play_here() -> void:
	close()
	chosen.emit(PackedStringArray())


func join(text: String) -> void:
	var result := parse_entry(text)
	if not bool(result["ok"]):
		_set_status(String(result["error"]))
		return
	remember_host(text.strip_edges())
	close()
	chosen.emit(result["args"])


func _panel_size() -> Vector2:
	return PANEL_SIZE


func _rebuild() -> void:
	var panel := _rebuild_frame()

	var title := Label.new()
	title.text = TITLE
	title.add_theme_font_size_override("font_size", 30)
	title.position = Vector2(28.0, 18.0)
	title.size = Vector2(PANEL_SIZE.x - 56.0, 42.0)
	panel.add_child(title)

	var play := Button.new()
	play.name = "PlayHere"
	play.text = PLAY_HERE_TEXT
	play.position = Vector2(28.0, 76.0)
	play.size = Vector2(PANEL_SIZE.x - 56.0, 44.0)
	play.pressed.connect(play_here)
	panel.add_child(play)

	_entry = LineEdit.new()
	_entry.name = "Host"
	_entry.placeholder_text = HOST_PLACEHOLDER
	_entry.text = remembered_host()
	_entry.position = Vector2(28.0, 140.0)
	_entry.size = Vector2(PANEL_SIZE.x - 56.0, 40.0)
	_entry.text_submitted.connect(join)
	panel.add_child(_entry)

	var join_button := Button.new()
	join_button.name = "Join"
	join_button.text = JOIN_TEXT
	join_button.position = Vector2(28.0, 192.0)
	join_button.size = Vector2(PANEL_SIZE.x - 56.0, 44.0)
	join_button.pressed.connect(func() -> void: join(_entry.text))
	panel.add_child(join_button)

	_status_label = Label.new()
	_status_label.text = _status
	_status_label.position = Vector2(28.0, 246.0)
	_status_label.size = Vector2(PANEL_SIZE.x - 56.0, 28.0)
	panel.add_child(_status_label)

	play.grab_focus()


func _reset_state() -> void:
	_entry = null
	_status_label = null
	_status = ""


func _set_status(text: String) -> void:
	_status = text
	if _status_label != null:
		_status_label.text = text
```

- [ ] **Step 4: Run it to verify it passes**

Run: `scripts/game-tests.sh -a tests/test_join_screen.gd`
Expected: PASS, 8 cases.

- [ ] **Step 5: Write the failing arming tests**

Append to `game/tests/test_game_bootstrap_launch_mode.gd`:

```gdscript
func test_the_join_screen_is_armed_only_for_an_interactive_launch() -> void:
	var no_args := PackedStringArray()

	assert_bool(GameBootstrap.join_screen_armed(no_args, "", false, false, "x11")).is_true()
	assert_bool(GameBootstrap.join_screen_armed(no_args, "", false, false, "android")).is_true()


func test_the_join_screen_is_never_armed_for_a_scripted_or_headless_launch() -> void:
	var no_args := PackedStringArray()
	var with_args := PackedStringArray(["--server"])

	assert_bool(GameBootstrap.join_screen_armed(with_args, "", false, false, "x11")).is_false()
	assert_bool(GameBootstrap.join_screen_armed(no_args, "192.168.1.50", false, false, "x11")).is_false()
	assert_bool(GameBootstrap.join_screen_armed(no_args, "", true, false, "x11")).is_false()
	assert_bool(GameBootstrap.join_screen_armed(no_args, "", false, true, "x11")).is_false()
	assert_bool(GameBootstrap.join_screen_armed(no_args, "", false, false, "headless")).is_false()
```

Run: `scripts/game-tests.sh -a tests/test_game_bootstrap_launch_mode.gd`
Expected: FAIL, `join_screen_armed` is not declared.

- [ ] **Step 6: Add `join_screen_armed` and split `_ready()`**

In `game/net/game_bootstrap.gd`, add next to the other pure launch predicates (after `bottom_auto_answers`):

```gdscript
## Whether this launch shows the join screen before building the arena (menu
## system spec, 2026-10-28; D-ASK). Only a launch with a player at the keys: no
## arguments, no default host, not a tool main's scripted capture (`suppressed`),
## not a test that injected its own arguments (`args_injected`), and a real
## display, so a headless server, CI and every test never see it. Pure for
## `origin_armed`'s reason.
static func join_screen_armed(
	args: PackedStringArray,
	default_connect_host: String,
	suppressed: bool,
	args_injected: bool,
	display_name: String
) -> bool:
	return (
		args.is_empty()
		and default_connect_host.is_empty()
		and not suppressed
		and not args_injected
		and display_name != "headless"
	)
```

Then split `_ready()` (currently `game_bootstrap.gd:371-443`): everything from `_mode = parsed["mode"]` to the end moves, unchanged, into `_launch`. The new `_ready` keeps the settings read and the parse, then either shows the screen or launches:

```gdscript
func _ready() -> void:
	var default_connect_host := (
		String(ProjectSettings.get_setting_with_override(DEFAULT_CONNECT_HOST_SETTING))
		. strip_edges()
	)
	var args := _launch_args if _launch_args_set else OS.get_cmdline_user_args()
	if join_screen_armed(
		args, default_connect_host, suppress_intro, _launch_args_set, DisplayServer.get_name()
	):
		_show_join_screen()
		return
	_launch(_parse_with_settings(args))


## The launch arguments, parsed with the project's connect defaults. Shared by
## `_ready` and the join screen's answer, so the two cannot disagree.
func _parse_with_settings(args: PackedStringArray) -> Dictionary:
	var default_connect_host := (
		String(ProjectSettings.get_setting_with_override(DEFAULT_CONNECT_HOST_SETTING))
		. strip_edges()
	)
	var default_connect_port := int(
		ProjectSettings.get_setting_with_override(DEFAULT_CONNECT_PORT_SETTING)
	)
	return parse_launch_mode(
		args, OS.get_environment(ORACLE_TOKEN_ENV), default_connect_host, default_connect_port
	)


func _show_join_screen() -> void:
	var layer := CanvasLayer.new()
	layer.name = "JoinLayer"
	var screen := JoinScreen.new()
	screen.name = "JoinScreen"
	layer.add_child(screen)
	add_child(layer)
	screen.chosen.connect(_on_join_chosen.bind(layer))
	screen.open()


func _on_join_chosen(args: PackedStringArray, layer: CanvasLayer) -> void:
	layer.queue_free()
	_launch(_parse_with_settings(args))


## The arena-building body `_ready` used to hold, taking the parsed launch.
func _launch(parsed: Dictionary) -> void:
	_mode = parsed["mode"]
	_debug_categories = parsed["max_categories"]
	arena = load(ARENA_SCENE).instantiate()
	add_child(arena)
	# ... every remaining line of the old `_ready`, from
	# `arena.turn_controller.enabled = bool(parsed["turn_based"])` to the end,
	# moved here verbatim.
```

The last comment stands for an exact move, not a placeholder: cut lines `389-443` of the old function (from `arena.turn_controller.enabled = bool(parsed["turn_based"])` through the `_start_bot(parsed)` block) and paste them under the three lines above, unchanged. Do not edit a line of them. `_launch_args_set` stays `false` for a launch the join screen answered, so `local_record_path` still treats it as a real interactive launch and the offline record is kept.

- [ ] **Step 7: Run the launch suites**

Run: `scripts/game-tests.sh -a tests/test_game_bootstrap_launch_mode.gd`, then every `test_game_bootstrap_*.gd` with `-a`, then `scripts/game-tests.sh`
Expected: PASS. The existing bootstrap suites inject launch args or run headless, so none of them shows the screen. If one fails because the screen appeared, that suite is missing `use_launch_args` and the fix is in the suite, not in the arming rule.

- [ ] **Step 8: Confirm the scripted paths are untouched**

Run: `scripts/loop-test.sh` and `scripts/ci-local.sh game`
Expected: both green. They start with arguments and a headless display and never reach the screen.

- [ ] **Step 9: Commit**

```bash
git add game/ui/join_screen.gd game/ui/join_screen.gd.uid game/tests/test_join_screen.gd game/tests/test_join_screen.gd.uid game/net/game_bootstrap.gd game/tests/test_game_bootstrap_launch_mode.gd
git commit -m "feat(game): add the join screen and split GameBootstrap._ready into parse and launch"
```

---

## Self-Review

**Spec coverage.**
- Frame as a base class with hooks, no ordering, no hold: Task 1.
- `MODAL` and `DOCKED`, scroll region: Task 1.
- Migration of the four scaling screens as a pure refactor: Task 2.
- Migration of the three non-scaling screens, with the phone scale change stated: Task 3.
- `BattleActionMenu` docked: Task 4.
- Join screen, remembered host, same `parsed` as the CLI, arming rule, `_launch` extraction: Task 5.
- Nothing builds a modifier concept, an arbiter, touch paging, host-with-oracle fields or discovery: none appears in any task.
- No `D-*` is touched: Global Constraints says to stop and escalate if a task needs it.

**Placeholder scan.** One place reads like a placeholder and is not: Task 5 Step 6's `_launch` body is an instruction to move lines `389-443` verbatim. It is a cut-and-paste with exact start and end markers, because retyping 55 unchanged lines would risk a transcription error in the most load-bearing function in the file. No `TBD` or `TODO` remains.

**Type consistency.** `_rebuild_frame() -> ColorRect` is used the same way in Tasks 2 to 5. `_fit_to(Vector2)` is the test seam in Tasks 1, 3 and 4. `_reset_state()` is the only close hook. `PANEL_SIZE` stays a per-screen constant and `_panel_size()` returns it. `chosen(args: PackedStringArray)` is emitted by `play_here` and `join` and consumed by `_on_join_chosen`.

**Known risks the implementer should watch.**
- A `.gd.uid` file must accompany each new script, or the import step on a fresh checkout will not resolve the `class_name`.
- `scripts/game-tests.sh` runs every tracked suite, so a new file under `game/tests/` that is not a suite will be run as one. All new files here are suites.
- Task 3 is the only task with a visible change. Its PR body must say so.
- Task 5 adds one click to a plain desktop launch. The operator can veto it at ticket hardening by changing `join_screen_armed`; the rest of the task stands without it.
