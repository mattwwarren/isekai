extends GdUnitTestSuite

## ModalFrame (menu system spec, 2026-10-28): the backdrop, panel, fit to the
## viewport and `is_open`/`close` every local menu draws on. The frame holds no
## ordering and no hold logic, so nothing here opens a second modal.

const REFERENCE_VIEWPORT := Vector2(1152.0, 648.0)
const PHONE_VIEWPORT := Vector2(2640.0, 1080.0)
## A short phone in landscape: wide enough for a 1.67 width scale, too short
## for a 500 px panel at that scale (#920).
const SHORT_PHONE_VIEWPORT := Vector2(1920.0, 720.0)
const TALL_PANEL := Vector2(760.0, 500.0)
const WIDTH_SCALE_1920 := 1920.0 / 1152.0


class Probe:
	extends ModalFrame

	var reset_calls := 0
	var scales := true
	var clamps := false
	var panel_dims := Vector2(700.0, 360.0)

	func _panel_size() -> Vector2:
		return panel_dims

	func _scales_with_viewport() -> bool:
		return scales

	func _clamps_to_viewport_height() -> bool:
		return clamps

	func _reset_state() -> void:
		reset_calls += 1


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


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
	assert_vector(scroll.size).is_equal_approx(
		Vector2(500.0 - inset, 200.0 - inset), Vector2.ONE * 0.001
	)


func test_the_battle_menu_is_docked_at_the_pinned_position_of_the_infused_frame() -> void:
	var menu := BattleActionMenu.new()
	add_child(auto_free(menu))
	menu._fit_to(REFERENCE_VIEWPORT)

	assert_int(menu.presentation).is_equal(ModalFrame.Presentation.DOCKED)
	assert_int(menu.mouse_filter).is_equal(Control.MOUSE_FILTER_IGNORE)
	assert_object(menu._backdrop).is_null()
	## The panel is `BattleActionMenu.PANEL_SIZE` tall (infused region plus hold row), so the
	## dock is 648 - PANEL_SIZE.y - PANEL_MARGIN_PX on the reference viewport.
	var docked_y := 648.0 - BattleActionMenu.PANEL_SIZE.y - BattleActionMenu.PANEL_MARGIN_PX
	var docked_x := (REFERENCE_VIEWPORT.x - BattleActionMenu.PANEL_SIZE.x) * 0.5
	assert_vector(menu._panel.position).is_equal_approx(
		Vector2(docked_x, docked_y), Vector2.ONE * 0.001
	)


## The height clamp (#920): a frame that opts in caps its panel scale so the
## panel fits the viewport height, after the width scale.
func _clamped_probe(
	presentation := ModalFrame.Presentation.MODAL, clamps := true, scales := true
) -> Probe:
	var probe := _probe(presentation)
	probe.clamps = clamps
	probe.scales = scales
	probe.panel_dims = TALL_PANEL
	return probe


func test_the_height_clamp_is_off_by_default() -> void:
	var probe := _probe()
	probe.panel_dims = TALL_PANEL
	probe._fit_to(SHORT_PHONE_VIEWPORT)
	probe._rebuild_frame()

	assert_vector(probe._panel.scale).is_equal_approx(
		Vector2.ONE * WIDTH_SCALE_1920, Vector2.ONE * 0.001
	)
	assert_float(probe._panel.position.y).is_equal_approx(-56.667, 0.001)


func test_an_opted_in_modal_panel_is_shrunk_to_the_viewport_height() -> void:
	var probe := _clamped_probe()
	probe._fit_to(SHORT_PHONE_VIEWPORT)
	probe._rebuild_frame()

	assert_vector(probe._panel.scale).is_equal_approx(Vector2.ONE * 1.44, Vector2.ONE * 0.001)
	assert_float(probe._panel.scale.y * TALL_PANEL.y).is_less_equal(SHORT_PHONE_VIEWPORT.y + 0.001)
	assert_vector(probe._panel.position).is_equal_approx(Vector2(412.8, 0.0), Vector2.ONE * 0.001)


func test_an_opted_in_panel_that_fits_is_not_shrunk() -> void:
	var probe := _clamped_probe()
	probe.panel_dims = Vector2(700.0, 360.0)
	probe._fit_to(SHORT_PHONE_VIEWPORT)
	probe._rebuild_frame()

	assert_vector(probe._panel.scale).is_equal_approx(
		Vector2.ONE * WIDTH_SCALE_1920, Vector2.ONE * 0.001
	)

	probe._fit_to(PHONE_VIEWPORT)

	assert_vector(probe._panel.scale).is_equal_approx(Vector2(2.0, 2.0), Vector2.ONE * 0.001)


func test_the_height_clamp_never_raises_an_unscaled_panel() -> void:
	var probe := _clamped_probe(ModalFrame.Presentation.MODAL, true, false)
	probe._fit_to(SHORT_PHONE_VIEWPORT)
	probe._rebuild_frame()

	assert_vector(probe._panel.scale).is_equal_approx(Vector2.ONE, Vector2.ONE * 0.001)

	probe._fit_to(Vector2(1920.0, 400.0))

	assert_vector(probe._panel.scale).is_equal_approx(Vector2.ONE * 0.8, Vector2.ONE * 0.001)


