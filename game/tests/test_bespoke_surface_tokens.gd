extends GdUnitTestSuite

# RFC 0018 A2 (#1079): the bespoke surfaces draw their colours and font sizes
# from `UITokens`. Unlike `test_ui_color_literals.gd` (a shrink-only baseline
# over `res://ui`), this sweep is zero-tolerance over an explicit list of files
# that span `ui/`, `net/` and `floors/`: a colour literal or an off-scale font
# size literal in any listed file fails.

const SURFACE_SCRIPTS: Array[String] = [
	"res://ui/build_screen.gd",
	"res://ui/downed_panel.gd",
	"res://ui/turn_strip.gd",
	"res://ui/break_status.gd",
	"res://ui/teach_prompt.gd",
	"res://ui/warp_menu.gd",
	"res://ui/death_overlay.gd",
	"res://ui/touch_controls.gd",
	"res://ui/cutscene_controls.gd",
	"res://net/game_bootstrap.gd",
	"res://floors/floor_trigger.gd",
	"res://floors/stairs.gd",
	"res://floors/stairs_up.gd",
	"res://floors/checkpoint.gd",
]
## `touch_controls.gd` is exactly at gdlint's `max-file-lines: 1000` on
## 2026-11-15 and this change leaves it at 999; any sibling edit that adds a net
## line there must fail here before it fails the linter at merge.
const TOUCH_CONTROLS := "res://ui/touch_controls.gd"
const TOUCH_CONTROLS_MAX_LINES := 1000

const FORBIDDEN_PATTERNS: Array[String] = [
	"\\bColor8?\\(",
	"\\bColor\\.[A-Z]",
	'add_theme_font_size_override\\(\\s*"[^"]*"\\s*,\\s*-?\\d',
	"\\bconst\\s+\\w*FONT_SIZE\\w*\\s*(:\\s*\\w+\\s*)?:=\\s*\\d",
]


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_every_listed_surface_exists_and_is_not_empty() -> void:
	for file_path: String in SURFACE_SCRIPTS:
		(
			assert_str(FileAccess.get_file_as_string(file_path))
			. override_failure_message(file_path)
			. is_not_empty()
		)


func test_no_surface_spells_a_colour_or_a_font_size_literal() -> void:
	var offenders: Array[String] = []
	for file_path: String in SURFACE_SCRIPTS:
		var text := FileAccess.get_file_as_string(file_path)
		for pattern_text: String in FORBIDDEN_PATTERNS:
			var pattern := RegEx.create_from_string(pattern_text)
			for line: int in SourceSweep.code_lines_matching(text, pattern):
				offenders.append("%s:%d (%s)" % [file_path, line, pattern_text])
	(
		assert_array(offenders)
		. override_failure_message("use a UITokens constant for these:\n%s" % "\n".join(offenders))
		. is_empty()
	)


## Proves the patterns can fail and ignore comments: a sweep that matched
## nothing would pass the case above for the wrong reason.
func test_the_patterns_flag_a_literal_and_ignore_a_comment() -> void:
	var samples := {
		"var c := Color(0, 0, 0)": 0,
		"var c := Color8(1, 2, 3)": 0,
		"var c := Color.WHITE": 0,
		'label.add_theme_font_size_override("font_size", 17)': 2,
		"const LABEL_FONT_SIZE := 17": 3,
	}
	for sample: String in samples:
		var flagged := 0
		for pattern_text: String in FORBIDDEN_PATTERNS:
			var pattern := RegEx.create_from_string(pattern_text)
			if not SourceSweep.code_lines_matching(sample, pattern).is_empty():
				flagged += 1
		assert_bool(flagged > 0).override_failure_message(sample).is_true()
	for clean: String in [
		"# Color(0, 0, 0) is what this replaced",
		"const LABEL_FONT_SIZE := UITokens.FONT_LABEL",
		'label.add_theme_font_size_override("font_size", UITokens.FONT_BODY)',
		"var c := UITokens.INK  # Color.WHITE once",
	]:
		for pattern_text: String in FORBIDDEN_PATTERNS:
			var pattern := RegEx.create_from_string(pattern_text)
			(
				assert_array(SourceSweep.code_lines_matching(clean, pattern))
				. override_failure_message(clean)
				. is_empty()
			)


