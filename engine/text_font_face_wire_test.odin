#+test
#+private file
package mln_engine

import "core:slice"
import "core:testing"

import "mln:support/testkit"

@(test)
text__font_face_wire__tests__glyph_record_is_code_then_offsets_then_advance :: proc(t: ^testing.T) {
	testkit.begin(t)
	glyph := Wire_Glyph {
		code = 513,
		adjust = Glyph_Adjust{x_offset = 1.5, y_offset = -2.25, advance = 12.0},
	}
	testing.expect_value(t, wire_glyph_encode(glyph), [WIRE_GLYPH_LEN]f32{513.0, 1.5, -2.25, 12.0})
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
	records := wire_glyph_records({1.0, 2.0, 3.0, 4.0, 5.0, 6.0})
	testing.expectf(t, slice.equal(records, [][WIRE_GLYPH_LEN]f32{{1.0, 2.0, 3.0, 4.0}}), "%v", records)
	zeros: [19]f64
	testing.expect_value(t, len(wire_metrics_records(zeros[:])), 1)
}

@(test)
text__font_face_wire__tests__decode_one_needs_exactly_one_record :: proc(t: ^testing.T) {
	testkit.begin(t)
	zeros: [20]f64
	for len_ in ([?]int{0, 9, 11, 20}) {
		_, ok := wire_metrics_decode_one(zeros[:len_])
		testing.expectf(t, !ok, "%d values", len_)
	}
	_, ok := wire_metrics_decode_one(zeros[:10])
	testing.expect(t, ok)
}
