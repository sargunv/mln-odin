#+test
#+private file
package mln_third_party_i_overlay

import "core:slice"
import "core:testing"

import "mln:support/testkit"
import i_float "mln:third_party/i_float"

check_fragment_reservation :: proc(t: ^testing.T) {
	Reservation_Case :: struct {
		edge:   [4]int,
		bins:   []int,
		border: bool,
	}
	// Column width is two. Include one column, several columns, exact
	// endpoints, both slopes, and verticals on and off a border.
	cases := []Reservation_Case {
		{{0, 1, 1, 1}, {0}, false},
		{{1, 1, 2, 1}, {0}, false},
		{{1, 0, 2, 3}, {0}, false},
		{{0, 1, 8, 1}, {0, 1, 2, 3}, false},
		{{1, 0, 9, 5}, {0, 1, 2, 3, 4}, false},
		{{1, 5, 9, 0}, {0, 1, 2, 3, 4}, false},
		{{0, 0, 0, 3}, {0}, false},
		{{3, 0, 3, 3}, {1}, false},
		{{4, 0, 4, 3}, {2}, true},
		{{12, 0, 12, 3}, {6}, true},
	}
	for c in cases {
		ax := i32(c.edge[0])
		ay := i32(c.edge[1])
		bx := i32(c.edge[2])
		by := i32(c.edge[3])
		segment := X_Segment {
			a = i_float.Int_Point{ax, ay},
			b = i_float.Int_Point{bx, by},
		}
		buffer := fragment_buffer_make(Grid_Layout{min_x = 0, max_x = i32(12), power = 1})
		defer fragment_buffer_destroy(&buffer)
		for count in ([]int{37, 113}) {
			repeated := make([]X_Segment, count)
			defer delete(repeated)
			slice.fill(repeated, segment)
			fragment_buffer_init_fragment_buffer(&buffer, repeated)
			capacities := make([]int, len(buffer.groups))
			defer delete(capacities)
			for group, i in buffer.groups {
				capacities[i] = cap(group)
			}
			for bin in c.bins {
				testing.expect(t, capacities[bin] >= count)
			}
			for index in 0 ..< count {
				fragment_buffer_add_segment(&buffer, index, segment)
			}
			for group, bin in buffer.groups {
				testing.expect_value(t, len(group), count if slice.contains(c.bins, bin) else 0)
				testing.expect_value(t, cap(group), capacities[bin])
			}
			testing.expect_value(t, len(buffer.on_border), count if c.border else 0)
			fragment_buffer_clear(&buffer)
			testing.expect(t, len(buffer.on_border) == 0)
			all_empty := true
			for group in buffer.groups {
				if len(group) != 0 {
					all_empty = false
				}
			}
			testing.expect(t, all_empty)
		}
	}
}

@(test)
port__split__grid_layout__tests__fragment_reservation_i32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_fragment_reservation(t)
}

