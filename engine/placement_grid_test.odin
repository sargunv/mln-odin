#+test
#+private file
package mln_engine

import "core:slice"
import "core:testing"
import "mln:support/testkit"

aabb :: proc(x1, y1, x2, y2: f32) -> Shape {
	return Grid_Aabb{min = {x1, y1}, max = {x2, y2}}
}

circle :: proc(x, y, radius: f32) -> Shape {
	return Shape_Circle{center = {x, y}, radius = radius}
}

// The values `shape` finds, in temp memory.
query :: proc(grid: ^Grid($T), shape: Shape) -> []T {
	shape := shape
	values := make([dynamic]T, context.temp_allocator)
	it := grid_query(grid, &shape)
	for value in grid_query_next(&it) {
		append(&values, value^)
	}
	return values[:]
}

expect_query :: proc(t: ^testing.T, grid: ^Grid($T), shape: Shape, expected: []T, loc := #caller_location) {
	found := query(grid, shape)
	testing.expectf(t, slice.equal(found, expected), "%v finds %v, not %v", shape, found, expected, loc = loc)
}

// Whether any value's shape intersects `shape`.
any_shape :: proc(grid: ^Grid(i16), shape: Shape) -> bool {
	shape := shape
	return grid_any(grid, &shape, proc(_: ^i16, accept: bool) -> bool {return accept}, true)
}

// Whether a shape of the value `wanted` intersects `shape`.
any_value :: proc(grid: ^Grid(i16), shape: Shape, wanted: i16) -> bool {
	shape := shape
	return grid_any(grid, &shape, proc(value: ^i16, wanted: i16) -> bool {return value^ == wanted}, wanted)
}

// Whether it spans cells or sits in one, a reversed box overlaps
// nothing, on every path a query takes.
@(test)
placement__grid__tests__a_reversed_box_overlaps_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	grid := grid_make(i16, {100, 100}, 10, nil)
	defer grid_destroy(&grid)
	grid_insert(&grid, 0, aabb(60, 10, 20, 30))
	grid_insert(&grid, 1, aabb(25, 55, 21, 59))
	grid_insert(&grid, 2, aabb(80, 80, 90, 90))
	for shape in ([]Shape{aabb(30, 15, 40, 25), aabb(60, 10, 20, 30), aabb(10, 0, 70, 40), aabb(20, 50, 30, 60), circle(23, 57, 5)}) {
		testing.expectf(t, !any_shape(&grid, shape), "%v", shape)
	}
	expect_query(t, &grid, aabb(-1, -1, 101, 101), []i16{2})
	// A reversed query box finds nothing either.
	expect_query(t, &grid, aabb(90, 80, 80, 90), []i16{})
}

@(test)
placement__grid__tests__a_query_finds_the_boxes_it_overlaps :: proc(t: ^testing.T) {
	testkit.begin(t)
	grid := grid_make(i16, {100, 100}, 10, nil)
	defer grid_destroy(&grid)
	grid_insert(&grid, 0, aabb(4, 10, 6, 30))
	grid_insert(&grid, 1, aabb(4, 10, 30, 12))
	grid_insert(&grid, 2, aabb(-10, 30, 5, 35))

	expect_query(t, &grid, aabb(4, 10, 5, 11), []i16{0, 1})
	expect_query(t, &grid, aabb(24, 10, 25, 11), []i16{1})
	expect_query(t, &grid, aabb(40, 40, 100, 100), []i16{})
	expect_query(t, &grid, aabb(-6, 0, 3, 100), []i16{2})
	expect_query(t, &grid, aabb(-1000, -1000, 1000, 1000), []i16{0, 1, 2})
}

@(test)
placement__grid__tests__reset_empties_the_grid :: proc(t: ^testing.T) {
	testkit.begin(t)
	grid := grid_make(i16, {100, 100}, 10, nil)
	defer grid_destroy(&grid)
	grid_insert(&grid, 0, aabb(4, 10, 6, 30))
	grid_insert(&grid, 1, circle(50, 50, 5))
	everything := aabb(-1000, -1000, 1000, 1000)

	grid_reset(&grid, {100, 100}, 10)
	testing.expect(t, grid_is_empty(&grid))
	expect_query(t, &grid, everything, []i16{})
	grid_insert(&grid, 2, aabb(4, 10, 6, 30))
	expect_query(t, &grid, everything, []i16{2})

	grid_reset(&grid, {200, 50}, 10)
	testing.expect(t, grid_is_empty(&grid))
	grid_insert(&grid, 3, aabb(150, 10, 160, 20))
	expect_query(t, &grid, aabb(155, 15, 156, 16), []i16{3})
}

@(test)
placement__grid__tests__a_value_inserted_more_than_once_is_found_once_per_box :: proc(t: ^testing.T) {
	testkit.begin(t)
	grid := grid_make(i16, {100, 100}, 10, nil)
	defer grid_destroy(&grid)
	grid_insert(&grid, 123, aabb(3, 4, 4, 4))
	grid_insert(&grid, 123, aabb(13, 13, 14, 14))
	grid_insert(&grid, 123, aabb(23, 23, 24, 24))

	expect_query(t, &grid, aabb(0, 0, 30, 30), []i16{123, 123, 123})
}

