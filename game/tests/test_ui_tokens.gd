extends GdUnitTestSuite

# RFC 0018 S2 (#1075): one token set (`UITokens`), one project theme built from
# it (`isekai_theme.tres`), and two committed fonts. The theme cannot import
# script constants, so its values duplicate the tokens; the drift cases below
# pin the duplicated entries so a change to one side fails until the other
# follows.

const THEME_PATH := "res://ui/isekai_theme.tres"
const SANS_PATH := "res://assets/fonts/Inter-Regular.ttf"
const SERIF_PATH := "res://assets/fonts/SourceSerif4-Regular.ttf"
const SANS_LICENCE := "res://assets/fonts/Inter-OFL.txt"
const SERIF_LICENCE := "res://assets/fonts/SourceSerif4-OFL.txt"
const LICENCE_MARKER := "SIL OPEN FONT LICENSE"
## The theme's Label variations and the type-scale size each one carries.
const LABEL_VARIATIONS := {
	"CaptionLabel": UITokens.FONT_CAPTION,
	"LeadLabel": UITokens.FONT_LABEL,
	"HeadingLabel": UITokens.FONT_HEADING,
	"TitleLabel": UITokens.FONT_TITLE,
	"DisplayLabel": UITokens.FONT_DISPLAY,
	"CardLabel": UITokens.FONT_TITLE,
}
## The non-ASCII characters the game's scripts held on 2026-11-15, as code
## points so this file does not supply them to its own scan. The glyph scan must
## find at least these, so it cannot pass by scanning nothing.
const KNOWN_GLYPHS: Array[int] = [
	0x00D7, 0x2013, 0x2014, 0x2022, 0x2026, 0x00B2, 0x2212, 0x2190, 0x2191, 0x2192, 0x2193
]
## The serif is only used for cards, so it owes only card punctuation.
const SERIF_GLYPHS: Array[int] = [0x2014, 0x2022, 0x2026, 0x00D7, 0x2013]
const WCAG_TEXT_CONTRAST := 4.5
## Disabled text is exempt from 4.5; this keeps it from drifting into the panel.
const DISABLED_INK_FLOOR := 4.0
const BUTTON_PIN_HEIGHT_PX := 30.0
const LINE_EDIT_MAX_HEIGHT_PX := 38.0
const ACTOR_BAR_HEIGHT_PX := 4.0
const BUTTON_HORIZONTAL_PADDING_PX := 8.0
## D-POOLHUE: two colours read apart when their hues are this far apart on the
## colour wheel, or failing that their saturations are this far apart.
const MIN_HUE_GAP_DEG := 30.0
const MIN_SATURATION_GAP := 0.25
## The title colours RFC 0018 A1 (#1078) retired, each too near a pool hue.
const RETIRED_LEVEL_UP_GOLD := Color(0.84, 0.67, 0.3)
const RETIRED_GAME_OVER_RED := Color(0.95, 0.43, 0.4)


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_the_token_script_defines_every_named_token() -> void:
	var constants := (load("res://ui/ui_tokens.gd") as Script).get_script_constant_map()
	for token: String in [
		"BACKDROP",
		"GROUND_DEEP",
		"GROUND_PANEL",
		"GROUND_RAISED",
		"GROUND_HOVER",
		"GROUND_DISABLED",
		"BORDER",
		"INK",
		"INK_MUTED",
		"INK_DISABLED",
		"INK_SELECTION",
		"POOL_HP",
		"POOL_HP_TRACK",
		"POOL_WILL",
		"POOL_WILL_TRACK",
		"POOL_MANA",
		"POOL_MANA_TRACK",
		"POOL_BODY",
		"POOL_BODY_TRACK",
		"ALARM",
		"ACCENT",
		"GROUND_GAME_OVER",
	]:
		assert_bool(constants.has(token)).override_failure_message(token).is_true()
		assert_bool(constants.get(token) is Color).override_failure_message(token).is_true()


