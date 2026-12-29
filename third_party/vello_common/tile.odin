package mln_third_party_vello_common

import "base:intrinsics"
import "core:simd"

import "mln:support"

// The size of a tile in pixels.
TILE_WIDTH :: 4
TILE_HEIGHT :: 4

// The most lines that a path is tiled with. The rest are left out.
@(private)
MAX_LINES_PER_PATH :: 1 << 27

// A line that touches a tile. Several lines may touch the same one. As a number,
// tiles are in the order of `y`, `x` and `line_idx`.
@(private)
Tile :: bit_field u64 {
	_:        u32  | 4,
	// Whether the line crosses the tile's top edge, which changes the winding
	// number of what is right of it by one.
	winding:  bool | 1,
	line_idx: u32  | 27,
	// The tile's column and row.
	x:        u16  | 16,
	y:        u16  | 16,
}

// What ends the tiles as they are drawn: no line has a tile at its column.
@(private)
TILE_SENTINEL :: Tile {
	x = max(u16),
	y = max(u16),
}

// A tile whose column and row are at most the last ones that have pixels in a
// `u16`.
@(private = "file")
tile_make_clamped :: proc "contextless" (x, y: u16, line_idx: u32, winding: bool) -> Tile {
	return {
		x = min(x, max(u16) / TILE_WIDTH),
		y = min(y, max(u16) / TILE_HEIGHT),
		line_idx = line_idx,
		winding = winding,
	}
}

@(private)
tile_same_loc :: proc "contextless" (a, b: Tile) -> bool {
	return a.y == b.y && a.x == b.x
}

// Whether `a` is the left neighbor of `b`.
@(private)
tile_is_before :: proc "contextless" (a, b: Tile) -> bool {
	return a.y == b.y && a.x + 1 == b.x
}

// The winding, by rows of tiles, of the lines that are left of the viewport and so
// have no tiles.
@(private)
Culled_Windings :: struct {
	// What the lines cover of each line of pixels in the row.
	partial: [dynamic][TILE_HEIGHT]f32, // Owned.
	// The winding number at the row's top.
	coarse:  [dynamic]i16, // Owned.
	// A bit for each row that has any of the two.
	active:  [dynamic]u32, // Owned.
	// Whether a line was left of the viewport, at least in part.
	culled:  bool,
	height:  u16,
}

@(private = "file")
WORD_BITS :: 32

@(private)
culled_windings_make :: proc(height: u16, allocator := context.allocator) -> Culled_Windings {
	self := Culled_Windings {
		partial = make([dynamic][TILE_HEIGHT]f32, allocator),
		coarse  = make([dynamic]i16, allocator),
		active  = make([dynamic]u32, allocator),
	}
	culled_windings_resize(&self, height)
	return self
}

@(private)
culled_windings_destroy :: proc(self: ^Culled_Windings) {
	delete(self.partial)
	delete(self.coarse)
	delete(self.active)
	self^ = {}
}

@(private = "file")
culled_windings_resize :: proc(self: ^Culled_Windings, height: u16) {
	num_rows := (int(height) + TILE_HEIGHT - 1) / TILE_HEIGHT
	resize(&self.partial, num_rows)
	resize(&self.coarse, num_rows)
	resize(&self.active, (num_rows + WORD_BITS - 1) / WORD_BITS)
	self.height = height
}

// Makes the rows those of a viewport of `height` pixels, without winding.
@(private)
culled_windings_reset :: proc(self: ^Culled_Windings, height: u16) {
	if self.height != height {
		culled_windings_resize(self, height)
	}
	// Without a culled line there is nothing to clear.
	if self.culled {
		intrinsics.mem_zero(raw_data(self.partial), len(self.partial) * size_of([TILE_HEIGHT]f32))
		intrinsics.mem_zero(raw_data(self.coarse), len(self.coarse) * size_of(i16))
		intrinsics.mem_zero(raw_data(self.active), len(self.active) * size_of(u32))
		self.culled = false
	}
}

@(private)
culled_windings_mark_row_active :: proc(self: ^Culled_Windings, row: int) {
	self.active[row / WORD_BITS] |= 1 << uint(row % WORD_BITS)
}

// Marks the rows from `start` up to `end`, which has none if `end` isn't after
// `start`.
@(private)
culled_windings_mark_row_range_active :: proc(self: ^Culled_Windings, start, end: int) {
	if start >= end {
		return
	}
	start_word := start / WORD_BITS
	end_word := (end - 1) / WORD_BITS
	for word in start_word ..= end_word {
		mask := max(u32)
		if word == start_word {
			mask &= max(u32) << uint(start % WORD_BITS)
		}
		if word == end_word {
			mask &= max(u32) >> uint(WORD_BITS - 1 - (end - 1) % WORD_BITS)
		}
		self.active[word] |= mask
	}
}