@(test)
placement__grid__tests__circles_hit_circles :: proc(t: ^testing.T) {
	testkit.begin(t)
	grid := grid_make(i16, {100, 100}, 10, nil)
	defer grid_destroy(&grid)
	grid_insert(&grid, 0, circle(50, 50, 10))
	grid_insert(&grid, 1, circle(60, 60, 15))
	grid_insert(&grid, 2, circle(-10, 110, 20))

	testing.expect(t, any_shape(&grid, circle(55, 55, 2)))
	testing.expect(t, !any_shape(&grid, circle(10, 10, 10)))
	testing.expect(t, any_shape(&grid, circle(0, 100, 10)))
	testing.expect(t, any_shape(&grid, circle(80, 60, 10)))
}

@(test)
placement__grid__tests__boxes_hit_circles :: proc(t: ^testing.T) {
	testkit.begin(t)
	grid := grid_make(i16, {100, 100}, 10, nil)
	defer grid_destroy(&grid)
	grid_insert(&grid, 0, circle(50, 50, 10))
	grid_insert(&grid, 1, circle(60, 60, 15))
	grid_insert(&grid, 2, circle(-10, 110, 20))

	expect_query(t, &grid, aabb(45, 45, 55, 55), []i16{0, 1})
	expect_query(t, &grid, aabb(0, 0, 30, 30), []i16{})
	expect_query(t, &grid, aabb(0, 80, 20, 100), []i16{2})
}

@(test)
placement__grid__tests__any_skips_rejected_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	grid := grid_make(i16, {100, 100}, 10, nil)
	defer grid_destroy(&grid)
	grid_insert(&grid, 0, aabb(0, 0, 50, 50))
	grid_insert(&grid, 1, circle(30, 30, 10))

	testing.expect(t, any_value(&grid, aabb(25, 25, 35, 35), 1))
	testing.expect(t, !any_value(&grid, aabb(25, 25, 35, 35), 2))
	// The whole grid takes the path that skips the cells.
	testing.expect(t, any_value(&grid, aabb(-1, -1, 101, 101), 1))
	testing.expect(t, !any_value(&grid, aabb(-1, -1, 101, 101), 2))
}

@(test)
placement__grid__tests__large_grids_reach_their_last_cell :: proc(t: ^testing.T) {
	testkit.begin(t)
	grid := grid_make(i16, {5000, 5000}, 25, nil)
	defer grid_destroy(&grid)
	grid_insert(&grid, 0, aabb(4500, 4500, 4900, 4900))
	expect_query(t, &grid, aabb(4000, 4000, 5000, 5000), []i16{0})
}

@(test)
placement__grid__tests__unused_grid_allocates_no_cells_and_reset_reuses_capacity_across_resizes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	grid := grid_make(u32, {500, 500}, 25, nil)
	defer grid_destroy(&grid)
	testing.expect_value(t, cap(grid.heads), 0)
	grid_reset(&grid, {700, 700}, 25)
	testing.expect_value(t, cap(grid.heads), 0)

	// Grow to the larger size (like pitch leaving 0), then shrink back.
	grid_insert(&grid, 1, aabb(10, 10, 20, 20))
	large_cap := cap(grid.heads)
	testing.expect(t, large_cap >= grid.columns * grid.rows)

	grid_reset(&grid, {500, 500}, 25)
	testing.expect_value(t, cap(grid.heads), large_cap)
	grid_insert(&grid, 2, aabb(10, 10, 20, 20))
	expect_query(t, &grid, aabb(12, 12, 15, 15), []u32{2})
}

// Boxes that touch overlap, circles that touch don't, and a box and a circle
// that touch do, at an edge as at a corner.
@(test)
port__placement__grid__shapes_that_touch :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		a, b: Shape,
		hit:  bool,
	}
	cases := [?]Case {
		{aabb(0, 0, 10, 10), aabb(10, 0, 20, 10), true},
		{aabb(0, 0, 10, 10), aabb(0, 10, 10, 20), true},
		{aabb(0, 0, 10, 10), aabb(10.5, 0, 20, 10), false},
		{aabb(0, 0, 10, 10), aabb(0, 10.5, 10, 20), false},
		// A box without a width or height holds the points it is of.
		{aabb(5, 5, 5, 5), aabb(0, 0, 10, 10), true},
		{aabb(5, 5, 5, 5), circle(5, 5, 1), true},
		{circle(0, 0, 5), circle(10, 0, 5), false},
		{circle(0, 0, 5), circle(9.5, 0, 5), true},
		{aabb(0, 0, 10, 10), circle(15, 5, 5), true},
		{aabb(0, 0, 10, 10), circle(5, 15, 5), true},
		{aabb(0, 0, 10, 10), circle(15.5, 5, 5), false},
		{aabb(0, 0, 10, 10), circle(5, 15.5, 5), false},
		// 3 and 4 past a corner is 5 from it.
		{aabb(0, 0, 10, 10), circle(13, 14, 5), true},
		{aabb(0, 0, 10, 10), circle(13.5, 14, 5), false},
		{aabb(0, 0, 10, 10), circle(-3, -4, 5), true},
		// A reversed box holds nothing, though a circle spans it.
		{aabb(10, 0, 0, 10), circle(5, 5, 20), false},
		{aabb(0, 10, 10, 0), circle(5, 5, 20), false},
	}
	for c_ in cases {
		a, b := c_.a, c_.b
		testing.expectf(t, shape_intersects(&a, &b) == c_.hit, "%v and %v: not %v", a, b, c_.hit)
		testing.expectf(t, shape_intersects(&b, &a) == c_.hit, "%v and %v: not %v", b, a, c_.hit)
	}
}

