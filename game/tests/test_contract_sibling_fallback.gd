extends GdUnitTestSuite

# The sibling contract/ directory is the designed path in a checkout, so the
# editor binary reports it at verbose level only; an export that finds one keeps
# the warning (#599).


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_an_editor_run_does_not_warn() -> void:
	assert_bool(ContractSiblingFallback.warns(true, false)).is_false()


func test_a_template_build_with_a_sibling_still_warns() -> void:
	assert_bool(ContractSiblingFallback.warns(false, true)).is_true()
	assert_bool(ContractSiblingFallback.warns(true, true)).is_true()
	assert_bool(ContractSiblingFallback.warns(false, false)).is_true()


func test_resolving_the_sibling_in_this_run_pushes_no_warning() -> void:
	var loader: Node = auto_free(ContractLoader.get_script().new())
	var resolved := []
	await (
		assert_error(func() -> void: resolved.append(loader.call("_resolve_contract_dir")))
		. is_success()
	)
	assert_array(resolved).has_size(1)
	# the sibling branch ran, not the bundled one, so the silence is not vacuous
	assert_str(String(resolved[0])).is_not_equal(ContractLoader.BUNDLED_CONTRACT_DIR)