// The active rows of a range, in order.
@(private)
Active_Rows :: struct {
	active: []u32, // Borrowed: valid until the windings change.
	// The bits of the word `index` that are left.
	word:   u32,
	index:  int,
	end:    int,
}

// The active rows from `start` up to `end`, for `active_rows_next`.
@(private)
culled_windings_active_rows :: proc(self: ^Culled_Windings, start, end: int) -> Active_Rows {
	if start >= end {
		return {}
	}
	index := start / WORD_BITS
	return {
		active = self.active[:],
		word = self.active[index] & (max(u32) << uint(start % WORD_BITS)),
		index = index,
		end = end,
	}
}

// The next row, or `ok = false` after the last.
@(private)
active_rows_next :: proc(it: ^Active_Rows) -> (row: int, ok: bool) {
	for it.word == 0 {
		it.index += 1
		if it.index * WORD_BITS >= it.end {
			return 0, false
		}
		it.word = it.active[it.index]
	}
	row = it.index * WORD_BITS + int(intrinsics.count_trailing_zeros(it.word))
	it.word &= it.word - 1
	return row, row < it.end
}

// The tiles of the viewport that a path's lines touch.
@(private)
Tiles :: struct {
	tiles:    [dynamic]Tile, // Owned.
	width:    u16,
	height:   u16,
	windings: Culled_Windings,
}

// No tiles, for a viewport of this size in pixels.
@(private)
tiles_make :: proc(width, height: u16, allocator := context.allocator) -> Tiles {
	return {
		tiles = make([dynamic]Tile, allocator),
		width = width,
		height = height,
		windings = culled_windings_make(height, allocator),
	}
}

@(private)
tiles_destroy :: proc(self: ^Tiles) {
	delete(self.tiles)
	culled_windings_destroy(&self.windings)
	self^ = {}
}

// Removes the tiles, and sets the viewport's size.
@(private)
tiles_reset :: proc(self: ^Tiles, width, height: u16) {
	culled_windings_reset(&self.windings, height)
	self.width = width
	self.height = height
	clear(&self.tiles)
}

// Sorts the tiles by row, column and line.
@(private)
tiles_sort :: proc(self: ^Tiles) {
	// Drawing needs only the order of rows and columns, but it is faster when it
	// takes the lines in theirs too.
	support.sort_unstable(([^]u64)(raw_data(self.tiles))[:len(self.tiles)])
}

// Resets the tiles to those that `lines` touch in a viewport of this size, line by
// line, and to the winding of the lines on its left. A tile says only which line
// and whether it crosses the top edge: `render` computes the coverage.
@(private)
tiles_make_analytic_aa :: proc(self: ^Tiles, lines: []Line, width, height: u16) {
	tiles_reset(self, width, height)
	if width == 0 || height == 0 {
		return
	}
	tile_columns := (width - 1) / TILE_WIDTH + 1
	tile_rows := (height - 1) / TILE_HEIGHT + 1

	for line, line_idx in lines[:min(len(lines), MAX_LINES_PER_PATH)] {
		tile_line(self, line, u32(line_idx), tile_columns, tile_rows)
	}
}

// A line in units of tiles, on its way through the rows.
@(private = "file")
Tiled_Line :: struct {
	tiles:                     ^Tiles,
	line_idx:                  u32,
	tile_columns:              u16,
	p0:                        [2]f32,
	delta:                     [2]f32,
	x_slope:                   f32,
	left_x, right_x:           f32,
	// What the line adds to the winding number of what is right of it.
	dir:                       i16,
	// Whether the line crosses the top of a row in the row's leftmost tile, or in
	// the rightmost one. Only one of them is true.
	top_at_left, top_at_right: bool,
}