@(test)
port__split__grid_layout__tests__boundary_fragments_enclose_exact_segment :: proc(t: ^testing.T) {
	testkit.begin(t)
	lo := -(i64(1) << (i_float.I32_BITS - 2))
	hi := -lo - 1
	span := hi - lo
	lengths := []i64{1, 2, 3, 4, 5, 127, 128, 129, span / 2, span - 1, span}
	for width in lengths {
		for height in lengths {
			for right in ([]bool{false, true}) {
				for descending in ([]bool{false, true}) {
					x0 := hi - width if right else lo
					x1 := x0 + width
					y0, y1: i64
					if descending {
						y0, y1 = hi, hi - height
					} else {
						y0, y1 = lo, lo + height
					}
					segment := X_Segment {
						a = i_float.Int_Point{i32(x0), i32(y0)},
						b = i_float.Int_Point{i32(x1), i32(y1)},
					}
					for max_power in ([]u32{1, 3, 6}) {
						layout, ok := grid_layout_with_min_max(i32(x0), i32(x1), max_power)
						if !ok {
							continue
						}
						buffer := fragment_buffer_make(layout)
						defer fragment_buffer_destroy(&buffer)
						fragment_buffer_add_segment(&buffer, 0, segment)
						previous_x := x0
						for group in buffer.groups {
							for f in group {
								r := f.rect
								if !testing.expect_value(t, i64(r.min_x), previous_x) {
									return
								}
								previous_x = i64(r.max_x)
								testing.expect(t, r.min_x <= r.max_x && r.min_y <= r.max_y)
								testing.expect(t, i64(r.min_y) >= min(y0, y1) && i64(r.max_y) <= max(y0, y1))
								// Exact rational y at both ends of the fragment, using
								// i128 independently of the fixed-point approximation.
								for x in ([]i64{i64(r.min_x), i64(r.max_x)}) {
									y_numerator :=
										i128(y0) * i128(width) + (i128(y1) - i128(y0)) * (i128(x) - i128(x0))
									testing.expect(t, i128(r.min_y) * i128(width) <= y_numerator)
									testing.expect(t, y_numerator <= i128(r.max_y) * i128(width))
								}
							}
						}
						testing.expect_value(t, previous_x, x1)
					}
				}
			}
		}
	}
}

@(test)
port__split__grid_layout__tests__test_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = 0,
		max_x = 12,
		power = 1,
	}
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = 1, y = 0},
		b = {x = 6, y = 3},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	testing.expect_value(t, len(buffer.groups), 7)
	testing.expect_value(t, fragment_count(&buffer), 3)

	rect_compare(t, group_rect(t, &buffer, 0), i_float.Int_Rect{min_x = 1, max_x = 2, min_y = 0, max_y = 1})
	rect_compare(t, group_rect(t, &buffer, 1), i_float.Int_Rect{min_x = 2, max_x = 4, min_y = 0, max_y = 2})
	rect_compare(t, group_rect(t, &buffer, 2), i_float.Int_Rect{min_x = 4, max_x = 6, min_y = 1, max_y = 3})
	validate_rect(t, segment, group_rect(t, &buffer, 0))
	validate_rect(t, segment, group_rect(t, &buffer, 1))
	validate_rect(t, segment, group_rect(t, &buffer, 2))
}

@(test)
port__split__grid_layout__tests__test_0_inv :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = 0,
		max_x = 12,
		power = 1,
	}
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = 1, y = 3},
		b = {x = 6, y = 0},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	testing.expect_value(t, len(buffer.groups), 7)
	testing.expect_value(t, fragment_count(&buffer), 3)

	rect_compare(t, group_rect(t, &buffer, 0), i_float.Int_Rect{min_x = 1, max_x = 2, min_y = 2, max_y = 3})
	rect_compare(t, group_rect(t, &buffer, 1), i_float.Int_Rect{min_x = 2, max_x = 4, min_y = 1, max_y = 3})
	rect_compare(t, group_rect(t, &buffer, 2), i_float.Int_Rect{min_x = 4, max_x = 6, min_y = 0, max_y = 2})
	validate_rect(t, segment, group_rect(t, &buffer, 0))
	validate_rect(t, segment, group_rect(t, &buffer, 1))
	validate_rect(t, segment, group_rect(t, &buffer, 2))
}

@(test)
port__split__grid_layout__tests__test_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = 0,
		max_x = 12,
		power = 1,
	}
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = 1, y = 1},
		b = {x = 6, y = 4},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	testing.expect_value(t, len(buffer.groups), 7)
	testing.expect_value(t, fragment_count(&buffer), 3)

	rect_compare(t, group_rect(t, &buffer, 0), i_float.Int_Rect{min_x = 1, max_x = 2, min_y = 1, max_y = 2})
	rect_compare(t, group_rect(t, &buffer, 1), i_float.Int_Rect{min_x = 2, max_x = 4, min_y = 1, max_y = 3})
	rect_compare(t, group_rect(t, &buffer, 2), i_float.Int_Rect{min_x = 4, max_x = 6, min_y = 2, max_y = 4})
	validate_rect(t, segment, group_rect(t, &buffer, 0))
	validate_rect(t, segment, group_rect(t, &buffer, 1))
	validate_rect(t, segment, group_rect(t, &buffer, 2))
}

