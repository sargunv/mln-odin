package mln_third_party_i_overlay

import "base:runtime"

import i_float "mln:third_party/i_float"

// A vertical segment lying on a column border.
@(private)
Border_V_Segment :: struct {
	id:      int,
	x:       i32,
	y_range: Line_Range,
}

// The fragments of a set of segments, grouped by grid column. Its arrays come
// from `allocator`; free with `fragment_buffer_destroy`.
@(private)
Fragment_Buffer :: struct {
	layout:    Grid_Layout,
	groups:    [dynamic][dynamic]Fragment, // Owned.
	on_border: [dynamic]Border_V_Segment, // Owned.
	allocator: runtime.Allocator,
}

// One empty group per column of `layout`. Returns memory from `allocator`; free
// with `fragment_buffer_destroy`.
@(private)
fragment_buffer_make :: proc(layout: Grid_Layout, allocator := context.allocator) -> Fragment_Buffer {
	n := grid_layout_index(layout, layout.max_x) + 1
	groups := make([dynamic][dynamic]Fragment, n, allocator)
	for &group in groups {
		group = make([dynamic]Fragment, allocator)
	}
	return {
		layout = layout,
		groups = groups,
		on_border = make([dynamic]Border_V_Segment, 0, 64, allocator),
		allocator = allocator,
	}
}

@(private)
fragment_buffer_destroy :: proc(self: ^Fragment_Buffer) {
	for &group in self.groups {
		delete(group)
	}
	delete(self.groups)
	delete(self.on_border)
	self^ = {}
}

// Reserves room in each group for the fragments `iter`'s segments add.
@(private)
fragment_buffer_init_fragment_buffer :: proc(self: ^Fragment_Buffer, iter: []X_Segment) {
	counts := make([]int, len(self.groups), self.allocator)
	defer delete(counts, self.allocator)
	for s in iter {
		i0 := grid_layout_index(self.layout, s.a.x)
		if s.a.x < s.b.x {
			i1 := grid_layout_index(self.layout, s.b.x - 1)
			for i in i0 ..< min(i1 + 1, len(counts)) {
				counts[i] += 1
			}
		} else {
			counts[i0] += 1
		}
	}

	for &group, i in self.groups {
		reserve(&group, len(group) + counts[i])
	}
}

@(private = "file")
fragment_buffer_insert :: proc(self: ^Fragment_Buffer, fragment: Fragment, bin_index: int) {
	assert(bin_index < len(self.groups))
	// `bin_index` is produced by `grid_layout_index` on coordinates clamped to
	// [min_x, max_x], and `groups` holds `index(max_x) + 1` groups.
	append(&self.groups[bin_index], fragment)
}

@(private = "file")
fragment_buffer_insert_vertical :: proc(self: ^Fragment_Buffer, fragment: Fragment, bin_index: int) {
	x := fragment.x_segment.a.x
	if bin_index > 0 && x == grid_layout_pos(self.layout, bin_index) {
		append(
			&self.on_border,
			Border_V_Segment{id = fragment.index, y_range = x_segment_y_range(fragment.x_segment), x = x},
		)
	}
	fragment_buffer_insert(self, fragment, bin_index)
}

// Empties every group and the border list, keeping their capacity.
@(private)
fragment_buffer_clear :: proc(self: ^Fragment_Buffer) {
	for &group in self.groups {
		clear(&group)
	}
	clear(&self.on_border)
}