func test_every_pool_hue_clears_the_contrast_floor_on_the_panel() -> void:
	assert_float(UITokens.MIN_POOL_CONTRAST).is_equal(4.5)
	for hue: Color in _pool_hues():
		var ratio := contrast(hue, UITokens.GROUND_PANEL)
		(
			assert_float(ratio)
			. override_failure_message("%s is %.2f:1 on the panel" % [hue.to_html(), ratio])
			. is_greater_equal(UITokens.MIN_POOL_CONTRAST)
		)


func test_the_pool_hues_are_distinct_and_mana_is_not_white() -> void:
	var hues := _pool_hues()
	for i: int in hues.size():
		for j: int in range(i + 1, hues.size()):
			assert_bool(hues[i].is_equal_approx(hues[j])).is_false()
	assert_bool(UITokens.POOL_MANA.is_equal_approx(Color.WHITE)).is_false()


func test_ink_clears_text_contrast_on_every_ground_a_control_renders_it_on() -> void:
	for ground: Color in [
		UITokens.GROUND_PANEL,
		UITokens.GROUND_RAISED,
		UITokens.GROUND_HOVER,
		UITokens.GROUND_DEEP,
	]:
		assert_float(contrast(UITokens.INK, ground)).is_greater_equal(WCAG_TEXT_CONTRAST)
	for ground: Color in [UITokens.GROUND_PANEL, UITokens.GROUND_DEEP]:
		assert_float(contrast(UITokens.INK_MUTED, ground)).is_greater_equal(WCAG_TEXT_CONTRAST)
	assert_float(contrast(UITokens.INK_DISABLED, UITokens.GROUND_PANEL)).is_greater_equal(
		DISABLED_INK_FLOOR
	)


## RFC 0018 A1 (#1078): the title accent reads on both panel grounds, and the
## game-over ground carries the body and muted ink.
func test_the_accent_and_inks_clear_text_contrast_on_both_panel_grounds() -> void:
	for ground: Color in [UITokens.GROUND_PANEL, UITokens.GROUND_GAME_OVER]:
		assert_float(contrast(UITokens.ACCENT, ground)).is_greater_equal(WCAG_TEXT_CONTRAST)
	assert_float(contrast(UITokens.INK, UITokens.GROUND_GAME_OVER)).is_greater_equal(
		WCAG_TEXT_CONTRAST
	)
	assert_float(contrast(UITokens.INK_MUTED, UITokens.GROUND_GAME_OVER)).is_greater_equal(
		WCAG_TEXT_CONTRAST
	)


## D-POOLHUE: the accent is never mistaken for a pool hue.
func test_the_accent_reads_apart_from_every_pool_hue() -> void:
	for hue: Color in _pool_hues():
		(
			assert_bool(reads_apart(UITokens.ACCENT, hue))
			. override_failure_message(
				"ACCENT %s is too near %s" % [UITokens.ACCENT.to_html(), hue.to_html()]
			)
			. is_true()
		)


## The check can fail: both colours A1 retired sit on a pool hue.
func test_reads_apart_fails_the_retired_title_colours() -> void:
	assert_bool(reads_apart(RETIRED_LEVEL_UP_GOLD, UITokens.POOL_BODY)).is_false()
	assert_bool(reads_apart(RETIRED_GAME_OVER_RED, UITokens.POOL_HP)).is_false()
	assert_bool(reads_apart(Color.RED, Color.BLUE)).is_true()
	assert_bool(reads_apart(Color(0.5, 0.5, 0.5), Color.RED)).is_true()
	# The hue gap is circular: 7 and 353 degrees are 14 apart, not 346.
	(
		assert_bool(reads_apart(Color.from_hsv(0.02, 1.0, 1.0), Color.from_hsv(0.98, 1.0, 1.0)))
		. is_false()
	)


