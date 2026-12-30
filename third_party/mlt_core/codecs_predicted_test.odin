#+test
#+private file
package mln_third_party_mlt_core

import "core:slice"
import "core:testing"

import "mln:support/testkit"

ring :: proc(start, length: u32) -> Vertex_Run {
	return {start = start, len = length, kind = .Ring}
}

line :: proc(start, length: u32) -> Vertex_Run {
	return {start = start, len = length, kind = .Line}
}

expect_decoded :: proc(
	t: ^testing.T,
	$D: int,
	payload: []u8,
	runs: []Vertex_Run,
	point_features: []u32,
	expected: []i32,
	loc := #caller_location,
) {
	d := decoder_default()
	defer decoder_destroy(&d)
	vertices, err := predicted_decode(D, payload, runs, point_features, u32(len(expected) / D), &d)
	defer delete(vertices)
	testing.expectf(t, err == nil, "%s", error_text(err), loc = loc)
	testing.expectf(t, slice.equal(vertices[:], expected), "%v", vertices, loc = loc)
}

expect_malformed :: proc(
	t: ^testing.T,
	$D: int,
	payload: []u8,
	runs: []Vertex_Run,
	point_features: []u32,
	vertex_count: u32,
	reason: string,
	loc := #caller_location,
) {
	d := decoder_default()
	defer decoder_destroy(&d)
	_, err := predicted_decode(D, payload, runs, point_features, vertex_count, &d)
	e, ok := err.(Mlt_Error_Malformed_Predicted_Vertices)
	testing.expectf(t, ok && string(e) == reason, "%s", error_text(err), loc = loc)
}

@(test)
port__codecs__predicted__tests__a_ring_and_a_line_decode_from_the_exact_payload :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_decoded(
		t,
		2,
		{0x05, 0x76, 0x54, 0x00, 0x03, 0x10, 0x88, 0x20, 0x04, 0x39, 0x08, 0x84, 0x57, 0x2A, 0xC8, 0x09},
		{ring(0, 4), line(4, 3)},
		{},
		{100, 200, 130, 200, 130, 240, 100, 240, 105, 205, 115, 205, 125, 207},
	)
}

@(test)
port__codecs__predicted__tests__a_copied_wall_and_a_line_junction_decode_from_the_exact_payload :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	expect_decoded(
		t,
		2,
		{
			0x19,
			0x02,
			0x01,
			0x00,
			0x00,
			0x03,
			0x06,
			0x57,
			0x00,
			0x66,
			0x0E,
			0x81,
			0x22,
			0x83,
			0x00,
			0x20,
			0x5A,
			0x64,
			0x30,
			0x22,
			0x11,
			0x09,
			0x04,
			0x10,
			0x01,
			0x04,
			0x05,
			0x01,
			0xC0,
		},
		{ring(0, 4), ring(4, 4), line(8, 2), line(10, 2)},
		{},
		{0, 0, 100, 0, 100, 100, 0, 100, 100, 100, 100, 0, 200, 0, 200, 100, 200, 100, 300, 100, 300, 100, 300, 200},
	)
}

@(test)
port__codecs__predicted__tests__a_run_aligned_line_and_two_point_features_decode_from_the_exact_payload :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	expect_decoded(
		t,
		2,
		{0x20, 0x33, 0x33, 0x01, 0x12, 0x24, 0x49, 0x54, 0x02, 0x40, 0x01, 0x5D, 0x09, 0x37},
		{line(0, 3)},
		{3, 5},
		{10, 10, 12, 11, 15, 13, 40, 40, 41, 42, 39, 41},
	)
}

@(test)
port__codecs__predicted__tests__a_set_padding_bit_before_a_point_feature_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_malformed(
		t,
		2,
		{0x20, 0x33, 0x33, 0x01, 0x12, 0x24, 0x49, 0x54, 0x82, 0x40, 0x01, 0x5D, 0x09, 0x37},
		{line(0, 3)},
		{3, 5},
		6,
		"rice padding bit is set",
	)
}

@(test)
port__codecs__predicted__tests__a_quotient_of_sixteen_is_an_escape :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_decoded(
		t,
		2,
		{0x00, 0x01, 0xFF, 0xFF, 0x1F, 0x00, 0xC0, 0x80, 0x03},
		{},
		{},
		{-1, 0, -2, 0, -3, 0, -4, 0, -5, 0, -6, 0, -7, 0, 33, 0},
	)
}