@(test)
port__split__grid_layout__tests__test_1_inv :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = 0,
		max_x = 12,
		power = 1,
	}
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = 1, y = 4},
		b = {x = 6, y = 1},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	testing.expect_value(t, len(buffer.groups), 7)
	testing.expect_value(t, fragment_count(&buffer), 3)

	rect_compare(t, group_rect(t, &buffer, 0), i_float.Int_Rect{min_x = 1, max_x = 2, min_y = 3, max_y = 4})
	rect_compare(t, group_rect(t, &buffer, 1), i_float.Int_Rect{min_x = 2, max_x = 4, min_y = 2, max_y = 4})
	rect_compare(t, group_rect(t, &buffer, 2), i_float.Int_Rect{min_x = 4, max_x = 6, min_y = 1, max_y = 3})
	validate_rect(t, segment, group_rect(t, &buffer, 0))
	validate_rect(t, segment, group_rect(t, &buffer, 1))
	validate_rect(t, segment, group_rect(t, &buffer, 2))
}

@(test)
port__split__grid_layout__tests__test_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = 0,
		max_x = 12,
		power = 1,
	}
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = 1, y = -1},
		b = {x = 6, y = 2},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	testing.expect_value(t, len(buffer.groups), 7)
	testing.expect_value(t, fragment_count(&buffer), 3)

	rect_compare(t, group_rect(t, &buffer, 0), i_float.Int_Rect{min_x = 1, max_x = 2, min_y = -1, max_y = 0})
	rect_compare(t, group_rect(t, &buffer, 1), i_float.Int_Rect{min_x = 2, max_x = 4, min_y = -1, max_y = 1})
	rect_compare(t, group_rect(t, &buffer, 2), i_float.Int_Rect{min_x = 4, max_x = 6, min_y = 0, max_y = 2})
	validate_rect(t, segment, group_rect(t, &buffer, 0))
	validate_rect(t, segment, group_rect(t, &buffer, 1))
	validate_rect(t, segment, group_rect(t, &buffer, 2))
}

@(test)
port__split__grid_layout__tests__test_2_inv :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = 0,
		max_x = 12,
		power = 1,
	}
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = 1, y = 2},
		b = {x = 6, y = -1},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	testing.expect_value(t, len(buffer.groups), 7)
	testing.expect_value(t, fragment_count(&buffer), 3)

	rect_compare(t, group_rect(t, &buffer, 0), i_float.Int_Rect{min_x = 1, max_x = 2, min_y = 1, max_y = 2})
	rect_compare(t, group_rect(t, &buffer, 1), i_float.Int_Rect{min_x = 2, max_x = 4, min_y = 0, max_y = 2})
	rect_compare(t, group_rect(t, &buffer, 2), i_float.Int_Rect{min_x = 4, max_x = 6, min_y = -1, max_y = 1})
	validate_rect(t, segment, group_rect(t, &buffer, 0))
	validate_rect(t, segment, group_rect(t, &buffer, 1))
	validate_rect(t, segment, group_rect(t, &buffer, 2))
}

@(test)
port__split__grid_layout__tests__test_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = 0,
		max_x = 12,
		power = 1,
	}
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = 1, y = 0},
		b = {x = 6, y = 1},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	testing.expect_value(t, len(buffer.groups), 7)
	testing.expect_value(t, fragment_count(&buffer), 3)

	rect_compare(t, group_rect(t, &buffer, 0), i_float.Int_Rect{min_x = 1, max_x = 2, min_y = 0, max_y = 1})
	rect_compare(t, group_rect(t, &buffer, 1), i_float.Int_Rect{min_x = 2, max_x = 4, min_y = 0, max_y = 1})
	rect_compare(t, group_rect(t, &buffer, 2), i_float.Int_Rect{min_x = 4, max_x = 6, min_y = 0, max_y = 1})
	validate_rect(t, segment, group_rect(t, &buffer, 0))
	validate_rect(t, segment, group_rect(t, &buffer, 1))
	validate_rect(t, segment, group_rect(t, &buffer, 2))
}

