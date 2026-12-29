package mln_engine

// A uniform grid of boxes and circles, which placement fills with the shapes it
// places and tests each new shape against.

import "base:runtime"
import "core:math/linalg"
import "core:slice"
import "mln:support"
import glam "mln:third_party/glam"

// An axis-aligned box, from its `min` corner to its `max` corner.
Grid_Aabb :: struct {
	min: [2]f32 `debug:"min"`,
	max: [2]f32 `debug:"max"`,
}

// Whether the box is reversed on an axis, its `min` past its `max`, as negative
// padding makes. It holds no point.
@(private = "file")
grid_aabb_is_empty :: proc(self: ^Grid_Aabb) -> bool {
	return self.min.x > self.max.x || self.min.y > self.max.y
}

// Whether the boxes overlap or touch. An empty box overlaps none.
@(private = "file")
grid_aabb_intersects :: proc(self, other: ^Grid_Aabb) -> bool {
	return(
		!grid_aabb_is_empty(self) &&
		!grid_aabb_is_empty(other) &&
		self.min.x <= other.max.x &&
		self.min.y <= other.max.y &&
		other.min.x <= self.max.x &&
		other.min.y <= self.max.y \
	)
}

// A collision shape in viewport pixels: a box or a circle.
Shape :: union #no_nil {
	Grid_Aabb,
	Shape_Circle,
}

Shape_Circle :: struct {
	center: [2]f32,
	radius: f32,
}

// The smallest box that holds the shape.
@(private, require_results)
shape_bounds :: proc(self: ^Shape) -> Grid_Aabb {
	switch s in self {
	case Grid_Aabb:
		return s
	case Shape_Circle:
		return {min = s.center - s.radius, max = s.center + s.radius}
	}
	return {}
}

// Whether the shapes overlap. Boxes that touch overlap; circles that
// touch don't. An empty box overlaps nothing.
@(private, require_results)
shape_intersects :: proc(self, other: ^Shape) -> bool {
	aabb: ^Grid_Aabb
	circle: ^Shape_Circle
	switch &a in self {
	case Grid_Aabb:
		switch &b in other {
		case Grid_Aabb:
			return grid_aabb_intersects(&a, &b)
		case Shape_Circle:
			aabb, circle = &a, &b
		}
	case Shape_Circle:
		switch &b in other {
		case Grid_Aabb:
			aabb, circle = &b, &a
		case Shape_Circle:
			radii := a.radius + b.radius
			return radii * radii > linalg.length2(a.center - b.center)
		}
	}

	if grid_aabb_is_empty(aabb) {
		return false
	}
	half_size := (aabb.max - aabb.min) / 2.0
	distance := linalg.abs(circle.center - (aabb.min + half_size))
	reach := half_size + circle.radius
	if distance.x > reach.x || distance.y > reach.y {
		return false
	}
	if distance.x <= half_size.x || distance.y <= half_size.y {
		return true
	}
	return linalg.length2(distance - half_size) <= circle.radius * circle.radius
}

// Sentinel head/next index marking the end of a cell's intrusive list.
@(private = "file")
EMPTY :: max(u32)

@(private = "file")
Cell_Entry :: struct {
	element: u32,
	next:    u32,
}

// A shape of a `Grid` and its value.
@(private)
Grid_Element :: struct($T: typeid) {
	item:  T, // Owned.
	shape: Shape,
}

// Shapes in a plane from the origin to `size`, each with a value. The
// plane is cut into square cells, and each cell lists the shapes whose
// bounds touch it, so a query tests only the shapes that share a cell with
// it. A shape outside the plane is listed in the cells at its edge.
//
// Owns its values: free it with `grid_destroy`.
@(private)
Grid :: struct($T: typeid) {
	size:      [2]f32,
	cell_size: f32,
	columns:   int,
	rows:      int,
	// Cells per unit, in x and y.
	scale:     [2]f32,
	elements:  [dynamic]Grid_Element(T), // Owned.
	// Head index into `entries` for each cell, row by row, or `EMPTY`.
	// Filled on the first cell insertion so an unused grid (such as
	// `Collision_Index.ignored_grid`) allocates nothing.
	heads:     [dynamic]u32, // Owned.
	// Flat pool of intrusive list nodes shared across all cells.
	entries:   [dynamic]Cell_Entry, // Owned.
	// Destroys a value the grid lets go of; nil when `T` owns nothing.
	destroy_t: proc(value: ^T),
	allocator: runtime.Allocator,
}