@(test)
port__codecs__predicted__tests__a_rice_escape_wider_than_32_bits_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_malformed(
		t,
		2,
		{0x00, 0x00, 0x00, 0x00, 0x21, 0, 0, 0, 0, 0, 0, 0, 0},
		{},
		{},
		1,
		"rice escape wider than 32 bits",
	)
}

@(test)
port__codecs__predicted__tests__a_rice_escape_past_u32_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_malformed(
		t,
		2,
		{0x00, 0x0F, 0x00, 0x00, 0xE0, 0xFF, 0xFF, 0xFF, 0x3F, 0, 0, 0, 0},
		{},
		{},
		1,
		"rice value exceeds 32 bits",
	)
}

@(test)
port__codecs__predicted__tests__a_payload_cut_anywhere_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	payload := []u8{0x05, 0x76, 0x54, 0x00, 0x03, 0x10, 0x88, 0x20, 0x04, 0x39, 0x08, 0x84, 0x57, 0x2A, 0xC8, 0x09}
	for cut in 0 ..< len(payload) {
		d := decoder_default()
		defer decoder_destroy(&d)
		_, err := predicted_decode(2, payload[:cut], {ring(0, 4), line(4, 3)}, {}, 7, &d)
		testing.expectf(t, err != nil, "cut to %d bytes", cut)
	}
}

@(test)
port__codecs__predicted__tests__a_line_at_one_height_decodes_with_the_zero_flag_after_its_start :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	expect_decoded(
		t,
		3,
		{0x00, 0x87, 0x08, 0x23, 0x10, 0x24, 0x10, 0x22, 0x85, 0x94, 0x9E, 0xA4, 0x12, 0xD5, 0x05},
		{line(0, 4)},
		{},
		{100, 200, 250, 110, 205, 250, 120, 210, 250, 135, 212, 250},
	)
}

@(test)
port__codecs__predicted__tests__a_sloped_ring_of_four_decodes_with_its_corner_exact_in_z :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_decoded(
		t,
		3,
		{0x00, 0x00, 0x03, 0x66, 0x02, 0x00, 0x10, 0x93, 0x88, 0x04, 0x24, 0x80, 0x88, 0x0E},
		{ring(0, 4)},
		{},
		{0, 0, 10, 100, 0, 12, 100, 100, 15, 0, 100, 13},
	)
}

@(test)
port__codecs__predicted__tests__a_triple_point_reads_z_after_x_and_y_unless_its_class_has_the_zero_flag :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	expect_decoded(t, 3, {0x00, 0x00, 0x00, 0x07}, {}, {}, {0, 0, 0})
	expect_decoded(t, 3, {0x00, 0x00, 0x10, 0x03}, {}, {}, {0, 0, 0})
	expect_decoded(t, 3, {0x00, 0x00, 0x01, 0x0F}, {}, {}, {0, 0, -1})
}

@(test)
port__codecs__predicted__tests__malformed_triple_point_payloads_are_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect :: proc(t: ^testing.T, payload: []u8, reason: string, loc := #caller_location) {
		expect_malformed(t, 3, payload, {}, {}, 1, reason, loc)
	}
	expect(t, {0x00, 0x00}, "rice parameters are cut short")
	expect(t, {0x00, 0x00, 0x20, 0x07}, "reserved z parameter bit set")
	expect(t, {0x00, 0x00, 0x40, 0x07}, "reserved z parameter bit set")
	expect(t, {0x00, 0x00, 0x80, 0x07}, "reserved z parameter bit set")
	expect(t, {0x00, 0x00, 0x11, 0x03}, "z parameter with the zero flag has a nonzero k")
	expect(t, {0x00, 0x00, 0x1F, 0x03}, "z parameter with the zero flag has a nonzero k")
	expect(t, {0x00, 0x00, 0x00, 0x03}, "rice bits are cut short")
	expect(t, {0x00, 0x00, 0x10, 0x07}, "rice padding bit is set")
}