func test_touch_controls_stays_within_the_line_cap() -> void:
	var text := FileAccess.get_file_as_string(TOUCH_CONTROLS)
	assert_int(text.count("\n")).is_less_equal(TOUCH_CONTROLS_MAX_LINES)


func test_touch_colours_are_the_touch_tokens() -> void:
	assert_bool(TouchControls.BUTTON_COLOR.is_equal_approx(UITokens.TOUCH_BUTTON)).is_true()
	(
		assert_bool(TouchControls.BUTTON_ACTIVE_COLOR.is_equal_approx(UITokens.TOUCH_BUTTON_ACTIVE))
		. is_true()
	)
	assert_bool(TouchControls.BUTTON_TEXT_COLOR.is_equal_approx(UITokens.TOUCH_TEXT)).is_true()
	assert_bool(TouchControls.STICK_BASE_COLOR.is_equal_approx(UITokens.TOUCH_STICK_BASE)).is_true()
	assert_bool(TouchControls.STICK_RING_COLOR.is_equal_approx(UITokens.TOUCH_RING)).is_true()
	assert_bool(TouchControls.BUTTON_RING_COLOR.is_equal_approx(UITokens.TOUCH_RING)).is_true()
	(
		assert_bool(
			TouchControls.BUTTON_TEXT_SHADOW_COLOR.is_equal_approx(UITokens.TOUCH_TEXT_SHADOW)
		)
		. is_true()
	)
	assert_int(TouchControls.LABEL_FONT_SIZE).is_equal(UITokens.FONT_LABEL)


func test_warp_menu_has_a_titled_panel_over_its_rows() -> void:
	var menu := auto_free(WarpMenu.new()) as WarpMenu
	add_child(menu)
	var panel := menu.get_node("Panel") as PanelContainer
	assert_str(String(panel.theme_type_variation)).is_equal("MenuPanel")
	assert_bool(panel.size.x > 0.0 and panel.size.y > 0.0).is_true()
	var title := menu.get_node("Panel/Body/Title") as Label
	assert_str(title.text).is_equal(WarpMenu.TITLE_TEXT)
	assert_str(String(title.theme_type_variation)).is_equal("HeadingLabel")
	assert_int(title.get_theme_font_size("font_size")).is_equal(UITokens.FONT_HEADING)
	assert_object(menu.get_node("Panel/Body/Rows")).is_not_null()
	assert_array(menu.entries()).is_empty()


func test_downed_panel_draws_the_downed_ground() -> void:
	var panel := auto_free(DownedPanel.new()) as DownedPanel
	add_child(panel)
	var ground := panel.get_node("Panel") as ColorRect
	assert_bool(ground.color.is_equal_approx(UITokens.GROUND_DOWNED)).is_true()
	assert_bool(ground.color.is_equal_approx(UITokens.GROUND_PANEL)).is_false()


func test_build_screen_draws_the_panel_ground() -> void:
	var screen := auto_free(BuildScreen.new()) as BuildScreen
	add_child(screen)
	var panel := screen.get_node("Panel") as ColorRect
	assert_bool(panel.color.is_equal_approx(UITokens.GROUND_PANEL)).is_true()


func test_break_status_is_the_caution_orange() -> void:
	var status := auto_free(BreakStatus.new()) as BreakStatus
	add_child(status)
	var label := status.get_node("Status") as Label
	assert_bool(label.get_theme_color("font_color").is_equal_approx(UITokens.CAUTION)).is_true()
	assert_int(label.get_theme_font_size("font_size")).is_equal(UITokens.FONT_LABEL)
	assert_bool(BreakStatus.STATUS_COLOR.is_equal_approx(UITokens.CAUTION)).is_true()


