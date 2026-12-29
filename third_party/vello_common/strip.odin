package mln_third_party_vello_common

import "core:simd"

import "mln:support"

// A run of tiles in one row that has its coverage in the alphas: 16 for each tile,
// column by column. The next strip's `alpha_idx` ends it.
Strip :: bit_field u64 {
	// The left edge and the top, in pixels.
	x:         u16  | 16,
	y:         u16  | 16,
	// Where the strip's alphas begin.
	alpha_idx: u32  | 31,
	// Whether the gap between this strip and the one before it in the row is
	// inside the path.
	fill_gap:  bool | 1,
}

// The strip that ends the sequence, with the largest `x`. It says where the
// alphas of the last strip end.
@(private = "file")
strip_make_sentinel :: proc "contextless" (y: u16, alpha_idx: u32) -> Strip {
	return {x = max(u16), y = y, alpha_idx = alpha_idx}
}

// Tiles from the column `tile_x0` up to `tile_x1` in the row `tile_y`.
Strip_Fill_Segment :: struct {
	tile_x0:   u16,
	tile_x1:   u16,
	tile_y:    u16,
	// Where the segment's alphas begin, 16 for each tile and column by column. Nil
	// for tiles that are covered in full.
	alpha_idx: Maybe(u32),
}

// The segments of a sequence of strips, for `strip_fill_segments_next`.
Strip_Fill_Segments :: struct {
	strips:      []Strip, // Borrowed: valid until the storage changes.
	tile_bounds: Rect_U16,
	index:       int,
	// The gap after the strip of the last segment, if it has tiles.
	gap:         Maybe(Strip_Fill_Segment),
}

// The segments of `strips` inside `tile_bounds`, which are in tiles.
strip_fill_segments :: proc "contextless" (strips: []Strip, tile_bounds: Rect_U16) -> Strip_Fill_Segments {
	return {strips = {} if rect_u16_is_empty(tile_bounds) else strips, tile_bounds = tile_bounds}
}

// The next segment, by row and column, or `ok = false` after the last.
strip_fill_segments_next :: proc(it: ^Strip_Fill_Segments) -> (segment: Strip_Fill_Segment, ok: bool) {
	if gap, has_gap := it.gap.?; has_gap {
		it.gap = nil
		return gap, true
	}
	// Each strip but the sentinel, which is the last.
	for it.index + 1 < len(it.strips) {
		strip, next := it.strips[it.index], it.strips[it.index + 1]
		it.index += 1
		tile_y := strip.y / TILE_HEIGHT
		if tile_y < it.tile_bounds.y0 {
			continue
		}
		if tile_y >= it.tile_bounds.y1 {
			it.index = len(it.strips)
			break
		}

		strip_x0 := strip.x / TILE_WIDTH
		tiles := (max(next.alpha_idx, strip.alpha_idx) - strip.alpha_idx) / TILE_ALPHAS
		strip_x1 := u16(min(u32(strip_x0) + tiles, u32(max(u16))))

		if next.fill_gap && next.y == strip.y {
			x0 := max(strip_x1, it.tile_bounds.x0)
			x1 := min(next.x / TILE_WIDTH, it.tile_bounds.x1)
			if x0 < x1 {
				it.gap = Strip_Fill_Segment {
					tile_x0 = x0,
					tile_x1 = x1,
					tile_y  = tile_y,
				}
			}
		}

		x0 := max(strip_x0, it.tile_bounds.x0)
		x1 := min(strip_x1, it.tile_bounds.x1)
		if x0 < x1 {
			// The bounds may have cut tiles off the strip.
			alpha_idx := strip.alpha_idx + u32(x0 - strip_x0) * TILE_ALPHAS
			return {tile_x0 = x0, tile_x1 = x1, tile_y = tile_y, alpha_idx = alpha_idx}, true
		}
		if gap, has_gap := it.gap.?; has_gap {
			it.gap = nil
			return gap, true
		}
	}
	return {}, false
}

// The alphas of a tile.
@(private)
TILE_ALPHAS :: TILE_WIDTH * TILE_HEIGHT

// The coverage of a tile's pixels: a vector for each column.
@(private = "file")
Tile_Winding :: [TILE_WIDTH]F32x4

