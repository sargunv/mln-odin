#+test
#+private file
package mln_engine

// The tests of font faces on the fixtures of crates/core/engine/tests/fixtures
// are in text_tests_collection.odin, text_tests_font_kinds.odin,
// text_tests_fractions.odin, text_tests_language.odin, text_tests_marks.odin,
// text_tests_weight.odin and text_tests_woff.odin.

// Approximate area in twenty-fourths of a texel. The outline boundary is
// encoded at 0.75 × 255, with 24 distance steps per texel at 32 px/em.
@(private = "package")
glyph_ink :: proc(glyph: ^Glyph) -> (sum: u64) {
	for d in glyph_bitmap_data(&glyph.bitmap) {
		sum += u64(clamp(int(d) - 179, 0, 24))
	}
	return sum
}