// An empty grid over a plane of `size`, with cells `cell_size` wide, which
// destroys its values with `destroy_t`, nil when `T` owns nothing. `destroy_t`
// runs with `context.allocator` set to `allocator`, which the grid's lists are
// from; free the grid with `grid_destroy`.
@(private, require_results)
grid_make :: proc(
	$T: typeid,
	size: [2]f32,
	cell_size: f32,
	destroy_t: proc(value: ^T),
	allocator := context.allocator,
) -> Grid(T) {
	assert(size.x > 0.0 && size.y > 0.0 && cell_size > 0.0)
	cell_counts := glam.vec2_max(glam.vec2_ceil(size / cell_size), {1, 1})
	columns, rows := support.saturating_cast(int, cell_counts.x), support.saturating_cast(int, cell_counts.y)
	return Grid(T) {
		size = size,
		cell_size = cell_size,
		columns = columns,
		rows = rows,
		scale = cell_counts / size,
		elements = make([dynamic]Grid_Element(T), allocator),
		heads = make([dynamic]u32, allocator),
		entries = make([dynamic]Cell_Entry, allocator),
		destroy_t = destroy_t,
		allocator = allocator,
	}
}

// Destroys the values in the order they were inserted.
@(private = "file")
grid_destroy_values :: proc(self: ^Grid($T)) {
	if self.destroy_t == nil {
		return
	}
	for &element in self.elements {
		support.destroy_with(&element.item, self.destroy_t, self.allocator)
	}
}

// Destroys the values in the order they were inserted, and frees the lists.
@(private)
grid_destroy :: proc(self: ^Grid($T)) {
	grid_destroy_values(self)
	delete(self.elements)
	delete(self.heads)
	delete(self.entries)
	self^ = {}
}

// Empties the grid, destroying its values, and sizes it as `grid_make` does,
// keeping its backing buffers' capacities across resets and size changes.
@(private)
grid_reset :: proc(self: ^Grid($T), size: [2]f32, cell_size: f32) {
	assert(size.x > 0.0 && size.y > 0.0 && cell_size > 0.0)
	if size != self.size || cell_size != self.cell_size {
		cell_counts := glam.vec2_max(glam.vec2_ceil(size / cell_size), {1, 1})
		self.size = size
		self.cell_size = cell_size
		self.columns = support.saturating_cast(int, cell_counts.x)
		self.rows = support.saturating_cast(int, cell_counts.y)
		self.scale = cell_counts / size
	}
	grid_destroy_values(self)
	clear(&self.elements)
	clear(&self.entries)
	if len(self.heads) != 0 {
		non_zero_resize(&self.heads, self.columns * self.rows)
		slice.fill(self.heads[:], EMPTY)
	}
}

@(private, require_results)
grid_is_empty :: proc(self: ^Grid($T)) -> bool {
	return len(self.elements) == 0
}

// Takes ownership of `value`.
@(private)
grid_insert :: proc(self: ^Grid($T), value: T, shape: Shape) {
	shape := shape
	assert(len(self.elements) < int(max(u32)))
	id := u32(len(self.elements))
	bounds := shape_bounds(&shape)
	first, last := grid_cell_range(self, &bounds)
	if first.x <= last.x && first.y <= last.y {
		if len(self.heads) == 0 {
			non_zero_resize(&self.heads, self.columns * self.rows)
			slice.fill(self.heads[:], EMPTY)
		}
		for y in first.y ..= last.y {
			row := y * self.columns
			for &head in self.heads[row + first.x:row + last.x + 1] {
				entry_id, ok := support.try_int_cast(u32, len(self.entries))
				if !ok || entry_id >= EMPTY {
					break
				}
				next := head
				head = entry_id
				append(&self.entries, Cell_Entry{element = id, next = next})
			}
		}
	}
	append(&self.elements, Grid_Element(T){item = value, shape = shape})
}

// Whether `hit` accepts a value whose shape intersects `shape`. It stops
// at the first it accepts, and may be called more than once with a
// value. `data` is `hit`'s last argument.
@(private)
grid_any :: proc(self: ^Grid($T), shape: ^Shape, $hit: proc(value: ^T, data: $D) -> bool, data: D) -> bool {
	Env :: struct {
		grid:  ^Grid(T),
		shape: ^Shape,
		data:  D,
	}
	env := Env{self, shape, data}
	bounds := shape_bounds(shape)
	return grid_find_candidate(self, &bounds, proc(id: u32, env: ^Env) -> bool {
			element := &env.grid.elements[id]
			return shape_intersects(env.shape, &element.shape) && hit(&element.item, env.data)
		}, &env)
}