func test_the_contrast_helper_reads_the_wcag_extremes() -> void:
	assert_float(contrast(Color.WHITE, Color.BLACK)).is_equal_approx(21.0, 0.01)
	assert_float(contrast(Color.BLACK, Color.WHITE)).is_equal_approx(21.0, 0.01)
	assert_float(contrast(Color("777777"), Color("777777"))).is_equal_approx(1.0, 0.001)


func test_the_type_scale_has_at_most_six_ascending_sizes() -> void:
	var scale := UITokens.TYPE_SCALE
	assert_int(scale.size()).is_less_equal(6)
	for i: int in range(1, scale.size()):
		assert_int(scale[i]).is_greater(scale[i - 1])
	(
		assert_array(scale)
		. contains(
			[
				UITokens.FONT_CAPTION,
				UITokens.FONT_BODY,
				UITokens.FONT_LABEL,
				UITokens.FONT_HEADING,
				UITokens.FONT_TITLE,
				UITokens.FONT_DISPLAY,
			]
		)
	)


func test_spacing_ascends_and_sizes_are_positive() -> void:
	var spacing := UITokens.SPACING
	assert_int(spacing.size()).is_greater(1)
	assert_int(spacing[0]).is_greater(0)
	for i: int in range(1, spacing.size()):
		assert_int(spacing[i]).is_greater(spacing[i - 1])
	for panel: Vector2 in [UITokens.PANEL_SM, UITokens.PANEL_MD, UITokens.PANEL_LG]:
		assert_bool(panel.x > 0.0 and panel.y > 0.0).is_true()
	for height: float in [
		UITokens.BUTTON_HEIGHT_COMPACT, UITokens.BUTTON_HEIGHT, UITokens.BUTTON_HEIGHT_TOUCH
	]:
		assert_float(height).is_greater(0.0)
	assert_float(UITokens.BUTTON_MIN_WIDTH).is_greater(0.0)


func test_the_project_is_wired_to_the_theme_and_the_sans() -> void:
	assert_bool(load(THEME_PATH) is Theme).is_true()
	assert_str(String(ProjectSettings.get_setting("gui/theme/custom", ""))).is_equal(THEME_PATH)
	assert_str(String(ProjectSettings.get_setting("gui/theme/custom_font", ""))).is_equal(SANS_PATH)
	# R2: sizes come from the type scale, never from scaling a small font up.
	assert_float(float(ProjectSettings.get_setting("gui/theme/default_theme_scale", 1.0))).is_equal(
		1.0
	)


func test_the_theme_sizes_match_the_type_scale() -> void:
	var theme := _theme()
	assert_int(theme.default_font_size).is_equal(UITokens.FONT_BODY)
	for type_name: String in ["Button", "LineEdit", "Label"]:
		assert_int(theme.get_font_size("font_size", type_name)).is_equal(UITokens.FONT_BODY)
	for variation: String in LABEL_VARIATIONS:
		assert_int(theme.get_font_size("font_size", variation)).is_equal(
			LABEL_VARIATIONS[variation]
		)
		assert_str(String(theme.get_type_variation_base(variation))).is_equal("Label")
	for type_name: String in theme.get_font_size_type_list():
		for size_name: String in theme.get_font_size_list(type_name):
			var size := theme.get_font_size(size_name, type_name)
			(
				assert_array(UITokens.TYPE_SCALE)
				. override_failure_message("%s/%s is %d" % [type_name, size_name, size])
				. contains([size])
			)