@(test)
port__split__grid_layout__tests__test_3_inv :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = 0,
		max_x = 12,
		power = 1,
	}
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = 1, y = 1},
		b = {x = 6, y = 0},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	testing.expect_value(t, len(buffer.groups), 7)
	testing.expect_value(t, fragment_count(&buffer), 3)

	rect_compare(t, group_rect(t, &buffer, 0), i_float.Int_Rect{min_x = 1, max_x = 2, min_y = 0, max_y = 1})
	rect_compare(t, group_rect(t, &buffer, 1), i_float.Int_Rect{min_x = 2, max_x = 4, min_y = 0, max_y = 1})
	rect_compare(t, group_rect(t, &buffer, 2), i_float.Int_Rect{min_x = 4, max_x = 6, min_y = 0, max_y = 1})
	validate_rect(t, segment, group_rect(t, &buffer, 0))
	validate_rect(t, segment, group_rect(t, &buffer, 1))
	validate_rect(t, segment, group_rect(t, &buffer, 2))
}

@(test)
port__split__grid_layout__tests__test_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = 0,
		max_x = 12,
		power = 1,
	}
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = 0, y = 0},
		b = {x = 5, y = 3},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	testing.expect_value(t, len(buffer.groups), 7)
	testing.expect_value(t, fragment_count(&buffer), 3)

	rect_compare(t, group_rect(t, &buffer, 0), i_float.Int_Rect{min_x = 0, max_x = 2, min_y = 0, max_y = 2})
	rect_compare(t, group_rect(t, &buffer, 1), i_float.Int_Rect{min_x = 2, max_x = 4, min_y = 1, max_y = 3})
	rect_compare(t, group_rect(t, &buffer, 2), i_float.Int_Rect{min_x = 4, max_x = 5, min_y = 2, max_y = 3})
	validate_rect(t, segment, group_rect(t, &buffer, 0))
	validate_rect(t, segment, group_rect(t, &buffer, 1))
	validate_rect(t, segment, group_rect(t, &buffer, 2))
}

@(test)
port__split__grid_layout__tests__test_5 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = 0,
		max_x = 12,
		power = 1,
	}
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = 1, y = 0},
		b = {x = 4, y = 5},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	testing.expect_value(t, len(buffer.groups), 7)
	testing.expect_value(t, fragment_count(&buffer), 2)

	rect_compare(t, group_rect(t, &buffer, 0), i_float.Int_Rect{min_x = 1, max_x = 2, min_y = 0, max_y = 2})
	rect_compare(t, group_rect(t, &buffer, 1), i_float.Int_Rect{min_x = 2, max_x = 4, min_y = 1, max_y = 5})
}

@(test)
port__split__grid_layout__tests__test_6 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = 0,
		max_x = 12,
		power = 1,
	}
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = 0, y = 0},
		b = {x = 6, y = 6},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	testing.expect_value(t, len(buffer.groups), 7)
	testing.expect_value(t, fragment_count(&buffer), 3)

	rect_compare(t, group_rect(t, &buffer, 0), i_float.Int_Rect{min_x = 0, max_x = 2, min_y = 0, max_y = 2})
	rect_compare(t, group_rect(t, &buffer, 1), i_float.Int_Rect{min_x = 2, max_x = 4, min_y = 2, max_y = 4})
	rect_compare(t, group_rect(t, &buffer, 2), i_float.Int_Rect{min_x = 4, max_x = 6, min_y = 4, max_y = 6})
}

