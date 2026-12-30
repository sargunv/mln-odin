#+test
#+private file
package mln_third_party_mlt_core

import "core:slice"
import "core:testing"

import "mln:support/testkit"

HOUSES := [][2]i32{{0, 0}, {10, 0}, {10, 10}, {0, 10}, {10, 10}, {10, 0}, {20, 0}, {20, 10}}

ring :: proc(start, length: u32) -> Vertex_Run {
	return {start = start, len = length, kind = .Ring}
}

line :: proc(start, length: u32) -> Vertex_Run {
	return {start = start, len = length, kind = .Line}
}

// Fills vertices in order, by `ops` where one covers them and from `vertices` elsewhere.
// Returns them in temp memory.
replay :: proc(ops: []u8, runs: []Vertex_Run, vertices: [][2]i32) -> (out: [][2]i32, err: Mlt_Error) {
	d := decoder_default()
	defer decoder_destroy(&d)
	copier := copier_make(ops, runs, len(vertices), &d) or_return
	defer copier_destroy(&copier)
	out = make([][2]i32, len(vertices), context.temp_allocator)
	for i := 0; i < len(vertices); {
		count := copier_copies(&copier, i, out) or_return
		if count == 0 {
			out[i] = vertices[i]
			count = 1
		}
		i += count
	}
	return out, nil
}

expect_replayed :: proc(
	t: ^testing.T,
	ops: []u8,
	runs: []Vertex_Run,
	vertices, expected: [][2]i32,
	loc := #caller_location,
) {
	out, err := replay(ops, runs, vertices)
	testing.expectf(t, err == nil, "%s", error_text(err), loc = loc)
	testing.expectf(t, slice.equal(out, expected), "%v", out, loc = loc)
}

@(test)
port__codecs__vertex_copies__tests__a_shared_wall_walked_backwards_is_one_backward_copy :: proc(t: ^testing.T) {
	testkit.begin(t)
	given := slice.clone(HOUSES, context.temp_allocator)
	given[4], given[5] = {99, 99}, {99, 99}
	expect_replayed(t, {0x04, 0x05, 0x01}, {ring(0, 4), ring(4, 4)}, given, HOUSES)
}

@(test)
port__codecs__vertex_copies__tests__a_repeated_line_is_one_forward_copy :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_replayed(
		t,
		{0x04, 0x08, 0x02},
		{line(0, 3), line(4, 3)},
		{{0, 0}, {7, 3}, {9, 8}, {50, 50}, {}, {}, {}},
		{{0, 0}, {7, 3}, {9, 8}, {50, 50}, {0, 0}, {7, 3}, {9, 8}},
	)
}

@(test)
port__codecs__vertex_copies__tests__a_backward_copy_wraps_over_the_start_of_its_source_ring :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_replayed(
		t,
		{0x04, 0x09, 0x01},
		{ring(0, 4), ring(4, 3)},
		{{0, 0}, {10, 0}, {10, 10}, {0, 10}, {}, {}, {5, 20}},
		{{0, 0}, {10, 0}, {10, 10}, {0, 10}, {0, 0}, {0, 10}, {5, 20}},
	)
}

@(test)
port__codecs__vertex_copies__tests__a_forward_copy_wraps_over_the_end_of_its_source_ring :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_replayed(
		t,
		{0x04, 0x02, 0x02},
		{ring(0, 4), ring(4, 4)},
		{{0, 0}, {10, 0}, {10, 10}, {0, 10}, {}, {}, {}, {5, -20}},
		{{0, 0}, {10, 0}, {10, 10}, {0, 10}, {0, 10}, {0, 0}, {10, 0}, {5, -20}},
	)
}

@(test)
port__codecs__vertex_copies__tests__n_less_one_is_written_for_the_vertex_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	given := [][2]i32{{0, 0}, {10, 0}, {10, 10}, {99, 99}}
	expect_replayed(t, {0x03, 0x02, 0x00}, {}, given, {{0, 0}, {10, 0}, {10, 10}, {10, 10}})
	expect_replayed(t, {0x02, 0x02, 0x01}, {}, given, {{0, 0}, {10, 0}, {10, 0}, {10, 0}})
}

@(test)
port__codecs__vertex_copies__tests__malformed_ops_are_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_malformed :: proc(t: ^testing.T, name: string, ops: []u8, reason: string) {
		_, err := replay(ops, {ring(4, 4)}, HOUSES)
		e, ok := err.(Mlt_Error_Malformed_Predicted_Vertices)
		testing.expectf(t, ok && string(e) == reason, "%s: %s", name, error_text(err))
	}
	expect_malformed(t, "past the last vertex", {0x08, 0x02, 0x00}, "copy past the last vertex")
	expect_malformed(t, "too long", {0x04, 0x02, 0x04}, "copy past the last vertex")
	expect_malformed(t, "max length", {0x04, 0x02, 0xFF, 0xFF, 0xFF, 0xFF, 0x0F}, "copy past the last vertex")
	expect_malformed(t, "zero distance", {0x04, 0x00, 0x01}, "copy source out of range")
	expect_malformed(t, "before the first vertex", {0x04, 0x0A, 0x01}, "copy source out of range")
	expect_malformed(t, "directed single", {0x04, 0x03, 0x00}, "a one-vertex copy has a direction")
	expect_malformed(t, "flat source runs off the front", {0x01, 0x03, 0x02}, "copy source out of range")
	expect_malformed(t, "wrap reads ahead", {0x05, 0x03, 0x02}, "copy reads a vertex not yet decoded")
	expect_malformed(t, "second op past the end", {0x04, 0x04, 0x01, 0x00, 0x02, 0x02}, "copy past the last vertex")
}

@(test)
port__codecs__vertex_copies__tests__a_truncated_op_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := replay({0x04, 0x05}, {ring(0, 4), ring(4, 4)}, HOUSES)
	testing.expect_value(t, error_text(err), "buffer underflow: needed 1 bytes, but only 0 remain")
}

@(test)
port__codecs__vertex_copies__tests__a_zero_padded_op_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := replay({0x84, 0x00, 0x05, 0x01}, {}, HOUSES)
	testing.expect_value(t, error_text(err), "varint uses more bytes than necessary (non-canonical encoding)")
}