func test_the_theme_colours_match_the_tokens() -> void:
	var theme := _theme()
	var button_grounds := {
		"normal": UITokens.GROUND_RAISED,
		"hover": UITokens.GROUND_HOVER,
		"pressed": UITokens.GROUND_DEEP,
		"disabled": UITokens.GROUND_DISABLED,
	}
	for box: String in button_grounds:
		_assert_ground(theme, "Button", box, button_grounds[box])
	var button_inks := {
		"font_color": UITokens.INK,
		"font_hover_color": UITokens.INK,
		"font_pressed_color": UITokens.INK,
		"font_focus_color": UITokens.INK,
		"font_disabled_color": UITokens.INK_DISABLED,
	}
	for ink: String in button_inks:
		_assert_theme_color(theme, ink, "Button", button_inks[ink])
	_assert_theme_color(theme, "font_color", "LineEdit", UITokens.INK)
	_assert_theme_color(theme, "caret_color", "LineEdit", UITokens.INK)
	_assert_ground(theme, "LineEdit", "normal", UITokens.GROUND_DEEP)
	_assert_ground(theme, "ProgressBar", "fill", UITokens.INK_MUTED)
	_assert_ground(theme, "ProgressBar", "background", UITokens.GROUND_DEEP)
	_assert_theme_color(theme, "font_color", "Label", UITokens.INK)


func test_the_theme_fonts_are_the_committed_pair() -> void:
	var theme := _theme()
	assert_object(theme.default_font).is_not_null()
	assert_str(theme.default_font.resource_path).is_equal(SANS_PATH)
	assert_str(theme.get_font("font", "CardLabel").resource_path).is_equal(SERIF_PATH)


func test_a_bare_button_stays_under_the_smallest_pinned_height() -> void:
	var button: Button = auto_free(Button.new())
	button.text = "Wg"
	add_child(button)
	# A minimum size read in the call that adds the node is stale in 4.7.2.
	await get_tree().process_frame
	var minimum := button.get_minimum_size()
	assert_float(minimum.y).is_less_equal(BUTTON_PIN_HEIGHT_PX)
	var font := button.get_theme_font("font")
	var text_width := (
		font
		. get_string_size(
			"Wg", HORIZONTAL_ALIGNMENT_LEFT, -1, button.get_theme_font_size("font_size")
		)
		. x
	)
	assert_float(minimum.x).is_equal_approx(text_width + BUTTON_HORIZONTAL_PADDING_PX, 1.0)


func test_a_bare_line_edit_and_progress_bar_stay_inside_their_pins() -> void:
	var line_edit: LineEdit = auto_free(LineEdit.new())
	var bar: ProgressBar = auto_free(ProgressBar.new())
	bar.show_percentage = false
	add_child(line_edit)
	add_child(bar)
	await get_tree().process_frame
	assert_float(line_edit.get_minimum_size().y).is_less_equal(LINE_EDIT_MAX_HEIGHT_PX)
	assert_float(bar.get_minimum_size().y).is_less_equal(ACTOR_BAR_HEIGHT_PX)


func test_both_fonts_ship_with_their_licence() -> void:
	for pair: Array in [[SANS_PATH, SANS_LICENCE], [SERIF_PATH, SERIF_LICENCE]]:
		assert_bool(FileAccess.file_exists(pair[0])).override_failure_message(pair[0]).is_true()
		var licence := FileAccess.get_file_as_string(pair[1])
		assert_bool(licence.contains(LICENCE_MARKER)).override_failure_message(pair[1]).is_true()


func test_both_fonts_import_as_msdf_font_files() -> void:
	for path: String in [SANS_PATH, SERIF_PATH]:
		var font: Variant = load(path)
		assert_bool(font is FontFile).override_failure_message(path).is_true()
		if font is FontFile:
			(
				assert_bool((font as FontFile).multichannel_signed_distance_field)
				. override_failure_message(path)
				. is_true()
			)


func test_the_sans_covers_every_character_the_scripts_use() -> void:
	var glyphs := scanned_glyphs()
	for known: int in KNOWN_GLYPHS:
		(
			assert_bool(glyphs.has(char(known)))
			. override_failure_message("scan missed U+%04X" % known)
			. is_true()
		)
	var sans: FontFile = load(SANS_PATH)
	var missing: Array[String] = []
	for glyph: String in glyphs:
		if not sans.has_char(glyph.unicode_at(0)):
			missing.append("U+%04X" % glyph.unicode_at(0))
	assert_array(missing).is_empty()


