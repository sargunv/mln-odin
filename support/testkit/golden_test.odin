#+test
#+private file
package mln_support_testkit

import "core:math"
import "core:testing"

@(test)
port__golden__a_float_matches_by_its_bits_or_closely :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, golden_float(f64(0.5), 0.5))
	testing.expect(t, golden_float(math.nan_f64(), math.nan_f64()))
	testing.expect_value(t, golden_float(math.nan_f64(), transmute(f64)u64(0xfff8_0000_0000_0000)), !GOLDEN_BITS)
	testing.expect(t, !golden_float(math.nan_f64(), 0))
	testing.expect(t, !golden_float(math.inf_f64(1), math.inf_f64(-1)))
	testing.expect(t, !golden_float(math.inf_f64(1), max(f64)))
	testing.expect(t, !golden_float(f64(0.5), 0.50001))
	testing.expect_value(t, golden_float(f64(0.5), 0.5000000000000001), !GOLDEN_BITS)
	testing.expect_value(t, golden_float(f32(0.5), 0.50000006), !GOLDEN_BITS)
	testing.expect_value(t, golden_float(f64(100), 101, 0.01), !GOLDEN_BITS)
}

@(test)
port__golden__a_text_matches_word_by_word :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, golden_text("a 1,2", "a 1,2"))
	testing.expect(t, !golden_text("a 1,2", "a 1,3"))
	testing.expect(t, !golden_text("a 1", "a 1 "))
	testing.expect(t, !golden_text("a", "a b"))
	testing.expect(t, !golden_text("3fe0000000000000", "3fe0000100000000"))
	testing.expect(t, !golden_text("12345678901", "12345678902"))
	testing.expect_value(t, golden_text("[3fe0000000000000]", "[3fe0000000000001]"), !GOLDEN_BITS)
	testing.expect_value(t, golden_text("7fc00000 x", "ffc00000 x"), !GOLDEN_BITS)
	testing.expect_value(t, golden_text("[0x3f800000]", "[0x3f800001]"), !GOLDEN_BITS)
	testing.expect_value(t, golden_text("M3f800000,00000000", "M3f800001,00000000"), !GOLDEN_BITS)
	testing.expect(t, !golden_text("M3f800000", "L3f800001"))
	testing.expect(t, !golden_text("n=2 0123456789abcdef", "n=2 1123456789abcdef"))
	testing.expect_value(t, golden_text("n=2 0123456789abcdef", "n=2 1123456789abcdef", hashes = true), !GOLDEN_BITS)
	testing.expect(t, !golden_text("n=3 0123456789abcdef", "n=2 1123456789abcdef", hashes = true))
	testing.expect_value(t, golden_text("lat 0.5000000000000001", "lat 0.5"), !GOLDEN_BITS)
}
