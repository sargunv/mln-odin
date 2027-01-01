#+test
#+private file
package mln_engine

import "core:slice"
import "core:testing"

import "mln:support/testkit"

@(test)
text__font_face_wire__tests__glyph_record_is_code_then_offsets_then_advance_and_meta :: proc(t: ^testing.T) {
	testkit.begin(t)
	glyph := Wire_Glyph {
		code = 513,
		cluster = max(u16),
		flags = {.Unsafe_To_Break},
		adjust = Glyph_Adjust{x_offset = 1.5, y_offset = -2.25, advance = 12.0},
	}
	testing.expect_value(t, wire_glyph_decode(wire_glyph_encode(glyph)), glyph)
}

@(test)
text__font_face_wire__tests__metrics_record_is_metrics_then_bitmap_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	metrics := Wire_Metrics {
		metrics = {
			width = 10,
			height = 14,
			left = -1.5,
			top = -20.0,
			advance = 11,
			texture_scale = {4.0, 2.0},
			paint = 0x2_5555,
		},
		bitmap = {16, 20},
	}
	testing.expect_value(
		t,
		wire_metrics_encode(&metrics),
		[WIRE_METRICS_LEN]f64{10.0, 14.0, -1.5, -20.0, 11.0, 4.0, 2.0, 152_917.0, 16.0, 20.0},
	)
	testing.expect_value(t, wire_metrics_decode(wire_metrics_encode(&metrics)), metrics)
}

@(test)
text__font_face_wire__tests__records_leave_out_a_trailing_partial_record :: proc(t: ^testing.T) {
	testkit.begin(t)
	records := wire_glyph_records({1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0})
	testing.expectf(t, slice.equal(records, [][WIRE_GLYPH_LEN]f32{{1.0, 2.0, 3.0, 4.0, 5.0}}), "%v", records)
	zeros: [19]f64
	testing.expect_value(t, len(wire_metrics_records(zeros[:])), 1)
}

@(test)
text__font_face_wire__tests__the_atlas_distinguishes_outline_fields_from_platform_coverage :: proc(t: ^testing.T) {
	testkit.begin(t)
	for paint in ([2]Glyph_Paint{GLYPH_PAINT_OUTLINE, GLYPH_PAINT_SDF}) {
		glyph := Wire_Metrics {
			metrics = {paint = paint, texture_scale = 4.0 / 3.0},
			bitmap = {42, 52},
		}
		testing.expect_value(t, wire_metrics_decode(wire_metrics_encode(&glyph)), glyph)
		testing.expect(t, !glyph_paint_is_color(paint))
	}
}