func test_the_serif_covers_card_punctuation() -> void:
	var serif: FontFile = load(SERIF_PATH)
	for glyph: int in SERIF_GLYPHS:
		assert_bool(serif.has_char(glyph)).override_failure_message("U+%04X" % glyph).is_true()


## Every distinct non-ASCII character in every `.gd` under `game/` except the
## addons, comments and strings included.
func scanned_glyphs() -> Dictionary:
	var scripts: Array[String] = []
	SourceSweep.collect_gd_files("res://", ["res://addons"], scripts)
	var found := {}
	for file_path: String in scripts:
		var text := FileAccess.get_file_as_string(file_path)
		for index: int in text.length():
			if text.unicode_at(index) > 127:
				found[text[index]] = true
	return found


## RFC 0018 H2 (#1085): the status strip fits a phone HUD at scale 1.0. Its rows
## are compact on purpose (a disclosure, not an action), and the height token is at
## least the worst state built from the other tokens: four rows, "+N more" and one
## three-line callout or detail (#1171), each behind a `SPACE_1` gap. The compact tokens keep
## their own relations.
func test_status_strip_tokens_fit_a_phone_hud() -> void:
	assert_int(UITokens.STATUS_MAX_ENTRIES).is_less_equal(4)
	assert_float(UITokens.STATUS_ROW_HEIGHT).is_greater_equal(UITokens.BUTTON_HEIGHT_COMPACT)
	assert_float(UITokens.STATUS_ROW_HEIGHT).is_less(UITokens.BUTTON_HEIGHT_TOUCH)
	var line := UITokens.STATUS_CAPTION_LINE_PX
	var rows := UITokens.STATUS_MAX_ENTRIES
	# The in-strip worst: a lead gap, four rows and gaps, "+N more", and ONE of a three-line
	# callout or detail (they are mutually exclusive, and the list is an overlay, not in the strip).
	var budget := (
		UITokens.SPACE_1
		+ rows * UITokens.STATUS_ROW_HEIGHT
		+ (rows - 1) * UITokens.SPACE_1
		+ (UITokens.SPACE_1 + line)
		+ (UITokens.SPACE_1 + UITokens.STATUS_DETAIL_LINES * line)
	)
	assert_float(budget).is_equal_approx(208.0, 0.001)
	assert_float(UITokens.STATUS_STRIP_MAX_HEIGHT).is_greater_equal(budget)
	assert_float(UITokens.STATUS_CAPTION_LINE_PX).is_less(UITokens.STATUS_COMPACT_ROW_HEIGHT)
	assert_float(UITokens.STATUS_COMPACT_ROW_HEIGHT).is_less(UITokens.STATUS_ROW_HEIGHT)
	assert_float(UITokens.STATUS_COMPACT_UNIT_PX).is_equal(
		UITokens.STATUS_COMPACT_ROW_HEIGHT + UITokens.SPACE_1
	)
	assert_float(UITokens.STATUS_SUMMARY_MIN_ROOM_PX).is_equal(
		UITokens.STATUS_CAPTION_LINE_PX + UITokens.SPACE_1
	)
	assert_float(UITokens.STATUS_SUMMARY_MIN_ROOM_PX).is_less(UITokens.STATUS_COMPACT_UNIT_PX)
	assert_int(UITokens.STATUS_SUMMARY_MAX_CHARS).is_greater(0)
	# The list is an overlay, not an in-strip block, so it has no line-count token.
	assert_bool((UITokens as Script).get_script_constant_map().has("STATUS_LIST_LINES")).is_false()