// Adds the fragments of segment `segment_index` (`s`), one per column it
// crosses, each with a rectangle that encloses its part of the segment.
@(private)
fragment_buffer_add_segment :: proc(self: ^Fragment_Buffer, segment_index: int, s: X_Segment) {
	if s.a.y == s.b.y {
		fragment_buffer_add_horizontal(self, segment_index, s)
		return
	}

	i0 := grid_layout_index(self.layout, s.a.x)
	if s.a.x == s.b.x {
		fragment_buffer_insert_vertical(self, fragment_with_index_and_segment(segment_index, s), i0)
		return
	}

	i1 := grid_layout_index(self.layout, s.b.x - 1)
	if i0 >= i1 {
		fragment_buffer_insert(self, fragment_with_index_and_segment(segment_index, s), i0)
		return
	}

	x0, y0 := s.a.x, s.a.y
	prev_x, prev_y := x0, y0

	is_inc := s.a.y <= s.b.y

	width := u64(s.b.x - s.a.x)
	height := i_float.i64_unsigned_abs(i64(s.b.y) - i64(s.a.y))

	log := i_float.u64_ilog2(width * height)
	p := i_float.U64_LAST_BIT_INDEX - log
	k := (height << p) / width

	w := u64(grid_layout_pos(self.layout, i0 + 1) - s.a.x)
	dw := u64(1) << self.layout.power

	for i in i0 ..< i1 {
		h_min := (w * k) >> p
		h_max := h_min
		hw := height * w
		if h_max * width < hw {
			h_max = (hw + width - 1) / width
		}

		max_x := x0 + i32(w)

		rect := i_float.Int_Rect {
			min_x = prev_x,
			max_x = max_x,
		}
		if is_inc {
			rect.min_y, rect.max_y = prev_y, y0 + i32(h_max)
			prev_y = y0 + i32(h_min)
		} else {
			rect.min_y, rect.max_y = y0 - i32(h_max), prev_y
			prev_y = y0 - i32(h_min)
		}

		prev_x = max_x
		w += dw

		fragment_buffer_insert(self, Fragment{index = segment_index, rect = rect, x_segment = s}, i)
	}

	rect := i_float.Int_Rect {
		min_x = prev_x,
		max_x = s.b.x,
	}
	if is_inc {
		rect.min_y, rect.max_y = prev_y, s.b.y
	} else {
		rect.min_y, rect.max_y = s.b.y, prev_y
	}

	fragment_buffer_insert(self, Fragment{index = segment_index, rect = rect, x_segment = s}, i1)
}

@(private = "file")
fragment_buffer_add_horizontal :: proc(self: ^Fragment_Buffer, segment_index: int, s: X_Segment) {
	i0 := grid_layout_index(self.layout, s.a.x)
	i1 := grid_layout_index(self.layout, s.b.x - 1)

	y := s.a.y
	x0 := s.a.x
	for i in i0 ..< i1 {
		x := grid_layout_pos(self.layout, i + 1)
		rect := i_float.Int_Rect {
			min_x = x0,
			max_x = x,
			min_y = y,
			max_y = y,
		}
		fragment_buffer_insert(self, Fragment{index = segment_index, rect = rect, x_segment = s}, i)

		x0 = x
	}

	rect := i_float.Int_Rect {
		min_x = x0,
		max_x = s.b.x,
		min_y = y,
		max_y = y,
	}
	fragment_buffer_insert(self, Fragment{index = segment_index, rect = rect, x_segment = s}, i1)
}

when !ODIN_DISABLE_ASSERT {
	// Whether the border list is in ascending `x` order.
	@(private)
	fragment_buffer_is_on_border_sorted :: proc(self: ^Fragment_Buffer) -> bool {
		for i in 1 ..< len(self.on_border) {
			if self.on_border[i - 1].x > self.on_border[i].x {
				return false
			}
		}
		return true
	}
}

// Columns of width `2^power` starting at `min_x`.
@(private)
Grid_Layout :: struct {
	min_x: i32,
	max_x: i32,
	power: u32,
}

// The column holding `x`.
@(private)
grid_layout_index :: proc(self: Grid_Layout, x: i32) -> int {
	return int((i64(x) - i64(self.min_x)) >> self.power)
}

// The left border of column `index`.
@(private)
grid_layout_pos :: proc(self: Grid_Layout, index: int) -> i32 {
	return (i32(index) << self.power) + self.min_x
}

// The layout for `count` segments sorted by `a`, `iter` their `x_segment`s:
// at most about `sqrt(count)` columns over their x range. `ok` is false when
// `iter` is empty or the range is narrower than 4.
@(private)
grid_layout_make :: proc(iter: []X_Segment, count: int) -> (layout: Grid_Layout, ok: bool) {
	if len(iter) == 0 {
		return
	}
	max_x := iter[0].b.x
	for s in iter {
		max_x = max(s.b.x, max_x)
	}

	max_power := i_float.u64_ilog2(u64(count)) >> 1
	return grid_layout_with_min_max(iter[0].a.x, max_x, max_power)
}

@(private)
grid_layout_with_min_max :: proc(min_x: i32, max_x: i32, max_power: u32) -> (layout: Grid_Layout, ok: bool) {
	dx := i64(max_x) - i64(min_x)
	if dx < 4 {
		return
	}
	log := i_float.i64_ilog2(dx)
	power := log - max_power if log > max_power else 1

	return {min_x = min_x, max_x = max_x, power = power}, true
}
