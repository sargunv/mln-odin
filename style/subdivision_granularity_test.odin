#+test
#+private file
package mln_style

// The oracle that wrote the hash is not in this tree.

import "core:testing"
import "mln:support/testkit"

FNV_OFFSET :: u64(0xcbf29ce484222325)

fnv_byte :: proc(hash_: ^u64, b: u8) {
	hash_^ = (hash_^ ~ u64(b)) * 0x100000001b3
}

fnv_u64 :: proc(hash_: ^u64, value: u64) {
	bytes_ := transmute([8]u8)u64le(value)
	for b in bytes_ {
		fnv_byte(hash_, b)
	}
}

@(test)
port__subdivision_granularity__matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	hash_ := FNV_OFFSET
	max_ := max(u32)
	// (base, minimum, surface)
	rules := [?][3]u32 {
		{0, 0, 0},
		{128, 2, 32},
		{512, 0, 0},
		{128, 32, 0},
		{128, 1, 32},
		{max_, 0, 0},
		{1, 1, max_},
		{7, 3, 900},
	}
	for rule in rules {
		e := subdivision_granularity_expression_with_surface_granularity(
			subdivision_granularity_expression_make(rule[0], rule[1]),
			rule[2],
		)
		for zoom in 0 ..= 255 {
			fnv_u64(&hash_, u64(subdivision_granularity_expression_granularity_for_zoom_level(e, u8(zoom))))
		}
	}
	testing.expect_value(t, hash_, 0x20780052fa78cf4f)

	none := Subdivision_Granularity_Setting {
		terrain = 1,
		circle  = 1,
	}
	testing.expect_value(t, SUBDIVISION_GRANULARITY_SETTING_NONE, none)
	globe := Subdivision_Granularity_Setting {
		fill    = {128, 2, 32},
		line    = {512, 0, 0},
		tile    = {128, 32, 0},
		stencil = {128, 1, 32},
		terrain = 1,
		circle  = 3,
	}
	testing.expect_value(t, SUBDIVISION_GRANULARITY_SETTING_GLOBE, globe)
}