func test_an_opted_in_docked_panel_keeps_both_margins() -> void:
	var probe := _clamped_probe(ModalFrame.Presentation.DOCKED)
	probe._fit_to(SHORT_PHONE_VIEWPORT)
	probe._rebuild_frame()

	assert_vector(probe._panel.scale).is_equal_approx(Vector2.ONE * 1.36, Vector2.ONE * 0.001)
	assert_vector(probe._panel.position).is_equal_approx(Vector2(443.2, 20.0), Vector2.ONE * 0.001)
	var bottom := probe._panel.position.y + TALL_PANEL.y * probe._panel.scale.y
	assert_float(bottom).is_equal_approx(SHORT_PHONE_VIEWPORT.y - ModalFrame.DOCK_MARGIN_PX, 0.001)
	assert_float(bottom).is_less_equal(SHORT_PHONE_VIEWPORT.y)


func test_an_opted_in_docked_panel_that_fits_is_unchanged() -> void:
	var probe := _clamped_probe(ModalFrame.Presentation.DOCKED, true, false)
	probe.panel_dims = Vector2(880.0, 132.0)
	probe._fit_to(REFERENCE_VIEWPORT)
	probe._rebuild_frame()

	assert_vector(probe._panel.scale).is_equal_approx(Vector2.ONE, Vector2.ONE * 0.001)
	assert_vector(probe._panel.position).is_equal_approx(Vector2(136.0, 496.0), Vector2.ONE * 0.001)


func test_a_docked_panel_without_the_clamp_is_unchanged() -> void:
	var probe := _clamped_probe(ModalFrame.Presentation.DOCKED, false)
	probe._fit_to(SHORT_PHONE_VIEWPORT)
	probe._rebuild_frame()

	assert_vector(probe._panel.scale).is_equal_approx(
		Vector2.ONE * WIDTH_SCALE_1920, Vector2.ONE * 0.001
	)
	assert_float(probe._panel.position.y).is_equal_approx(ModalFrame.DOCK_MARGIN_PX, 0.001)


func test_a_refit_reclamps_the_panel() -> void:
	var probe := _clamped_probe()
	probe._fit_to(SHORT_PHONE_VIEWPORT)
	probe._rebuild_frame()
	assert_vector(probe._panel.scale).is_equal_approx(Vector2.ONE * 1.44, Vector2.ONE * 0.001)

	probe.panel_dims = Vector2(700.0, 360.0)
	probe._fit_to(SHORT_PHONE_VIEWPORT)

	assert_vector(probe._panel.scale).is_equal_approx(
		Vector2.ONE * WIDTH_SCALE_1920, Vector2.ONE * 0.001
	)

	probe._fit_to(PHONE_VIEWPORT)

	assert_vector(probe._panel.scale).is_equal_approx(Vector2(2.0, 2.0), Vector2.ONE * 0.001)


## RFC 0018 S2: the frame's default colours are the shared tokens, not local
## literals. `Probe` overrides neither colour hook, so it reads the defaults.
func test_the_default_colour_hooks_return_the_ui_tokens() -> void:
	var probe := _probe()

	assert_bool(probe._backdrop_color().is_equal_approx(UITokens.BACKDROP)).is_true()
	assert_bool(probe._panel_color().is_equal_approx(UITokens.GROUND_PANEL)).is_true()


func test_a_rebuilt_frame_paints_the_token_colours() -> void:
	var probe := _probe()
	probe._fit_to(REFERENCE_VIEWPORT)

	probe._rebuild_frame()

	assert_bool(probe._backdrop.color.is_equal_approx(UITokens.BACKDROP)).is_true()
	assert_bool(probe._panel.color.is_equal_approx(UITokens.GROUND_PANEL)).is_true()


## RFC 0018 A1 (#1078): the one place a title takes its size and accent. It
## neither places nor parents the label; the screen does both.
func test_the_title_helper_builds_a_named_accented_title_label() -> void:
	var probe := _probe()

	var title: Label = auto_free(probe._title_label("x"))

	assert_str(String(title.name)).is_equal("Title")
	assert_str(title.text).is_equal("x")
	assert_bool(title.has_theme_font_size_override("font_size")).is_true()
	assert_int(title.get_theme_font_size("font_size")).is_equal(UITokens.FONT_TITLE)
	assert_bool(title.has_theme_color_override("font_color")).is_true()
	assert_bool(title.get_theme_color("font_color").is_equal_approx(UITokens.ACCENT)).is_true()
	assert_int(title.vertical_alignment).is_equal(VERTICAL_ALIGNMENT_CENTER)
	assert_object(title.get_parent()).is_null()


## Only the constant: `Probe` overrides `_panel_size()`, so calling it would
## test the probe's own field rather than the default.
func test_the_default_panel_size_is_the_medium_panel_token() -> void:
	assert_vector(ModalFrame.DEFAULT_PANEL_SIZE).is_equal(UITokens.PANEL_MD)