@(private = "file")
tile_line :: proc(self: ^Tiles, line: Line, line_idx: u32, tile_columns, tile_rows: u16) {
	p0 := [2]f32{line.p0.x / TILE_WIDTH, line.p0.y / TILE_HEIGHT}
	p1 := [2]f32{line.p1.x / TILE_WIDTH, line.p1.y / TILE_HEIGHT}
	left_x, right_x := p1.x, p0.x
	if p0.x < p1.x {
		left_x, right_x = p0.x, p1.x
	}
	if left_x > f32(tile_columns) {
		return
	}
	top, bottom := p1, p0
	if p0.y < p1.y {
		top, bottom = p0, p1
	}

	// Coordinates above the viewport are in its first row.
	y_top := min(support.saturating_cast(u16, top.y), tile_rows)
	y_bottom := min(support.saturating_cast(u16, support.ceil(bottom.y)), tile_rows)
	if y_top >= y_bottom {
		// Above the viewport or below it, or horizontal at the edge of two rows.
		return
	}
	dir: i16 = 1 if p0.y >= p1.y else -1
	starts_above := top.y < 0.0
	// The first row that the line comes to from the one above.
	y_middle := y_top if starts_above else y_top + 1

	if right_x < 0.0 {
		tile_line_left_of_viewport(self, top.y, bottom.y, y_top, y_middle, tile_rows, dir)
		return
	}

	top_tile := [2]i32 {
		support.saturating_cast(i32, support.floor(top.x)),
		support.saturating_cast(i32, support.floor(top.y)),
	}
	bottom_tile := [2]i32 {
		support.saturating_cast(i32, support.floor(bottom.x)),
		support.saturating_cast(i32, support.floor(bottom.y)),
	}
	if top_tile == bottom_tile {
		x := min(support.saturating_cast(u16, left_x), tile_columns + 1)
		append(&self.tiles, tile_make_clamped(x, y_top, line_idx, f32(y_top) >= top.y))
		return
	}

	if left_x == right_x {
		x := min(support.saturating_cast(u16, left_x), tile_columns - 1)
		if !starts_above {
			append(&self.tiles, tile_make_clamped(x, y_top, line_idx, f32(y_top) >= top.y))
		}
		for y in y_middle ..< y_bottom {
			append(&self.tiles, tile_make_clamped(x, y, line_idx, true))
		}
		return
	}

	delta := p1 - p0
	l := Tiled_Line {
		tiles        = self,
		line_idx     = line_idx,
		tile_columns = tile_columns,
		p0           = p0,
		delta        = delta,
		x_slope      = delta.x / delta.y,
		left_x       = left_x,
		right_x      = right_x,
		dir          = dir,
		top_at_left  = bottom.x >= top.x,
		top_at_right = !(bottom.x >= top.x),
	}
	crosses_top := f32(y_top) >= top.y

	if !(left_x >= 0.0 && right_x < f32(tile_columns)) {
		if !starts_above {
			tiled_line_push_row(&l, y_top, top.y, support.min_num(f32(y_top) + 1.0, bottom.y), crosses_top)
		}
		for y in y_middle ..< y_bottom {
			tiled_line_push_row(&l, y, f32(y), support.min_num(f32(y) + 1.0, bottom.y), true)
		}
		return
	}

	// The whole line is between the viewport's left and right edges, so none of
	// it is culled.
	if !starts_above {
		row_bottom_y := support.min_num(f32(y_top) + 1.0, bottom.y)
		row_bottom_x := bottom.x if row_bottom_y == bottom.y else tiled_line_x_at(&l, row_bottom_y)
		tiled_line_push_tiles(
			&l,
			y_top,
			support.min_num(top.x, row_bottom_x),
			support.max_num(top.x, row_bottom_x),
			crosses_top,
		)
	}
	if y_middle < y_bottom {
		row_top_x := tiled_line_x_at(&l, f32(y_middle))
		for y in y_middle ..< y_bottom {
			// Adding the slope at each row instead would add up its rounding.
			next_y := f32(y) + 1.0
			row_bottom_x := bottom.x if bottom.y < next_y else tiled_line_x_at(&l, next_y)
			tiled_line_push_tiles(
				&l,
				y,
				support.min_num(row_top_x, row_bottom_x),
				support.max_num(row_top_x, row_bottom_x),
				true,
			)
			row_top_x = row_bottom_x
		}
	}
}

// Adds to the windings those of a line that is left of the viewport. `y_middle` is
// the first row whose top it crosses.
@(private = "file")
tile_line_left_of_viewport :: proc(self: ^Tiles, top_y, bottom_y: f32, y_top, y_middle, tile_rows: u16, dir: i16) {
	starts_above := y_middle == y_top
	if !starts_above {
		at_top_of_tile := top_y <= f32(y_top)
		tiles_add_row_winding(self, y_top, top_y, bottom_y, at_top_of_tile, dir)
	}

	bottom_floor := support.floor(bottom_y)
	y_end := min(support.saturating_cast(u16, bottom_floor), tile_rows)
	for y in y_middle ..< y_end {
		self.windings.coarse[y] += dir
	}
	culled_windings_mark_row_range_active(&self.windings, int(y_middle), int(y_end))

	// The row that the line ends in, unless it is the one that it starts in.
	if bottom_y != bottom_floor && y_end < tile_rows && (starts_above || y_end != y_top) {
		tiles_add_row_winding(self, y_end, top_y, bottom_y, true, dir)
	}
	self.windings.culled = true
}

