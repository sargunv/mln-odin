package mln_third_party_kurbo

// An element of a path. A path is a sequence of subpaths, each of which begins
// with a `Move_To`.
Path_El :: union {
	Move_To,
	Line_To,
	Quad_To,
	Curve_To,
	Close_Path,
}

// Begins a subpath at a point.
Move_To :: struct {
	p: Point,
}

// A line from the current point to `p`.
Line_To :: struct {
	p: Point,
}

// A quadratic Bézier curve from the current point to `p2`, with the control
// point `p1`.
Quad_To :: struct {
	p1, p2: Point,
}

// A cubic Bézier curve from the current point to `p3`, with the control points
// `p1` and `p2`.
Curve_To :: struct {
	p1, p2, p3: Point,
}

// A line from the current point to the subpath's first one, where the next
// subpath begins if no `Move_To` follows.
Close_Path :: struct {}

// Whether every coordinate of `el` is finite.
path_el_is_finite :: proc "contextless" (el: Path_El) -> bool {
	switch el in el {
	case Move_To:
		return point_is_finite(el.p)
	case Line_To:
		return point_is_finite(el.p)
	case Quad_To:
		return point_is_finite(el.p1) && point_is_finite(el.p2)
	case Curve_To:
		return point_is_finite(el.p1) && point_is_finite(el.p2) && point_is_finite(el.p3)
	case Close_Path:
	}
	return true
}

// A path of lines and Bézier curves.
Bez_Path :: struct {
	// Owned. The first one, if any, is a `Move_To`.
	elements: [dynamic]Path_El,
}

// An empty path, whose elements are from `allocator`. Free it with
// `bez_path_destroy`.
bez_path_make :: proc(allocator := context.allocator) -> Bez_Path {
	return {elements = make([dynamic]Path_El, allocator)}
}

bez_path_destroy :: proc(self: ^Bez_Path) {
	delete(self.elements)
	self^ = {}
}

// Removes the elements and keeps their memory.
bez_path_clear :: proc(self: ^Bez_Path) {
	clear(&self.elements)
}

bez_path_move_to :: proc(self: ^Bez_Path, p: Point) {
	append(&self.elements, Move_To{p})
}

// The path is not empty, here and in the three procedures below.
bez_path_line_to :: proc(self: ^Bez_Path, p: Point) {
	assert(len(self.elements) > 0, "a subpath without a Move_To")
	append(&self.elements, Line_To{p})
}

bez_path_quad_to :: proc(self: ^Bez_Path, p1, p2: Point) {
	assert(len(self.elements) > 0, "a subpath without a Move_To")
	append(&self.elements, Quad_To{p1, p2})
}

bez_path_curve_to :: proc(self: ^Bez_Path, p1, p2, p3: Point) {
	assert(len(self.elements) > 0, "a subpath without a Move_To")
	append(&self.elements, Curve_To{p1, p2, p3})
}

bez_path_close_path :: proc(self: ^Bez_Path) {
	assert(len(self.elements) > 0, "a subpath without a Move_To")
	append(&self.elements, Close_Path{})
}

// Whether the path has no segments: only `Move_To` and `Close_Path`.
bez_path_is_empty :: proc(self: ^Bez_Path) -> bool {
	for el in self.elements {
		#partial switch _ in el {
		case Move_To, Close_Path:
		case:
			return false
		}
	}
	return true
}

// Whether every coordinate is finite.
bez_path_is_finite :: proc(self: ^Bez_Path) -> bool {
	for el in self.elements {
		if !path_el_is_finite(el) {
			return false
		}
	}
	return true
}

// The box of the end points and the control points, which has the whole path but
// may be larger than its bounds. That of a path without points is at the origin.
bez_path_control_box :: proc(self: ^Bez_Path) -> Rect {
	box: Rect
	started := false
	for el in self.elements {
		points: [3]Point
		n := 0
		switch el in el {
		case Move_To:
			points[0], n = el.p, 1
		case Line_To:
			points[0], n = el.p, 1
		case Quad_To:
			points, n = {el.p1, el.p2, {}}, 2
		case Curve_To:
			points, n = {el.p1, el.p2, el.p3}, 3
		case Close_Path:
		}
		for p in points[:n] {
			box = rect_union_pt(box, p) if started else rect_from_points(p, p)
			started = true
		}
	}
	return box
}
