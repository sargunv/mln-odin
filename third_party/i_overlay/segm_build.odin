package mln_third_party_i_overlay

import i_float "mln:third_party/i_float"

// Appends the edges of the closed path `iter` as segments of `shape_type`,
// dropping repeated points and collinear points (only those that turn back when
// `keep_same_line_points`). Returns whether any point was dropped, or the path
// has only one distinct point; false for an empty path.
@(private)
dynamic_append_path_iter :: proc(
	self: ^[dynamic]Segment($C),
	iter: []i_float.Int_Point,
	shape_type: Shape_Type,
	keep_same_line_points: bool,
) -> bool {
	if keep_same_line_points {
		return build_segments_with_filter(Drop_Opposite_Collinear, self, iter, shape_type)
	}
	return build_segments_with_filter(Drop_Collinear, self, iter, shape_type)
}

@(private = "file")
build_segments_with_filter :: proc(
	$F: typeid,
	segments: ^[dynamic]Segment($C),
	iter: []i_float.Int_Point,
	shape_type: Shape_Type,
) -> bool {
	if len(iter) == 0 {
		return false
	}

	// Find the first two distinct points.
	p0 := iter[0]
	next := 1
	for next < len(iter) && iter[next] == p0 {
		next += 1
	}
	if next == len(iter) {
		return true
	}
	p1 := iter[next]
	next += 1

	filtered := false

	q0 := p0

	for next < len(iter) {
		p2 := iter[next]
		next += 1
		if point_filter_include_point(F, p0, p1, p2) {
			p0 = p1
			p1 = p2
			break
		}
		p1 = p2
		filtered = true
	}

	q1 := p0

	direct, invert := winding_count_with_shape_type(C, shape_type)

	// We close the loop with the first two points
	chain_tail := [2]i_float.Int_Point{q0, q1}
	for k in next ..< len(iter) + len(chain_tail) {
		p2 := iter[k] if k < len(iter) else chain_tail[k - len(iter)]
		if !point_filter_include_point(F, p0, p1, p2) {
			p1 = p2
			filtered = true
			continue
		}
		append(segments, segment_with_ab(p0, p1, direct, invert))

		p0 = p1
		p1 = p2
	}

	if p1 == p0 {
		return true
	}
	append(segments, segment_with_ab(p0, p1, direct, invert))
	return filtered
}

// The two filters that `build_segments_with_filter` takes as `F`. The group
// `point_filter_include_point(F, a, b, c)`, generated from their procs, tells
// whether the path keeps the middle point `b` of `a`, `b`, `c`.

// Keeps every point but a collinear one where the path turns back.
@(private = "file")
Drop_Opposite_Collinear :: struct {}

// Keeps every point but a collinear one.
@(private = "file")
Drop_Collinear :: struct {}

// impl(PointFilter)
@(private)
drop_opposite_collinear_include_point :: proc(
	$T: typeid,
	p0, p1, p2: i_float.Int_Point,
) -> bool where T ==
	Drop_Opposite_Collinear {
	a := i_float.int_point_sub(p1, p0)
	b := i_float.int_point_sub(p1, p2)

	if i_float.int_vector_cross_product(a, b) != 0 {
		// not collinear
		return true
	}

	// collinear – keep only if we keep going same direction
	return i_float.int_vector_dot_product(a, b) < 0
}

// impl(PointFilter)
@(private)
drop_collinear_include_point :: proc($T: typeid, p0, p1, p2: i_float.Int_Point) -> bool where T == Drop_Collinear {
	a := i_float.int_point_sub(p1, p0)
	b := i_float.int_point_sub(p1, p2)
	return i_float.int_vector_cross_product(a, b) != 0
}

// The segment from `p0` to `p1` stored in point order, with count `direct`,
// or `invert` when the ends swap. The ends must differ.
@(private)
segment_with_ab :: proc(p0, p1: i_float.Int_Point, direct, invert: $C) -> Segment(C) {
	assert(p0 != p1, "zero-length edges must be filtered before construction")
	if i_float.int_point_cmp(p0, p1) == .Less {
		return {x_segment = X_Segment{a = p0, b = p1}, count = direct}
	}
	return {x_segment = X_Segment{a = p1, b = p0}, count = invert}
}