// Adds to the row `y` the winding of a line left of the viewport that is between
// `top_y` and `bottom_y`. If it crosses the row's top, the winding is in the
// coarse one, and the partial one has the difference from it.
@(private = "file")
tiles_add_row_winding :: proc(self: ^Tiles, y: u16, top_y, bottom_y: f32, crosses_top: bool, dir: i16) {
	culled_windings_mark_row_active(&self.windings, int(y))
	if crosses_top {
		self.windings.coarse[y] += dir
	}
	partial := &self.windings.partial[y]
	coverage := row_coverage(y, top_y, bottom_y)
	coarse := F32x4(f32(dir) if crosses_top else 0.0)
	partial^ = transmute([4]f32)(coverage * F32x4(f32(dir)) + (transmute(F32x4)partial^ - coarse))
}

// How much of each line of pixels of the row `y` is between `top_y` and
// `bottom_y`, which are in units of tiles.
@(private = "file")
row_coverage :: proc "contextless" (y: u16, top_y, bottom_y: f32) -> F32x4 {
	local_top := F32x4((top_y - f32(y)) * TILE_HEIGHT)
	local_bottom := F32x4((bottom_y - f32(y)) * TILE_HEIGHT)
	px_top := F32x4{0, 1, 2, 3}
	px_bottom := F32x4{1, 2, 3, 4}
	return max_or_second(min_or_second(px_bottom, local_bottom) - max_or_second(px_top, local_top), F32x4(0.0))
}

// The larger of `a` and `b` in each lane, or `b` where `a` or `b` is NaN.
@(private)
max_or_second :: #force_inline proc "contextless" (a, b: F32x4) -> F32x4 {
	return simd.select(simd.lanes_gt(a, b), a, b)
}

// The smaller of `a` and `b` in each lane, or `b` where `a` or `b` is NaN.
@(private)
min_or_second :: #force_inline proc "contextless" (a, b: F32x4) -> F32x4 {
	return simd.select(simd.lanes_lt(a, b), a, b)
}

// The line's x where it is at `y`.
@(private = "file")
tiled_line_x_at :: proc "contextless" (self: ^Tiled_Line, y: f32) -> f32 {
	return self.p0.x + (y - self.p0.y) * self.x_slope
}

// Adds the tiles that the line touches in the row `y`, where it is between
// `top_y` and `bottom_y`, and its winding where it is left of the viewport.
@(private = "file")
tiled_line_push_row :: proc(self: ^Tiled_Line, y: u16, top_y, bottom_y: f32, crosses_top: bool) {
	top_x := tiled_line_x_at(self, top_y)
	bottom_x := tiled_line_x_at(self, bottom_y)
	row_left_x := support.max_num(support.min_num(top_x, bottom_x), self.left_x)
	row_right_x := support.min_num(support.max_num(top_x, bottom_x), self.right_x)

	if row_left_x < 0.0 {
		windings := &self.tiles.windings
		windings.culled = true
		if row_right_x < 0.0 {
			tiles_add_row_winding(self.tiles, y, top_y, bottom_y, crosses_top, self.dir)
			return
		}
		// The line comes into the viewport in this row. If it crosses the row's
		// top, the first tile says so.
		y_slope := self.delta.y / self.delta.x
		y_intersect := top_y - top_x * y_slope
		outside_top_y, outside_bottom_y := top_y, bottom_y
		if top_x < 0.0 {
			outside_bottom_y = support.min_num(bottom_y, y_intersect)
		} else {
			outside_top_y = support.max_num(top_y, y_intersect)
		}
		if outside_top_y < outside_bottom_y {
			tiles_add_row_winding(self.tiles, y, outside_top_y, outside_bottom_y, false, self.dir)
		}
	}
	tiled_line_push_tiles(self, y, row_left_x, row_right_x, crosses_top)
}

// Adds the tiles of the row `y` from `left_x` to `right_x`. If the line crosses
// the row's top, it does so in the first or the last one.
@(private = "file")
tiled_line_push_tiles :: proc(self: ^Tiled_Line, y: u16, left_x, right_x: f32, crosses_top: bool) {
	x_start := support.saturating_cast(u16, left_x)
	x_end := min(support.saturating_cast(u16, right_x), self.tile_columns - 1)
	if x_start > x_end {
		return
	}
	tiles := &self.tiles.tiles
	line_idx := self.line_idx
	if x_start == x_end {
		append(tiles, Tile{x = x_start, y = y, line_idx = line_idx, winding = crosses_top})
		return
	}
	append(tiles, Tile{x = x_start, y = y, line_idx = line_idx, winding = crosses_top && self.top_at_left})
	for x in x_start + 1 ..< x_end {
		append(tiles, Tile{x = x, y = y, line_idx = line_idx})
	}
	append(tiles, Tile{x = x_end, y = y, line_idx = line_idx, winding = crosses_top && self.top_at_right})
}