func test_teach_prompt_is_ink_at_the_label_size() -> void:
	var prompt := auto_free(TeachPrompt.new()) as TeachPrompt
	add_child(prompt)
	var label := prompt.get_node("Prompt") as Label
	assert_bool(label.get_theme_color("font_color").is_equal_approx(UITokens.INK)).is_true()
	assert_int(label.get_theme_font_size("font_size")).is_equal(UITokens.FONT_LABEL)


func test_death_overlay_starts_clear_at_the_display_size() -> void:
	var overlay := auto_free(DeathOverlay.new()) as DeathOverlay
	add_child(overlay)
	assert_float(overlay.dim_alpha()).is_equal(0.0)
	var title := overlay.get_node("Title") as Label
	assert_int(title.get_theme_font_size("font_size")).is_equal(UITokens.FONT_DISPLAY)


func test_stairs_signs_take_their_accents_from_the_tokens() -> void:
	var stairs := auto_free(Stairs.new()) as Stairs
	add_child(stairs)
	var frame := stairs.get_node(FloorTrigger.STAIR_MARKER_NAME) as ColorRect
	assert_float(frame.color.a).is_equal_approx(0.9, 0.001)
	(
		assert_bool(
			Color(frame.color.r, frame.color.g, frame.color.b, 1.0).is_equal_approx(
				UITokens.SIGN_STAIRS_DOWN
			)
		)
		. is_true()
	)
	var subtitle := stairs.get_node(FloorTrigger.SUBTITLE_NAME) as Label
	assert_int(subtitle.get_theme_font_size("font_size")).is_equal(UITokens.FONT_CAPTION)
	stairs.set_floor_clear(true)
	(
		assert_bool(subtitle.get_theme_color("font_color").is_equal_approx(UITokens.SIGN_CLEARED))
		. is_true()
	)


func test_stairs_up_and_checkpoint_take_their_accents_from_the_tokens() -> void:
	var up := auto_free(StairsUp.new()) as StairsUp
	add_child(up)
	var up_frame := up.get_node(FloorTrigger.STAIR_MARKER_NAME) as ColorRect
	(
		assert_bool(
			Color(up_frame.color.r, up_frame.color.g, up_frame.color.b, 1.0).is_equal_approx(
				UITokens.SIGN_STAIRS_UP
			)
		)
		. is_true()
	)
	var checkpoint := auto_free(Checkpoint.new()) as Checkpoint
	add_child(checkpoint)
	var marker := checkpoint.get_node(Checkpoint.MARKER_NAME) as ColorRect
	(
		assert_bool(
			Color(marker.color.r, marker.color.g, marker.color.b, 1.0).is_equal_approx(
				UITokens.SIGN_CHECKPOINT
			)
		)
		. is_true()
	)


func test_turn_strip_panel_is_the_overlay_ground_with_muted_away_line() -> void:
	var strip := auto_free(TurnStrip.new()) as TurnStrip
	add_child(strip)
	var panel := strip.get_node("Panel") as PanelContainer
	var style := panel.get_theme_stylebox("panel") as StyleBoxFlat
	assert_bool(style != null and style.bg_color.is_equal_approx(UITokens.GROUND_OVERLAY)).is_true()
	var away := strip.find_child("Away", true, false) as Label
	assert_object(away).is_not_null()
	if away != null:
		(
			assert_bool(away.get_theme_color("font_color").is_equal_approx(UITokens.INK_MUTED))
			. is_true()
		)


func test_client_connection_status_is_the_panel_ground_at_the_label_size() -> void:
	var bootstrap: GameBootstrap = auto_free(GameBootstrap.new())
	bootstrap._show_client_status("waiting")
	var panel := bootstrap.get_node("ClientConnectionStatus/Panel") as ColorRect
	assert_bool(panel.color.is_equal_approx(UITokens.GROUND_PANEL)).is_true()
	var message := bootstrap.get_node("ClientConnectionStatus/Message") as Label
	assert_int(message.get_theme_font_size("font_size")).is_equal(UITokens.FONT_LABEL)
	assert_bool(message.get_theme_color("font_color").is_equal_approx(UITokens.INK)).is_true()
