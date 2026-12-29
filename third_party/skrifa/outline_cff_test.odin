#+test
#+private file
package mln_third_party_skrifa

// read_fonts' `ps_cff_font_test.odin` tests the reader that the scaler uses,
// and `scaler_postscript_2_test.odin` draws fonts hinted.

import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

TRANSFORM :: read_fonts.Font_Matrix {
	xx = font_types.FIXED_ONE,
	yx = font_types.FIXED_ZERO,
	// 0.167007446289062
	xy = font_types.Fixed(10945),
	yy = font_types.FIXED_ONE,
	dx = font_types.FIXED_ZERO,
	dy = font_types.FIXED_ZERO,
}

@(test)
port__outline__cff__tests__hinted_transform_sink :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A few points taken from the test font in <https://github.com/googlefonts/fontations/issues/1581>
	// Inputs and expected values extracted from FreeType
	input := [?][2]i32{{383, 117}, {450, 20}, {555, -34}, {683, -34}}
	expected := [?][2]i32{{403, 117}, {453, 20}, {549, -34}, {677, -34}}
	// A sink that ignores the commands.
	dummy := read_fonts.charstring_null_sink_make()
	sink := hinted_transforming_sink_make(&dummy.command_sink, TRANSFORM)
	for point, i in input {
		x, y := hinted_transforming_sink_transform(
			&sink,
			font_types.Fixed(point[0] << 10),
			font_types.Fixed(point[1] << 10),
		)
		testing.expect_value(t, x, font_types.Fixed(expected[i][0] << 10))
		testing.expect_value(t, y, font_types.Fixed(expected[i][1] << 10))
	}
}

// OSS fuzz caught add with overflow for hint scale computation.
// See <https://oss-fuzz.com/testcase-detail/6498790355042304>
// and <https://issues.oss-fuzz.com/issues/444024349>
@(test)
port__outline__cff__tests__subfont_hint_scale_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The sum saturates; it doesn't wrap.
	testing.expect_value(t, scale_for_hinting(font_types.Fixed(max(i32))), font_types.Fixed(max(i32) / 64))
}