@(test)
port__split__grid_layout__tests__test_7 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = 0,
		max_x = 12,
		power = 1,
	}
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = 1, y = 1},
		b = {x = 5, y = 5},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	testing.expect_value(t, len(buffer.groups), 7)
	testing.expect_value(t, fragment_count(&buffer), 3)

	rect_compare(t, group_rect(t, &buffer, 0), i_float.Int_Rect{min_x = 1, max_x = 2, min_y = 1, max_y = 2})
	rect_compare(t, group_rect(t, &buffer, 1), i_float.Int_Rect{min_x = 2, max_x = 4, min_y = 2, max_y = 4})
	rect_compare(t, group_rect(t, &buffer, 2), i_float.Int_Rect{min_x = 4, max_x = 5, min_y = 4, max_y = 5})
}

@(test)
port__split__grid_layout__tests__test_7_inv :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = 0,
		max_x = 12,
		power = 1,
	}
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = 1, y = 5},
		b = {x = 5, y = 1},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	testing.expect_value(t, len(buffer.groups), 7)
	testing.expect_value(t, fragment_count(&buffer), 3)

	rect_compare(t, group_rect(t, &buffer, 0), i_float.Int_Rect{min_x = 1, max_x = 2, min_y = 4, max_y = 5})
	rect_compare(t, group_rect(t, &buffer, 1), i_float.Int_Rect{min_x = 2, max_x = 4, min_y = 2, max_y = 4})
	rect_compare(t, group_rect(t, &buffer, 2), i_float.Int_Rect{min_x = 4, max_x = 5, min_y = 1, max_y = 2})
}

@(test)
port__split__grid_layout__tests__test_8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = 0,
		max_x = 12,
		power = 1,
	}
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = 0, y = 0},
		b = {x = 7, y = 0},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	testing.expect_value(t, len(buffer.groups), 7)
	testing.expect_value(t, fragment_count(&buffer), 4)

	rect_compare(t, group_rect(t, &buffer, 0), i_float.Int_Rect{min_x = 0, max_x = 2, min_y = 0, max_y = 0})
	rect_compare(t, group_rect(t, &buffer, 1), i_float.Int_Rect{min_x = 2, max_x = 4, min_y = 0, max_y = 0})
	rect_compare(t, group_rect(t, &buffer, 2), i_float.Int_Rect{min_x = 4, max_x = 6, min_y = 0, max_y = 0})
	rect_compare(t, group_rect(t, &buffer, 3), i_float.Int_Rect{min_x = 6, max_x = 7, min_y = 0, max_y = 0})
}

@(test)
port__split__grid_layout__tests__test_9 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = 0,
		max_x = 12,
		power = 1,
	}
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = 1, y = 1},
		b = {x = 1, y = 9},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	testing.expect_value(t, len(buffer.groups), 7)
	testing.expect_value(t, fragment_count(&buffer), 1)

	rect_compare(t, group_rect(t, &buffer, 0), i_float.Int_Rect{min_x = 1, max_x = 1, min_y = 1, max_y = 9})
}

@(test)
port__split__grid_layout__tests__test_9_inv :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = 0,
		max_x = 12,
		power = 1,
	}
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = 1, y = 9},
		b = {x = 1, y = 1},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	testing.expect_value(t, len(buffer.groups), 7)
	testing.expect_value(t, fragment_count(&buffer), 1)

	rect_compare(t, group_rect(t, &buffer, 0), i_float.Int_Rect{min_x = 1, max_x = 1, min_y = 1, max_y = 9})
}