## RFC 0018 H2 (#1085, R2′, round 3): the open list's opaque ground and the fewest lines the
## panel's column must offer before the list stays in it.
func test_the_status_lists_ground_is_opaque_and_its_column_minimum_is_small() -> void:
	var solid := UITokens.GROUND_PANEL_SOLID
	var panel := UITokens.GROUND_PANEL
	assert_float(solid.r).is_equal(panel.r)
	assert_float(solid.g).is_equal(panel.g)
	assert_float(solid.b).is_equal(panel.b)
	assert_float(solid.a).is_equal(1.0)
	assert_float(panel.a).is_equal_approx(0.98, 0.0001)
	assert_int(UITokens.STATUS_LIST_MIN_LINES).is_greater_equal(1)
	assert_float(UITokens.STATUS_LIST_MIN_LINES * UITokens.STATUS_COMPACT_UNIT_PX).is_less(
		SkillRow.design_height()
	)


## WCAG 2.x contrast ratio of two opaque colours.
func contrast(a: Color, b: Color) -> float:
	var la := _luminance(a)
	var lb := _luminance(b)
	return (maxf(la, lb) + 0.05) / (minf(la, lb) + 0.05)


## True when two colours read apart: a circular hue gap of at least
## `MIN_HUE_GAP_DEG`, or a saturation gap of at least `MIN_SATURATION_GAP`.
func reads_apart(a: Color, b: Color) -> bool:
	var hue_gap := absf(a.h - b.h)
	var hue_gap_deg := minf(hue_gap, 1.0 - hue_gap) * 360.0
	return hue_gap_deg >= MIN_HUE_GAP_DEG or absf(a.s - b.s) >= MIN_SATURATION_GAP


func _luminance(color: Color) -> float:
	var channels: Array[float] = []
	for channel: float in [color.r, color.g, color.b]:
		channels.append(
			channel / 12.92 if channel <= 0.04045 else pow((channel + 0.055) / 1.055, 2.4)
		)
	return 0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2]


func _pool_hues() -> Array[Color]:
	return [
		UITokens.POOL_HP,
		UITokens.POOL_WILL,
		UITokens.POOL_MANA,
		UITokens.POOL_BODY,
		UITokens.ALARM,
	]


func _theme() -> Theme:
	return load(THEME_PATH) as Theme


func _assert_ground(theme: Theme, type_name: String, box: String, expected: Color) -> void:
	var style := theme.get_stylebox(box, type_name) as StyleBoxFlat
	assert_object(style).override_failure_message("%s/%s" % [type_name, box]).is_not_null()
	if style != null:
		(
			assert_bool(style.bg_color.is_equal_approx(expected))
			. override_failure_message(
				"%s/%s is %s, token %s" % [type_name, box, style.bg_color, expected]
			)
			. is_true()
		)


func _assert_theme_color(theme: Theme, name: String, type_name: String, expected: Color) -> void:
	var actual := theme.get_color(name, type_name)
	(
		assert_bool(actual.is_equal_approx(expected))
		. override_failure_message("%s/%s is %s, token %s" % [type_name, name, actual, expected])
		. is_true()
	)


func test_pool_panel_tokens_fit_a_corner_hud() -> void:
	# RFC 0018 H1 (#1082): the panel is a corner HUD, pinned narrow so the bars
	# never collapse, with bars at least as tall as the actor's own bars.
	assert_float(UITokens.PANEL_POOLS.x).is_less_equal(224.0)
	assert_float(UITokens.POOL_BAR_HEIGHT).is_greater(0.0)
	assert_float(UITokens.POOL_BAR_HEIGHT).is_greater_equal(8.0)


func test_skill_row_tokens_fit_under_the_pool_rows() -> void:
	# RFC 0018 H3 (#1087): the row sits under the pool rows at the panel's inner width, and
	# its line cap covers the held cap at floor 10, so a full held set shows with no "+N".
	assert_float(UITokens.SKILL_ROW_WIDTH).is_less_equal(
		UITokens.PANEL_POOLS.x - UITokens.SPACE_2 * 2.0
	)
	assert_float(UITokens.SKILL_ROW_HEADER_HEIGHT).is_greater(0.0)
	assert_float(UITokens.SKILL_ROW_LINE_HEIGHT).is_greater(0.0)
	assert_float(UITokens.SKILL_ROW_REASON_HEIGHT).is_greater(0.0)
	assert_float(UITokens.SKILL_ROW_ARMED_WIDTH).is_greater(0.0)
	assert_int(UITokens.SKILL_ROW_MAX_SHOWN).is_greater_equal(HeldCap.for_floor(10))