@(private = "file")
is_inside :: proc "contextless" (fill_rule: Fill, winding: i32) -> bool {
	return winding != 0 if fill_rule == .Non_Zero else winding % 2 != 0
}

// Appends the strips of `tiles`, which are sorted, and their alphas. The tiles are
// those of `lines`.
@(private)
render :: proc(
	level: Level,
	tiles: ^Tiles,
	strips: ^[dynamic]Strip,
	alphas: ^[dynamic]u8,
	fill_rule: Fill,
	lines: []Line,
) {
	when HAS_FUSED && HAS_SEPARATE {
		if level == .Fused {
			render_fused(tiles, strips, alphas, fill_rule, lines)
		} else {
			render_separate(tiles, strips, alphas, fill_rule, lines)
		}
	} else when HAS_FUSED {
		render_fused(tiles, strips, alphas, fill_rule, lines)
	} else {
		render_separate(tiles, strips, alphas, fill_rule, lines)
	}
}

when HAS_FUSED {
	@(private = "file", enable_target_feature = FUSED_FEATURES)
	render_fused :: proc(
		tiles: ^Tiles,
		strips: ^[dynamic]Strip,
		alphas: ^[dynamic]u8,
		fill_rule: Fill,
		lines: []Line,
	) {
		render_at(.Fused, tiles, strips, alphas, fill_rule, lines)
	}
}

when HAS_SEPARATE {
	@(private = "file")
	render_separate :: proc(
		tiles: ^Tiles,
		strips: ^[dynamic]Strip,
		alphas: ^[dynamic]u8,
		fill_rule: Fill,
		lines: []Line,
	) {
		render_at(.Separate, tiles, strips, alphas, fill_rule, lines)
	}
}

// What `render_at` appends to, and what the rows are filled by.
@(private = "file")
Strip_Writer :: struct {
	strips:         ^[dynamic]Strip,
	alphas:         ^[dynamic]u8,
	windings:       ^Culled_Windings,
	fill_rule:      Fill,
	viewport_width: u16, // A whole number of tiles, if a `u16` can hold it.
}

// Appends a strip of one full tile at the start of the row `y`.
@(private = "file")
strip_writer_full_tile :: proc(self: ^Strip_Writer, y: u16) {
	append(self.strips, Strip{x = 0, y = y * TILE_HEIGHT, alpha_idx = u32(len(self.alphas))})
	full: [TILE_ALPHAS]u8 = 255
	append(self.alphas, ..full[:])
}

// Fills the rows from `start` up to `end` that have no tiles, but winding from
// lines on the viewport's left that puts them inside the path.
@(private = "file")
strip_writer_culled_rows :: proc(self: ^Strip_Writer, start, end: int) {
	rows := culled_windings_active_rows(self.windings, start, end)
	for row in active_rows_next(&rows) {
		if is_inside(self.fill_rule, i32(self.windings.coarse[row])) {
			y := u16(row)
			strip_writer_full_tile(self, y)
			append(
				self.strips,
				Strip {
					x = self.viewport_width,
					y = y * TILE_HEIGHT,
					alpha_idx = u32(len(self.alphas)),
					fill_gap = true,
				},
			)
		}
	}
}

// Begins the row of the first tile `tile` with the winding of the lines on the
// viewport's left: the winding number at the row's top, and that at the tile's
// left edge. If the row begins inside the path and `tile` isn't at its start,
// appends a full tile there, whose gap to `tile` is filled.
@(private = "file")
strip_writer_begin_row :: #force_inline proc(
	self: ^Strip_Writer,
	tile: Tile,
) -> (
	winding_delta: i32,
	accumulated: F32x4,
) {
	winding_delta = i32(self.windings.coarse[tile.y])
	accumulated = F32x4(f32(winding_delta))
	if tile.x == 0 {
		accumulated += transmute(F32x4)self.windings.partial[tile.y]
	} else if is_inside(self.fill_rule, winding_delta) {
		strip_writer_full_tile(self, tile.y)
	}
	return
}