@(test)
port__split__grid_layout__tests__test_10 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = -1_000_000,
		max_x = 1_000_000,
		power = 10,
	}

	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = -100_000, y = -100_000},
		b = {x = 100_000, y = 100_000},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	for group in buffer.groups {
		for fragment in group {
			rect := fragment.rect
			p0 := i_float.Int_Point{rect.min_x, rect.min_y}
			p1 := i_float.Int_Point{rect.max_x, rect.min_y}
			p2 := i_float.Int_Point{rect.min_x, rect.max_y}
			p3 := i_float.Int_Point{rect.max_x, rect.max_y}

			testing.expect(t, i_float.triangle_is_cw_or_line(p0, segment.a, segment.b))
			testing.expect(t, i_float.triangle_is_cw_or_line(p1, segment.a, segment.b))
			testing.expect(t, i_float.triangle_is_cw_or_line(p2, segment.b, segment.a))
			testing.expect(t, i_float.triangle_is_cw_or_line(p3, segment.b, segment.a))
		}
	}
}

@(test)
port__split__grid_layout__tests__test_11 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = -10,
		max_x = 10,
		power = 1,
	}
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = -6, y = 0},
		b = {x = 4, y = 2},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	testing.expect_value(t, len(buffer.groups), 11)
	testing.expect_value(t, fragment_count(&buffer), 5)
	validate_rect(t, segment, group_rect(t, &buffer, 2))
	validate_rect(t, segment, group_rect(t, &buffer, 3))
	validate_rect(t, segment, group_rect(t, &buffer, 4))
	validate_rect(t, segment, group_rect(t, &buffer, 5))
	validate_rect(t, segment, group_rect(t, &buffer, 6))

	rect_compare(t, group_rect(t, &buffer, 2), i_float.Int_Rect{min_x = -6, max_x = -4, min_y = 0, max_y = 1})
	rect_compare(t, group_rect(t, &buffer, 3), i_float.Int_Rect{min_x = -4, max_x = -2, min_y = 0, max_y = 1})
	rect_compare(t, group_rect(t, &buffer, 4), i_float.Int_Rect{min_x = -2, max_x = 0, min_y = 0, max_y = 2})
	rect_compare(t, group_rect(t, &buffer, 5), i_float.Int_Rect{min_x = 0, max_x = 2, min_y = 1, max_y = 2})
	rect_compare(t, group_rect(t, &buffer, 6), i_float.Int_Rect{min_x = 2, max_x = 4, min_y = 1, max_y = 2})
}

@(test)
port__split__grid_layout__tests__test_12 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = -10,
		max_x = 10,
		power = 1,
	}
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = -8, y = -10},
		b = {x = -8, y = -9},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	testing.expect_value(t, len(buffer.groups), 11)
	testing.expect_value(t, fragment_count(&buffer), 1)

	rect_compare(t, group_rect(t, &buffer, 1), i_float.Int_Rect{min_x = -8, max_x = -8, min_y = -10, max_y = -9})
}

@(test)
port__split__grid_layout__tests__test_13 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = -100_000,
		max_x = 100_000,
		power = 10,
	}

	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = -83143, y = 65289},
		b = {x = 45253, y = -76778},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	for group in buffer.groups {
		for fragment in group {
			validate_rect(t, segment, fragment.rect)
		}
	}
}

@(test)
port__split__grid_layout__tests__test_14 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := Grid_Layout {
		min_x = -100_000,
		max_x = 100_000,
		power = 10,
	}

	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	segment := X_Segment {
		a = {x = -78454, y = -40819},
		b = {x = 47599, y = -57780},
	}
	segments := []X_Segment{segment}
	fragment_buffer_init_fragment_buffer(&buffer, segments)

	fragment_buffer_add_segment(&buffer, 0, segment)

	for group in buffer.groups {
		for fragment in group {
			validate_rect(t, segment, fragment.rect)
		}
	}
}