// A shape past an edge is listed in the edge's cells, and a query finds it as
// far as the query reaches into the plane.
@(test)
port__placement__grid__queries_at_the_edges_of_the_plane :: proc(t: ^testing.T) {
	testkit.begin(t)
	grid := grid_make(i16, {100, 50}, 10, nil)
	defer grid_destroy(&grid)
	grid_insert(&grid, 0, aabb(-20, -20, 5, 5))
	grid_insert(&grid, 1, aabb(95, 45, 120, 70))
	grid_insert(&grid, 2, aabb(200, 10, 210, 20))

	expect_query(t, &grid, aabb(-5, -5, 0, 0), []i16{0})
	expect_query(t, &grid, aabb(-5, -5, -1, 1), []i16{})
	expect_query(t, &grid, aabb(-5, -5, 1, -1), []i16{})
	expect_query(t, &grid, aabb(99, 49, 110, 60), []i16{1})
	expect_query(t, &grid, aabb(100, 49, 110, 60), []i16{})
	expect_query(t, &grid, aabb(99, 50, 110, 60), []i16{})
	// It stops at the plane, unless it spans all of it.
	expect_query(t, &grid, aabb(90, 0, 205, 50), []i16{1, 2})
	expect_query(t, &grid, aabb(0, 0, 100, 50), []i16{0, 1})
	// The order is that of insertion, whatever cells the shapes are in.
	grid_insert(&grid, 3, aabb(0, 0, 99, 49))
	grid_insert(&grid, 4, aabb(0, 0, 9, 9))
	expect_query(t, &grid, aabb(1, 1, 99, 49), []i16{0, 1, 3, 4})
}

// A value that counts its drops.
Counted :: struct {
	drops: ^int, // Borrowed: valid until the test ends.
}

// `destroy_t` runs once for each value, in whatever way the grid lets go of it.
@(test)
port__placement__grid__drops_each_value_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	destroy :: proc(value: ^Counted) {
		value.drops^ += 1
	}
	drops, copies := 0, 0
	grid := grid_make(Counted, {100, 100}, 10, destroy)
	defer grid_destroy(&grid)
	grid_insert(&grid, Counted{&drops}, aabb(4, 10, 6, 30))
	grid_insert(&grid, Counted{&drops}, circle(50, 50, 5))

	// The copy's values are the clones, not those they were cloned from.
	context.user_ptr = &copies
	copy_ := grid_clone(&grid, proc(_: ^Counted) -> Counted {return Counted{(^int)(context.user_ptr)}})
	testing.expect_value(t, len(query(&copy_, aabb(0, 0, 100, 100))), 2)
	testing.expect_value(t, drops, 0)

	grid_reset(&grid, {100, 100}, 10)
	testing.expect_value(t, drops, 2)
	testing.expect_value(t, len(query(&copy_, aabb(0, 0, 100, 100))), 2)

	grid_insert(&grid, Counted{&drops}, aabb(4, 10, 6, 30))
	grid_destroy(&grid)
	testing.expect_value(t, drops, 3)
	grid_destroy(&grid)
	testing.expect_value(t, drops, 3)

	testing.expect_value(t, copies, 0)
	grid_destroy(&copy_)
	testing.expect_value(t, copies, 2)
}

// Copies each value with `clone_t`, nil when `T` owns nothing, which runs with
// `context.allocator` set to `allocator`. Returns memory from `allocator`; free
// it with `grid_destroy`.
@(require_results)
grid_clone :: proc(self: ^Grid($T), clone_t: proc(value: ^T) -> T, allocator := context.allocator) -> Grid(T) {
	context.allocator = allocator
	clone := self^
	clone.elements = slice.clone_to_dynamic(self.elements[:], allocator)
	if clone_t != nil {
		for &element, i in clone.elements {
			element.item = clone_t(&self.elements[i].item)
		}
	}
	clone.heads = slice.clone_to_dynamic(self.heads[:], allocator)
	clone.entries = slice.clone_to_dynamic(self.entries[:], allocator)
	clone.allocator = allocator
	return clone
}