// `grid_query`'s iterator.
@(private)
Grid_Query_Iter :: struct($T: typeid) {
	grid:  ^Grid(T), // Borrowed: valid until the grid changes.
	shape: ^Shape, // Borrowed: valid until the iteration ends.
	// The shapes in the cells that `shape` touches, each once, in order.
	ids:   []u32, // Borrowed: in the allocator that `grid_query` was given.
	// The next of `ids`.
	index: int,
}

// The values whose shapes intersect `shape`, each once, in the order
// they were inserted, with their shapes:
//
//	it := grid_query(&grid, &shape)
//	for value, other in grid_query_next(&it) {..}
//
// The iterator keeps the shapes it goes through in memory from `allocator`,
// which nothing frees.
@(private, require_results)
grid_query :: proc(self: ^Grid($T), shape: ^Shape, allocator := context.temp_allocator) -> Grid_Query_Iter(T) {
	ids := make([dynamic]u32, allocator)
	bounds := shape_bounds(shape)
	grid_find_candidate(self, &bounds, proc(id: u32, ids: ^[dynamic]u32) -> bool {
			append(ids, id)
			return false
		}, &ids)
	support.sort_unstable(ids[:])
	return {grid = self, shape = shape, ids = slice.unique(ids[:])}
}

// The next value and its shape. Borrowed: valid until the grid changes.
@(private)
grid_query_next :: proc(it: ^Grid_Query_Iter($T)) -> (value: ^T, shape: ^Shape, ok: bool) {
	for it.index < len(it.ids) {
		element := &it.grid.elements[it.ids[it.index]]
		it.index += 1
		if shape_intersects(it.shape, &element.shape) {
			return &element.item, &element.shape, true
		}
	}
	return nil, nil, false
}

// Calls `f` with the index of every shape in a cell that `bounds`
// touches, until it returns true, and returns whether it did. A shape
// in several of those cells comes up for each. `data` is `f`'s last argument.
@(private = "file")
grid_find_candidate :: proc(
	self: ^Grid($T),
	bounds: ^Grid_Aabb,
	$f: proc(id: u32, data: $D) -> bool,
	data: D,
) -> bool {
	if len(self.elements) == 0 ||
	   bounds.max.x < 0.0 ||
	   bounds.max.y < 0.0 ||
	   bounds.min.x >= self.size.x ||
	   bounds.min.y >= self.size.y {
		return false
	}
	if bounds.min.x <= 0.0 && bounds.min.y <= 0.0 && bounds.max.x >= self.size.x && bounds.max.y >= self.size.y {
		// Every cell: each shape once.
		for id in 0 ..< u32(len(self.elements)) {
			if f(id, data) {
				return true
			}
		}
		return false
	}
	if len(self.heads) == 0 {
		return false
	}
	first, last := grid_cell_range(self, bounds)
	if first.x > last.x || first.y > last.y {
		return false
	}
	for y in first.y ..= last.y {
		row := y * self.columns
		for head in self.heads[row + first.x:row + last.x + 1] {
			cur := head
			for cur != EMPTY {
				entry := self.entries[cur]
				if f(entry.element, data) {
					return true
				}
				cur = entry.next
			}
		}
	}
	return false
}

// The column and row of the cells at `bounds`' corners, clamped to
// the grid. Bounds reversed across cells, as negative padding makes,
// give a range whose start cell is past its end, which is empty.
@(private = "file")
grid_cell_range :: proc(self: ^Grid($T), bounds: ^Grid_Aabb) -> (first, last: [2]int) {
	// Casting saturates: a negative or NaN coordinate is in the first
	// cell.
	cell :: proc(self: ^Grid(T), p: [2]f32) -> [2]int {
		scaled := p * self.scale
		return {
			clamp(support.saturating_cast(int, scaled.x), 0, self.columns - 1),
			clamp(support.saturating_cast(int, scaled.y), 0, self.rows - 1),
		}
	}
	return cell(self, bounds.min), cell(self, bounds.max)
}