// The body of the `test_loop_range_*` tests, which differ only in their
// layout's range and power: every segment between two grid points, in
// point order.
loop_range :: proc(t: ^testing.T, min_x, max_x, min_y, max_y: i32, power: u32) {
	layout := Grid_Layout {
		min_x = min_x,
		max_x = max_x,
		power = power,
	}

	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	a := i_float.Int_Point{min_x, min_y - 1}

	for {
		ai, a_ok := next_point(a, min_y, max_x, max_y)
		if !a_ok {
			break
		}
		a = ai
		b := a
		for {
			bi, b_ok := next_point(b, min_y, max_x, max_y)
			if !b_ok {
				break
			}
			b = bi

			segment := X_Segment {
				a = a,
				b = b,
			}

			segments := []X_Segment{segment}
			fragment_buffer_init_fragment_buffer(&buffer, segments)

			fragment_buffer_add_segment(&buffer, 0, segment)

			for group in buffer.groups {
				for fragment in group {
					if !validate_rect(t, segment, fragment.rect) {
						return
					}
				}
			}

			fragment_buffer_clear(&buffer)
		}
	}
}

@(test)
port__split__grid_layout__tests__test_loop_range_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	loop_range(t, -10, 10, -10, 10, 1)
}

@(test)
port__split__grid_layout__tests__test_loop_range_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	loop_range(t, -20, 20, -20, 20, 2)
}

@(test)
port__split__grid_layout__tests__test_loop_range_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	loop_range(t, -20, 20, -20, 20, 3)
}

@(test)
port__split__grid_layout__tests__test_loop_range_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	loop_range(t, -20, 20, -20, 20, 4)
}

rect_compare :: proc(t: ^testing.T, a: i_float.Int_Rect, b: i_float.Int_Rect, loc := #caller_location) {
	testing.expect_value(t, a.min_x, b.min_x, loc = loc)
	testing.expect_value(t, a.max_x, b.max_x, loc = loc)
	testing.expect_value(t, a.min_y, b.min_y, loc = loc)
	testing.expect_value(t, a.max_y, b.max_y, loc = loc)
}

// Returns whether every check passed.
validate_rect :: proc(t: ^testing.T, segment: X_Segment, rect: i_float.Int_Rect, loc := #caller_location) -> bool {
	p0 := i_float.Int_Point{rect.min_x, rect.min_y}
	p1 := i_float.Int_Point{rect.max_x, rect.min_y}
	p2 := i_float.Int_Point{rect.min_x, rect.max_y}
	p3 := i_float.Int_Point{rect.max_x, rect.max_y}

	a0 := i_float.triangle_area_two(p0, segment.a, segment.b)
	a1 := i_float.triangle_area_two(p1, segment.a, segment.b)
	a2 := i_float.triangle_area_two(p2, segment.b, segment.a)
	a3 := i_float.triangle_area_two(p3, segment.b, segment.a)

	ok := testing.expect(t, a0 <= 0, loc = loc)
	ok &= testing.expect(t, a1 <= 0, loc = loc)
	ok &= testing.expect(t, a2 <= 0, loc = loc)
	ok &= testing.expect(t, a3 <= 0, loc = loc)
	return ok
}

next_point :: proc(
	point: i_float.Int_Point,
	min_y: i32,
	max_x: i32,
	max_y: i32,
) -> (
	next: i_float.Int_Point,
	ok: bool,
) {
	x := point.x
	y := point.y + 1
	if y <= max_y {
		return i_float.Int_Point{x, y}, true
	}
	y = min_y
	x += 1
	if x <= max_x {
		return i_float.Int_Point{x, y}, true
	}

	return
}

fragment_count :: proc(buffer: ^Fragment_Buffer) -> int {
	s := 0
	for group in buffer.groups {
		s += len(group)
	}
	return s
}

// The rectangle of the group's first fragment; fails the test when the group is
// empty.
group_rect :: proc(t: ^testing.T, buffer: ^Fragment_Buffer, index: int, loc := #caller_location) -> i_float.Int_Rect {
	if !testing.expectf(
		t,
		index < len(buffer.groups) && len(buffer.groups[index]) > 0,
		"no fragment in group %d",
		index,
		loc = loc,
	) {
		return {}
	}
	return buffer.groups[index][0].rect
}
