package mln_third_party_i_float

Int_Rect :: struct {
	min_x: i32,
	max_x: i32,
	min_y: i32,
	max_y: i32,
}

// Returns whether all four bounds are in the conservative arithmetic range.
//
// Each bound must be strictly between `-2^(32 - 2)` and `2^(32 - 2)`, as in
// `int_point_is_in_safe_range`. This checks coordinate range only, not
// whether each minimum is at most its corresponding maximum.
int_rect_is_in_safe_range :: proc(self: Int_Rect) -> bool {
	return int_point_is_in_safe_range({self.min_x, self.min_y}) && int_point_is_in_safe_range({self.max_x, self.max_y})
}

int_rect_width :: proc(self: Int_Rect) -> i32 {
	return self.max_x - self.min_x
}

int_rect_height :: proc(self: Int_Rect) -> i32 {
	return self.max_y - self.min_y
}

int_rect_with_min_max :: proc(min_, max_: Int_Point) -> Int_Rect {
	return {min_x = min_.x, max_x = max_.x, min_y = min_.y, max_y = max_.y}
}

int_rect_with_point :: proc(point: Int_Point) -> Int_Rect {
	return {min_x = point.x, max_x = point.x, min_y = point.y, max_y = point.y}
}

// The bounds of the two points, in either order.
int_rect_with_ab :: proc(a, b: Int_Point) -> Int_Rect {
	return {min_x = min(a.x, b.x), max_x = max(a.x, b.x), min_y = min(a.y, b.y), max_y = max(a.y, b.y)}
}

// The bounds of `iter`; `ok` is false for no points.
int_rect_with_iter :: proc(iter: []Int_Point) -> (rect: Int_Rect, ok: bool) {
	if len(iter) == 0 {
		return
	}

	rect = int_rect_with_point(iter[0])
	for p in iter[1:] {
		int_rect_unsafe_add_point(&rect, p)
	}

	return rect, true
}

int_rect_with_rects :: proc(rect0, rect1: Int_Rect) -> Int_Rect {
	return {
		min_x = min(rect0.min_x, rect1.min_x),
		max_x = max(rect0.max_x, rect1.max_x),
		min_y = min(rect0.min_y, rect1.min_y),
		max_y = max(rect0.max_y, rect1.max_y),
	}
}

int_rect_with_optional_rects :: proc(rect0, rect1: Maybe(Int_Rect)) -> Maybe(Int_Rect) {
	r0, has0 := rect0.?
	r1, has1 := rect1.?
	if has0 && has1 {
		return int_rect_with_rects(r0, r1)
	}
	return rect0 if has0 else rect1
}

int_rect_add_point :: proc(self: ^Int_Rect, point: Int_Point) {
	self.max_x = max(self.max_x, point.x)
	self.min_x = min(self.min_x, point.x)
	self.max_y = max(self.max_y, point.y)
	self.min_y = min(self.min_y, point.y)
}

// Expands bounds that already hold at least one point: each axis moves at
// most one side.
int_rect_unsafe_add_point :: proc(self: ^Int_Rect, point: Int_Point) {
	if self.min_x > point.x {
		self.min_x = point.x
	} else if self.max_x < point.x {
		self.max_x = point.x
	}

	if self.min_y > point.y {
		self.min_y = point.y
	} else if self.max_y < point.y {
		self.max_y = point.y
	}
}

int_rect_contains :: proc(self: Int_Rect, point: Int_Point) -> bool {
	return self.min_x <= point.x && point.x <= self.max_x && self.min_y <= point.y && point.y <= self.max_y
}

int_rect_contains_exclude_borders :: proc(self: Int_Rect, point: Int_Point) -> bool {
	return self.min_x < point.x && point.x < self.max_x && self.min_y < point.y && point.y < self.max_y
}

int_rect_contains_with_radius :: proc(self: Int_Rect, point: Int_Point, radius: i32) -> bool {
	min_x := self.min_x - radius
	max_x := self.max_x + radius
	min_y := self.min_y - radius
	max_y := self.max_y + radius
	return min_x <= point.x && point.x <= max_x && min_y <= point.y && point.y <= max_y
}

int_rect_is_intersect_border_include :: proc(self, other: Int_Rect) -> bool {
	x := self.min_x <= other.max_x && self.max_x >= other.min_x
	y := self.min_y <= other.max_y && self.max_y >= other.min_y
	return x && y
}

int_rect_is_intersect_border_exclude :: proc(self, other: Int_Rect) -> bool {
	x := self.min_x < other.max_x && self.max_x > other.min_x
	y := self.min_y < other.max_y && self.max_y > other.min_y
	return x && y
}

int_rect_contains_rect :: proc(self, other: Int_Rect) -> bool {
	x := self.min_x <= other.min_x && other.max_x <= self.max_x
	y := self.min_y <= other.min_y && other.max_y <= self.max_y
	return x && y
}

int_rect_from_array2_int_point :: proc(points: [2]Int_Point) -> Int_Rect {
	return int_rect_with_ab(points[0], points[1])
}