// Appends the alphas of a tile with the windings `winding` of its pixels.
@(private = "file")
strip_writer_tile :: #force_inline proc($L: Level, self: ^Strip_Writer, winding: Tile_Winding) {
	HALF :: F32x4(0.5)
	FULL :: F32x4(255.0)

	values: [TILE_WIDTH]#simd[4]u32
	if self.fill_rule == .Non_Zero {
		for area, x in winding {
			// The winding may be larger than 1.
			value := min_or_second(mul_add(L, simd.abs(area), FULL, HALF), FULL)
			values[x] = (#simd[4]u32)(value)
		}
	} else {
		for area, x in winding {
			// The distance from the nearest even number.
			im1 := simd.floor(mul_add(L, area, HALF, HALF))
			coverage := simd.abs(mul_add(L, F32x4(-2.0), im1, area))
			value := min_or_second(mul_add(L, FULL, coverage, HALF), FULL)
			values[x] = (#simd[4]u32)(value)
		}
	}
	bytes := (#simd[16]u8)(transmute(#simd[16]u32)values)
	bytes_array := transmute([TILE_ALPHAS]u8)bytes
	append(self.alphas, ..bytes_array[:])
}

@(private = "file")
render_at :: #force_inline proc(
	$L: Level,
	tiles: ^Tiles,
	strips: ^[dynamic]Strip,
	alphas: ^[dynamic]u8,
	fill_rule: Fill,
	lines: []Line,
) {
	windings := &tiles.windings
	has_culled_tiles := windings.culled
	// Without tiles there may still be winding from the viewport's left.
	if len(tiles.tiles) == 0 && !has_culled_tiles {
		return
	}
	out := Strip_Writer {
		strips         = strips,
		alphas         = alphas,
		windings       = windings,
		fill_rule      = fill_rule,
		viewport_width = u16(min((u32(tiles.width) + TILE_WIDTH - 1) / TILE_WIDTH * TILE_WIDTH, u32(max(u16)))),
	}
	first_strip := len(strips)
	defer if len(strips) > first_strip {
		last_y := strips[len(strips) - 1].y
		append(strips, strip_make_sentinel(last_y, u32(len(alphas))))
	}
	if len(tiles.tiles) == 0 {
		strip_writer_culled_rows(&out, 0, len(windings.coarse))
		return
	}

	// The winding number at the left edge of the tile, at its top.
	winding_delta: i32
	// The winding at the right edge of the tile's pixels so far. The next tile
	// begins with it.
	accumulated: F32x4
	// The winding of the tile's pixels.
	location: Tile_Winding

	prev_tile := tiles.tiles[0]
	if has_culled_tiles {
		strip_writer_culled_rows(&out, 0, int(prev_tile.y))
		winding_delta, accumulated = strip_writer_begin_row(&out, prev_tile)
		location = accumulated
	}
	// The strip that is being built.
	strip := Strip {
		x         = prev_tile.x * TILE_WIDTH,
		y         = prev_tile.y * TILE_HEIGHT,
		alpha_idx = u32(len(alphas)),
		fill_gap  = is_inside(fill_rule, winding_delta) && prev_tile.x != 0,
	}

	for i in 0 ..= len(tiles.tiles) {
		is_sentinel := i == len(tiles.tiles)
		tile := TILE_SENTINEL if is_sentinel else tiles.tiles[i]

		if !tile_same_loc(prev_tile, tile) {
			strip_writer_tile(L, &out, location)
			location = accumulated

			if !tile_is_before(prev_tile, tile) {
				append(strips, strip)
				if prev_tile.y == tile.y {
					// This changes nothing but the rounding that has added up.
					accumulated = F32x4(f32(winding_delta))
				} else {
					if winding_delta != 0 {
						// The row is filled up to its end.
						append(
							strips,
							Strip {
								x = out.viewport_width,
								y = prev_tile.y * TILE_HEIGHT,
								alpha_idx = u32(len(alphas)),
								fill_gap = is_inside(fill_rule, winding_delta),
							},
						)
					}
					if has_culled_tiles && !is_sentinel {
						strip_writer_culled_rows(&out, int(prev_tile.y) + 1, int(tile.y))
						winding_delta, accumulated = strip_writer_begin_row(&out, tile)
					} else {
						winding_delta, accumulated = 0, F32x4(0.0)
					}
					location = accumulated
				}
				if is_sentinel {
					break
				}
				strip = Strip {
					x         = tile.x * TILE_WIDTH,
					y         = tile.y * TILE_HEIGHT,
					alpha_idx = u32(len(alphas)),
					fill_gap  = is_inside(fill_rule, winding_delta) && tile.x != 0,
				}
			}
		}
		prev_tile = tile
		add_line_to_tile(L, lines[tile.line_idx], tile, &winding_delta, &location, &accumulated)
	}

	if has_culled_tiles {
		strip_writer_culled_rows(&out, int(prev_tile.y) + 1, len(windings.coarse))
	}
}

// Adds what `line` covers of the pixels of `tile` to their windings.
//
// Think of a ray from left to right through each point of a pixel. Where it
// crosses a line that goes up, the winding number grows by one, and where it
// crosses one that goes down, it shrinks by one. The pixel's coverage is the mean
// of the winding number in it. So the line's height in a pixel is what it adds to
// the pixels on the right, and in the pixel itself it adds the area of the
// trapezoid, or triangle, between it and the pixel's right edge:
//
//      __________________
//      |                |
//      |         *------|
//      |        *       |
//      |       *        |
//      |      *         |
//      |     *          |
//      |    *           |
//      |___*____________|
//         *
//        *
@(private = "file")
add_line_to_tile :: #force_inline proc(
	$L: Level,
	line: Line,
	tile: Tile,
	winding_delta: ^i32,
	location: ^Tile_Winding,
	accumulated: ^F32x4,
) {
	tile_left_top := [2]f32{f32(tile.x) * TILE_WIDTH, f32(tile.y) * TILE_HEIGHT}
	p0 := line.p0 - tile_left_top
	p1 := line.p1 - tile_left_top
	if p0.y == p1.y {
		return
	}
	sign := F32x4(support.signum(p0.y - p1.y))
	top, bottom := p1, p0
	if p0.y < p1.y {
		top, bottom = p0, p1
	}
	if tile.winding {
		winding_delta^ += 1 if p0.y > p1.y else -1
	}

	// Infinite for a vertical line. As the line isn't horizontal, `x_slope` is
	// finite.
	y_slope := (bottom.y - top.y) / (bottom.x - top.x)
	x_slope := F32x4(1.0 / y_slope)
	top_y := F32x4(top.y)
	// The line's x where y is 0, so that `y * x_slope` and it are the line's x
	// at y.
	base_x := mul_add(L, top_y, -x_slope, F32x4(top.x))

	px_top_y := F32x4{0, 1, 2, 3}
	px_bottom_y := F32x4{1, 2, 3, 4}
	y_min := max_or_second(top_y, px_top_y)
	y_max := min_or_second(F32x4(bottom.y), px_bottom_y)

	acc: F32x4
	for x in 0 ..< TILE_WIDTH {
		px_left_x := f32(x)
		px_right_x := f32(x + 1)

		// The line's y where it crosses the pixel's left and right edges, clamped
		// to the part of the line in the pixel's row. For a vertical line it is
		// infinite, and the clamp takes it to the end that is right for an edge
		// on that side of the line. If the line is on the edge itself it is NaN,
		// and the clamp must take `y_min`: then the line belongs to the pixel
		// whose left edge it is on.
		left_y := mul_add(L, F32x4(px_left_x - top.x), F32x4(y_slope), top_y)
		left_y = min_or_second(max_or_second(left_y, y_min), y_max)
		right_y := mul_add(L, F32x4(px_right_x - top.x), F32x4(y_slope), top_y)
		right_y = min_or_second(max_or_second(right_y, y_min), y_max)

		// The ends of the line in the pixel, and the height between them.
		left_x := mul_add(L, left_y, x_slope, base_x)
		right_x := mul_add(L, right_y, x_slope, base_x)
		h := simd.abs(right_y - left_y)

		// The trapezoid is 0.5 * h * (2 * px_right_x - right_x - left_x).
		area := h * mul_add(L, right_x + left_x, F32x4(-0.5), F32x4(px_right_x))
		location[x] += mul_add(L, area, sign, acc)
		acc = mul_add(L, h, sign, acc)
	}
	accumulated^ += acc
}