# RFC 0018 A2 (#1079): the bespoke surfaces draw from the tokens below.


func test_caution_keeps_the_break_orange_and_clears_the_text_floor() -> void:
	# The orange the break line and the infusion hint have always drawn. It is
	# not `ALARM`, which reads under the text floor on the grounds a button uses.
	assert_bool(UITokens.CAUTION.is_equal_approx(Color(0.95, 0.62, 0.32, 1.0))).is_true()
	assert_float(contrast(UITokens.CAUTION, UITokens.GROUND_RAISED)).is_greater_equal(
		WCAG_TEXT_CONTRAST
	)
	assert_float(contrast(UITokens.CAUTION, UITokens.GROUND_HOVER)).is_greater_equal(
		WCAG_TEXT_CONTRAST
	)
	assert_bool(BreakStatus.STATUS_COLOR.is_equal_approx(UITokens.CAUTION)).is_true()
	assert_bool(BattleInfusionButtons.HINT_COLOR.is_equal_approx(UITokens.CAUTION)).is_true()


func test_the_downed_ground_is_its_own_and_carries_ink_and_alarm() -> void:
	assert_bool(UITokens.GROUND_DOWNED.is_equal_approx(UITokens.GROUND_PANEL)).is_false()
	assert_float(contrast(UITokens.INK, UITokens.GROUND_DOWNED)).is_greater_equal(
		WCAG_TEXT_CONTRAST
	)
	assert_float(contrast(UITokens.ALARM, UITokens.GROUND_DOWNED)).is_greater_equal(
		WCAG_TEXT_CONTRAST
	)


func test_the_four_sign_accents_are_distinct_and_read_on_the_plate() -> void:
	var signs := [
		UITokens.SIGN_STAIRS_DOWN,
		UITokens.SIGN_STAIRS_UP,
		UITokens.SIGN_CLEARED,
		UITokens.SIGN_CHECKPOINT,
	]
	for index: int in signs.size():
		assert_float(contrast(signs[index], UITokens.GROUND_DEEP)).is_greater_equal(
			WCAG_TEXT_CONTRAST
		)
		for other: int in range(index + 1, signs.size()):
			assert_bool(signs[index].is_equal_approx(signs[other])).is_false()


func test_the_touch_overlay_and_the_overlay_ground_are_translucent() -> void:
	for color: Color in [
		UITokens.GROUND_OVERLAY,
		UITokens.TOUCH_PAD,
		UITokens.TOUCH_STICK_BASE,
		UITokens.TOUCH_RING,
		UITokens.TOUCH_BUTTON,
		UITokens.TOUCH_BUTTON_ACTIVE,
		UITokens.TOUCH_TEXT,
		UITokens.TOUCH_TEXT_SHADOW,
	]:
		assert_float(color.a).is_less(1.0)


func test_the_menu_panel_variation_is_a_panel_container_on_the_panel_ground() -> void:
	var theme := _theme()
	assert_str(theme.get_type_variation_base("MenuPanel")).is_equal("PanelContainer")
	_assert_ground(theme, "MenuPanel", "panel", UITokens.GROUND_PANEL)
	var style := theme.get_stylebox("panel", "MenuPanel") as StyleBoxFlat
	assert_object(style).is_not_null()
	if style != null:
		assert_bool(style.border_color.is_equal_approx(UITokens.BORDER)).is_true()
		for margin: float in [
			style.content_margin_left,
			style.content_margin_top,
			style.content_margin_right,
			style.content_margin_bottom,
		]:
			assert_float(margin).is_equal(float(UITokens.SPACE_3))
