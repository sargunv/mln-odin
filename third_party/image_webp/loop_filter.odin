package mln_third_party_image_webp

// The filters that smooth the edges between the blocks of a lossy frame (RFC
// 6386, 15). A pixel is `position` in its plane, the first one past the edge,
// and `step` is the distance between the pixels across the edge: 1 for a
// vertical edge, the plane's stride for a horizontal one. The pixels before
// the edge are p0 to p3, away from it, and those after it q0 to q3.

// How strongly the edges of a macroblock are filtered.
@(private)
Filter_Strength :: struct {
	macroblock_limit: u8, // The largest step across an edge that is filtered, between macroblocks.
	subblock_limit:   u8, // And within one.
	interior_limit:   u8, // The largest step between other pixels.
	hev_threshold:    u8, // A larger step beside the edge is high variance.
}

@(private = "file")
diff :: #force_inline proc(a, b: u8) -> u8 {
	return max(a, b) - min(a, b)
}

@(private = "file")
signed :: #force_inline proc(value: u8) -> i32 {
	return i32(value) - 128
}

@(private = "file")
clamp_i8 :: #force_inline proc(value: i32) -> i32 {
	return clamp(value, -128, 127)
}

@(private = "file")
unsigned :: #force_inline proc(value: i32) -> u8 {
	return u8(clamp_i8(value) + 128)
}

@(private = "file")
is_step_small :: #force_inline proc(p1, p0, q0, q1: u8, limit: u8) -> bool {
	return u32(diff(p0, q0)) * 2 + u32(diff(p1, q1)) / 2 <= u32(limit)
}

// Moves p0 and q0 toward each other, and returns by how much q0 moved.
@(private = "file")
adjust_edge :: #force_inline proc(p1, p0, q0, q1: ^u8, use_outer_taps: bool) -> i32 {
	outer := clamp_i8(signed(p1^) - signed(q1^)) if use_outer_taps else 0
	a := clamp_i8(outer + 3 * (signed(q0^) - signed(p0^)))
	b := clamp_i8(a + 3) >> 3
	a = clamp_i8(a + 4) >> 3
	q0^ = unsigned(signed(q0^) - a)
	p0^ = unsigned(signed(p0^) + b)
	return a
}

// Filters `count` pixels along an edge with the simple filter. `along` is the
// distance between them.
@(private)
filter_edge_simple :: proc(plane: []u8, position, step, along, count: int, edge_limit: u8) {
	for i in 0 ..< count {
		p := position + i * along
		p1, p0, q0, q1 := &plane[p - 2 * step], &plane[p - step], &plane[p], &plane[p + step]
		if is_step_small(p1^, p0^, q0^, q1^, edge_limit) {
			adjust_edge(p1, p0, q0, q1, true)
		}
	}
}

// Filters `count` pixels along an edge with the normal filter, between
// macroblocks or within one.
@(private)
filter_edge :: proc(plane: []u8, position, step, along, count: int, strength: Filter_Strength, $is_macroblock: bool) {
	edge_limit := strength.macroblock_limit when is_macroblock else strength.subblock_limit
	interior_limit := strength.interior_limit
	for i in 0 ..< count {
		p := position + i * along
		p3, p2, p1, p0 := &plane[p - 4 * step], &plane[p - 3 * step], &plane[p - 2 * step], &plane[p - step]
		q0, q1, q2, q3 := &plane[p], &plane[p + step], &plane[p + 2 * step], &plane[p + 3 * step]
		if !is_step_small(p1^, p0^, q0^, q1^, edge_limit) ||
		   diff(p3^, p2^) > interior_limit ||
		   diff(p2^, p1^) > interior_limit ||
		   diff(p1^, p0^) > interior_limit ||
		   diff(q3^, q2^) > interior_limit ||
		   diff(q2^, q1^) > interior_limit ||
		   diff(q1^, q0^) > interior_limit {
			continue
		}

		has_high_variance := diff(p1^, p0^) > strength.hev_threshold || diff(q1^, q0^) > strength.hev_threshold
		when is_macroblock {
			if has_high_variance {
				adjust_edge(p1, p0, q0, q1, true)
				continue
			}
			w := clamp_i8(clamp_i8(signed(p1^) - signed(q1^)) + 3 * (signed(q0^) - signed(p0^)))
			a := clamp_i8((27 * w + 63) >> 7)
			q0^, p0^ = unsigned(signed(q0^) - a), unsigned(signed(p0^) + a)
			a = clamp_i8((18 * w + 63) >> 7)
			q1^, p1^ = unsigned(signed(q1^) - a), unsigned(signed(p1^) + a)
			a = clamp_i8((9 * w + 63) >> 7)
			q2^, p2^ = unsigned(signed(q2^) - a), unsigned(signed(p2^) + a)
		} else {
			a := (adjust_edge(p1, p0, q0, q1, has_high_variance) + 1) >> 1
			if !has_high_variance {
				q1^ = unsigned(signed(q1^) - a)
				p1^ = unsigned(signed(p1^) + a)
			}
		}
	}
}
