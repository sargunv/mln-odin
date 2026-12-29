#+test
#+private file
package mln_third_party_i_tree

import "core:testing"
import "mln:support/testkit"

Point :: struct {
	x: i32,
	y: i32,
}

Segment :: struct {
	a: Point,
	b: Point,
}

segment_y_range :: proc(self: Segment) -> Seg_Range(i32) {
	if self.a.y < self.b.y {
		return Seg_Range(i32){min = self.a.y, max = self.b.y}
	}
	return Seg_Range(i32){min = self.b.y, max = self.a.y}
}

segment_expiration :: proc(self: Segment) -> i32 {
	return max(self.a.x, self.b.x)
}

@(test)
port__seg__tree__tests__test_00 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tree, ok := seg_exp_tree_make(i32, i32, Segment, Seg_Range(i32){min = 0, max = 128}, segment_expiration)
	if !testing.expect(t, ok) {
		return
	}
	defer seg_exp_tree_destroy(&tree)
	s := Segment {
		a = Point{x = 0, y = 2},
		b = Point{x = 2, y = 100},
	}
	seg_exp_tree_insert_by_range(&tree, segment_y_range(s), s)
	seg_exp_tree_clear(&tree)
	for &chunk in tree.chunks {
		testing.expect(t, chunk_is_empty(&chunk))
	}
}

@(test)
port__seg__tree__tests__test_01 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tree, ok := seg_exp_tree_make(i32, i32, Segment, Seg_Range(i32){min = 0, max = 128}, segment_expiration)
	if !testing.expect(t, ok) {
		return
	}
	defer seg_exp_tree_destroy(&tree)
	s := Segment {
		a = Point{x = 0, y = 2},
		b = Point{x = 2, y = 100},
	}
	seg_exp_tree_insert_by_range(&tree, segment_y_range(s), s)
	result := make([dynamic]Segment, context.temp_allocator)
	it := seg_exp_tree_iter_by_range(&tree, Seg_Range(i32){min = 0, max = 100}, 0)
	for val in seg_exp_tree_iterator_next(&it) {
		append(&result, val)
	}
	testing.expect_value(t, len(result), 1)
}

@(test)
port__seg__tree__tests__test_02 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tree, ok := seg_exp_tree_make(i32, i32, Segment, Seg_Range(i32){min = 0, max = 128}, segment_expiration)
	if !testing.expect(t, ok) {
		return
	}
	defer seg_exp_tree_destroy(&tree)
	s0 := Segment {
		a = Point{x = 0, y = 10},
		b = Point{x = 2, y = 100},
	}
	s1 := Segment {
		a = Point{x = 0, y = 20},
		b = Point{x = 2, y = 80},
	}

	seg_exp_tree_insert_by_range(&tree, segment_y_range(s0), s0)
	seg_exp_tree_insert_by_range(&tree, segment_y_range(s1), s1)

	result := make([dynamic]Segment, context.temp_allocator)
	it := seg_exp_tree_iter_by_range(&tree, Seg_Range(i32){min = 15, max = 90}, 0)
	for val in seg_exp_tree_iterator_next(&it) {
		append(&result, val)
	}
	testing.expect_value(t, len(result), 2)
}

@(test)
port__seg__tree__tests__test_03 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tree, ok := seg_exp_tree_make(i32, i32, Segment, Seg_Range(i32){min = 0, max = 128}, segment_expiration)
	if !testing.expect(t, ok) {
		return
	}
	defer seg_exp_tree_destroy(&tree)
	s0 := Segment {
		a = Point{x = 0, y = 10},
		b = Point{x = 2, y = 20},
	}
	s1 := Segment {
		a = Point{x = 0, y = 80},
		b = Point{x = 2, y = 100},
	}

	seg_exp_tree_insert_by_range(&tree, segment_y_range(s0), s0)
	seg_exp_tree_insert_by_range(&tree, segment_y_range(s1), s1)

	result := make([dynamic]Segment, context.temp_allocator)
	it := seg_exp_tree_iter_by_range(&tree, Seg_Range(i32){min = 40, max = 60}, 0)
	for val in seg_exp_tree_iterator_next(&it) {
		append(&result, val)
	}
	testing.expect_value(t, len(result), 0)
}

@(test)
port__seg__tree__tests__test_04 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tree, ok := seg_exp_tree_make(i32, i32, Segment, Seg_Range(i32){min = -10240, max = 15360}, segment_expiration)
	if !testing.expect(t, ok) {
		return
	}
	defer seg_exp_tree_destroy(&tree)
	s0 := Segment {
		a = Point{x = 0, y = -10240},
		b = Point{x = 10, y = 10240},
	}
	s1 := Segment {
		a = Point{x = 0, y = -10240},
		b = Point{x = 10240, y = -10240},
	}

	m0 := layout_intersect_mask(&tree.layout, segment_y_range(s0).min, segment_y_range(s0).max)
	m1 := layout_intersect_mask(&tree.layout, segment_y_range(s1).min, segment_y_range(s1).max)

	testing.expect(t, m0 & m1 != 0)

	seg_exp_tree_insert_by_range(&tree, segment_y_range(s0), s0)

	result := make([dynamic]Segment, context.temp_allocator)
	it := seg_exp_tree_iter_by_range(&tree, segment_y_range(s1), 0)
	for val in seg_exp_tree_iterator_next(&it) {
		append(&result, val)
	}
	testing.expect_value(t, len(result), 1)
}