@(test)
port__codecs__predicted__tests__malformed_point_payloads_are_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect :: proc(t: ^testing.T, payload: []u8, reason: string, loc := #caller_location) {
		expect_malformed(t, 2, payload, {}, {}, 1, reason, loc)
	}
	expect(t, {}, "no header byte")
	expect(t, {0x06, 0x00, 0x03}, "unknown line guess")
	expect(t, {0x07, 0x00, 0x03}, "unknown line guess")
	expect(t, {0x40, 0x00, 0x03}, "reserved header bit set")
	expect(t, {0x80, 0x00, 0x03}, "reserved header bit set")
	expect(t, {0x00, 0x00, 0x03, 0x00}, "bytes after the last rice value")
	expect(t, {0x00}, "rice parameters are cut short")
	expect(t, {0x00, 0x00}, "rice bits are cut short")
	expect(t, {0x08, 0x00, 0x00, 0x02, 0x03}, "rice bits are cut short")
	expect(t, {0x08, 0x02}, "more shared vertices than vertices in a stream")
	expect(t, {0x08, 0x01, 0x00}, "shared vertices disagree with the stream lengths")
	expect(t, {0x18, 0x00, 0x01, 0x00, 0x01, 0x03}, "copy ops are cut short")
	expect(t, {0x10, 0x00, 0x00, 0x01, 0x03, 0x00}, "bytes after the last reference bit")
}

@(test)
port__codecs__predicted__tests__malformed_ring_payloads_are_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect :: proc(t: ^testing.T, payload: []u8, reason: string, loc := #caller_location) {
		expect_malformed(t, 2, payload, {ring(0, 2)}, {}, 2, reason, loc)
	}
	expect(t, {0x00, 0x00}, "rice parameters are cut short")
	expect(t, {0x00, 0x00, 0x00, 0x03}, "rice bits are cut short")
	expect(
		t,
		{0x08, 0x00, 0x00, 0x00, 0x00, 0x01, 0x0F, 0x01, 0x02, 0x00},
		"shared vertices disagree with the stream lengths",
	)
	expect(t, {0x08, 0x00, 0x01, 0x00, 0x01, 0x03}, "shared vertices disagree with the stream lengths")
}

@(test)
port__codecs__predicted__tests__a_shared_count_without_a_copy_on_a_class_with_no_residual_is_rejected :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	expect_malformed(
		t,
		2,
		{0x08, 0x00, 0x01, 0xCC, 0x08, 0x00, 0x80, 0x00, 0x00, 0x00, 0x02, 0x00, 0x0A},
		{line(0, 2)},
		{},
		2,
		"shared vertices disagree with the stream lengths",
	)
}

@(test)
port__codecs__predicted__tests__malformed_line_references_are_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect :: proc(t: ^testing.T, reference_bits: []u8, reason: string, loc := #caller_location) {
		payload := slice.concatenate(
			[][]u8{{0x10, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0xFF}, reference_bits},
			context.temp_allocator,
		)
		expect_malformed(t, 2, payload, {line(0, 3), line(3, 2)}, {}, 5, reason, loc)
	}
	expect(t, {}, "reference bits are cut short")
	expect(t, {0xE0}, "reference index past the slots")
	expect(t, {0x88}, "bytes after the last reference bit")
	expect(t, {0x80, 0x00}, "bytes after the last reference bit")
}

@(test)
port__codecs__predicted__tests__bad_runs_are_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_malformed(t, 2, {0x00}, {ring(0, 4), line(2, 6)}, {}, 8, "runs overlap or are out of order")
	expect_malformed(t, 2, {0x00}, {line(0, 9)}, {}, 8, "a run ends past the last vertex")
}

@(test)
port__codecs__predicted__tests__empty_runs_are_skipped :: proc(t: ^testing.T) {
	testkit.begin(t)
	payload := []u8{0x05, 0x76, 0x54, 0x00, 0x03, 0x10, 0x88, 0x20, 0x04, 0x39, 0x08, 0x84, 0x57, 0x2A, 0xC8, 0x09}
	runs := []Vertex_Run{line(0, 0), ring(0, 4), ring(4, 0), line(4, 3)}
	expect_decoded(t, 2, payload, runs, {}, {100, 200, 130, 200, 130, 240, 100, 240, 105, 205, 115, 205, 125, 207})
}
