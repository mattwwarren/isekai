extends GdUnitTestSuite

## The offline mirror of RFC 0012 A2's stat blocks (B3).

const DIGEST_WORLD := "world-1"
const DIGEST_SEED := 4242

## `LocalFloorGenerator.build` on main, before B3, digested as
## `JSON.stringify(doc, "", true).sha256_text()`. Captured by running this
## suite against the untouched generator at main `c3add11b`; never hand-typed.
const MAIN_DIGESTS := {
	3: "0e127df1ee6e34806c3e14dbf4820acd899e4e48b029163b013c52cff1199789",
	7: "d0ad0789070e5511260fdf0fca742a3c109e100f5bf06a61be9babb2ffbf8283",
	10: "8fbbe31834476ea3be7766c8b439f958610c16078bdc4b01ca5de3f7d234e174",
}


func test_the_default_build_digests_to_main() -> void:
	for floor: int in MAIN_DIGESTS:
		var digest := _digest(LocalFloorGenerator.build(DIGEST_WORLD, floor, DIGEST_SEED))
		(
			assert_str(digest)
			. override_failure_message("floor %d digested to %s" % [floor, digest])
			. is_equal(MAIN_DIGESTS[floor])
		)


static func _digest(doc: Dictionary) -> String:
	return JSON.stringify(doc, "", true).sha256_text()
