package mln_engine

import "core:c/libc"
import "core:slice"
import mln_style "mln:style"
import "mln:support"

// Maps a finite interval `[min, max]` clipped to `[valid_min, valid_max]`
// onto inclusive tile indices at a level with `max_tile` tiles per axis.
// Not ok when the interval lies outside the valid band (or, for
// half-open area cover, only touches its boundary from outside for a
// non-degenerate interval).
@(private = "file")
axis_tile_range :: proc(
	min_: f64,
	max_: f64,
	valid_min: f64,
	valid_max: f64,
	max_tile: f64,
	inclusive: bool,
) -> (
	first: u32,
	last: u32,
	ok: bool,
) {
	if !support.is_finite(min_) || !support.is_finite(max_) || min_ > max_ || max_ < valid_min || min_ > valid_max {
		return 0, 0, false
	}
	if !inclusive && min_ < max_ && (max_ <= valid_min || min_ >= valid_max) {
		return 0, 0, false
	}
	valid_first := mln_style.clamp_f64(support.floor(valid_min * max_tile), 0.0, max_tile - 1.0)
	valid_last := mln_style.clamp_f64(support.ceil(valid_max * max_tile) - 1.0, valid_first, max_tile - 1.0)
	c_min := support.max_num(min_, valid_min)
	c_max := support.min_num(max_, valid_max)
	first_ := mln_style.clamp_f64(support.floor(c_min * max_tile), valid_first, valid_last)
	// Half-open area cover stops at the last tile before `c_max` (never before
	// `first_`, which `tile_range_spans_at_zoom` would take for a range across
	// the seam); inclusive cover also includes the tile starting on `c_max`.
	last_raw := support.floor(c_max * max_tile) if inclusive else support.ceil(c_max * max_tile) - 1.0
	last_ := mln_style.clamp_f64(last_raw, first_, valid_last)
	return support.saturating_cast(u32, first_), support.saturating_cast(u32, last_), true
}

@(private = "file")
Zoom_Spans :: struct {
	cols: [2]Maybe(support.Range_Inclusive(u32)),
	rows: support.Range_Inclusive(u32),
}

@(private = "file")
Tile_Range_Bounds :: struct {
	range:      mln_style.Range([2]u32),
	zoom_range: mln_style.Range(u8),
}

// The canonical tiles that a box covers over a span of zooms. The zero value
// is an empty range.
Tile_Range :: struct {
	bounds: Maybe(Tile_Range_Bounds),
}

// The canonical tiles from `min_zoom` to `max_zoom` that `world_box`
// covers part of in `world`, clipped to `world_mapping_valid_world_box(world)`
// and wrapping horizontal coordinates modulo `1.0` when
// `world_mapping_wraps(world)` is true. A tile that a non-degenerate box only
// touches at its east or south edge is excluded; a box as thin as a line
// covers the tiles it lies in, east and south of a tile edge it lies on.
@(require_results)
tile_range_from_world_box_for :: proc(
	world: ^mln_style.World_Mapping,
	world_box: ^mln_style.World_Box,
	min_zoom: u8,
	max_zoom: u8,
) -> Tile_Range {
	return tile_range_from_world_box_in(
		world_box,
		mln_style.world_mapping_valid_world_box(world),
		mln_style.world_mapping_wraps(world),
		false,
		min_zoom,
		max_zoom,
	)
}

// Like `tile_range_from_world_box_for`, but also includes tiles whose west or
// north edge touches the box's east or south boundary (for closed-region
// operations such as tile invalidation).
@(require_results)
tile_range_from_world_box_inclusive_for :: proc(
	world: ^mln_style.World_Mapping,
	world_box: ^mln_style.World_Box,
	min_zoom: u8,
	max_zoom: u8,
) -> Tile_Range {
	return tile_range_from_world_box_in(
		world_box,
		mln_style.world_mapping_valid_world_box(world),
		mln_style.world_mapping_wraps(world),
		true,
		min_zoom,
		max_zoom,
	)
}

// The unwrapped tiles at `zoom` covered by `world_box` in `world`,
// clipped to `world_mapping_valid_world_box(world)`. When
// `world_mapping_wraps(world)` is true, horizontal columns preserve their
// world-copy offset (`Unwrapped_Tile_ID.wrap`) across world copies and are
// returned nearest the box's center first; returns empty if any world copy
// falls outside `i16` range. For non-wrapping worlds, tiles are returned row
// by row at wrap `0`. Returns memory from `allocator`.
@(require_results)
tile_range_unwrapped_for_world_box :: proc(
	world: ^mln_style.World_Mapping,
	world_box: ^mln_style.World_Box,
	zoom: u8,
	allocator := context.allocator,
) -> [dynamic]Unwrapped_Tile_ID {
	ids := make([dynamic]Unwrapped_Tile_ID, allocator)
	range := tile_range_from_world_box_for(world, world_box, zoom, zoom)
	spans, ok := tile_range_spans_at_zoom(&range, zoom)
	if !ok {
		return ids
	}
	// A row or column can be `max(u32)`: the loops count in u64.
	first_row, last_row := u64(spans.rows.start), u64(spans.rows.end)
	if !mln_style.world_mapping_wraps(world) {
		for y in first_row ..= last_row {
			for col in spans.cols {
				xs := col.? or_continue
				for x in u64(xs.start) ..= u64(xs.end) {
					append(&ids, Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(zoom, u32(x), u32(y))})
				}
			}
		}
		return ids
	}
	scale := support.powi(f64(2.0), i32(zoom))
	first_col := support.floor(world_box.min.x * scale)
	last_col := first_col
	if world_box.min.x < world_box.max.x {
		last_col = support.max_num(support.ceil(world_box.max.x * scale) - 1.0, first_col)
	}
	first_wrap := support.floor(first_col / scale)
	last_wrap := support.floor(last_col / scale)
	if !support.is_finite(first_col) ||
	   !support.is_finite(last_col) ||
	   first_wrap < f64(min(i16)) ||
	   last_wrap > f64(max(i16)) {
		return ids
	}
	first_x, last_x := support.saturating_cast(i64, first_col), support.saturating_cast(i64, last_col)
	for y in first_row ..= last_row {
		for x in first_x ..= last_x {
			append(&ids, unwrapped_tile_id_make(zoom, x, i64(y)))
		}
	}
	Captures :: struct {
		scale, cx, cy: f64,
	}
	captures := Captures {
		scale = scale,
		cx    = support.midpoint(world_box.min.x, world_box.max.x) * scale,
		cy    = support.midpoint(world_box.min.y, world_box.max.y) * scale,
	}
	slice.sort_by_cmp_with_data(ids[:], proc(a, b: Unwrapped_Tile_ID, env: rawptr) -> slice.Ordering {
			dist :: proc(t: Unwrapped_Tile_ID, captured: ^Captures) -> f64 {
				dx := f64(t.wrap) * captured.scale + f64(t.canonical.x) + 0.5 - captured.cx
				dy := f64(t.canonical.y) + 0.5 - captured.cy
				return dx * dx + dy * dy
			}
			captured := (^Captures)(env)
			return support.total_cmp(dist(a, captured), dist(b, captured))
		}, &captures)
	return ids
}

@(private = "file")
tile_range_from_world_box_in :: proc(
	world_box: ^mln_style.World_Box,
	valid_box: mln_style.World_Box,
	wraps: bool,
	inclusive: bool,
	min_zoom: u8,
	max_zoom: u8,
) -> Tile_Range {
	min_zoom, max_zoom := min_zoom, max_zoom
	if min_zoom > max_zoom {
		min_zoom, max_zoom = max_zoom, min_zoom
	}
	min_, max_ := world_box.min, world_box.max
	if !(support.is_finite(min_.x) && support.is_finite(max_.x) && min_.x <= max_.x) {
		return {}
	}
	max_tile := libc.exp2(f64(max_zoom))
	min_y, max_y, y_ok := axis_tile_range(min_.y, max_.y, valid_box.min.y, valid_box.max.y, max_tile, inclusive)
	if !y_ok {
		return {}
	}
	min_x, max_x: u32
	if wraps {
		width := max_.x - min_.x
		if width >= 1.0 {
			min_x, max_x = 0, support.saturating_cast(u32, max_tile - 1.0)
		} else {
			w_min := support.rem_euclid(min_.x, 1.0)
			w_max := w_min + width
			first_col := mln_style.clamp_f64(support.floor(w_min * max_tile), 0.0, max_tile - 1.0)
			last_col: f64
			if inclusive {
				raw := support.floor(w_max * max_tile)
				last_col = support.max_num(support.min_num(raw, max_tile - 1.0) if w_max <= 1.0 else raw, first_col)
			} else {
				last_col = support.max_num(support.ceil(w_max * max_tile) - 1.0, first_col)
			}
			if last_col - first_col + 1.0 >= max_tile {
				min_x, max_x = 0, support.saturating_cast(u32, max_tile - 1.0)
			} else {
				end_col := last_col if last_col < max_tile else last_col - max_tile
				min_x, max_x = support.saturating_cast(u32, first_col), support.saturating_cast(u32, end_col)
			}
		}
	} else {
		x_ok: bool
		min_x, max_x, x_ok = axis_tile_range(min_.x, max_.x, valid_box.min.x, valid_box.max.x, max_tile, inclusive)
		if !x_ok {
			return {}
		}
	}
	return {
		Tile_Range_Bounds {
			range = {min = {min_x, min_y}, max = {max_x, max_y}},
			zoom_range = {min = min_zoom, max = max_zoom},
		},
	}
}

// Whether this range contains no tiles.
@(require_results)
tile_range_is_empty :: proc(self: ^Tile_Range) -> bool {
	return self.bounds == nil
}

// Resolves this range at zoom `z` into its column and row spans; not ok where
// it has no tiles at `z`.
@(private = "file")
tile_range_spans_at_zoom :: proc(self: ^Tile_Range, z: u8) -> (spans: Zoom_Spans, ok: bool) {
	bounds := self.bounds.? or_return
	range, zoom_range := bounds.range, bounds.zoom_range
	if z < zoom_range.min || z > zoom_range.max {
		return {}, false
	}
	if z == 0 {
		return {cols = {support.Range_Inclusive(u32){0, 0}, nil}, rows = {0, 0}}, true
	}
	shift :: proc(v: u32, dz: u32) -> u32 {
		return 0 if dz >= 32 else v >> dz
	}
	dz := u32(zoom_range.max - z)
	x0, x1 := shift(range.min.x, dz), shift(range.max.x, dz)
	y0, y1 := shift(range.min.y, dz), shift(range.max.y, dz)
	cols: [2]Maybe(support.Range_Inclusive(u32))
	if range.min.x > range.max.x {
		max_col := u32((u64(1) << min(z, 32)) - 1)
		if x0 <= x1 {
			cols[0] = support.Range_Inclusive(u32){0, max_col}
		} else {
			cols[0] = support.Range_Inclusive(u32){x0, max_col}
			cols[1] = support.Range_Inclusive(u32){0, x1}
		}
	} else {
		cols[0] = support.Range_Inclusive(u32){x0, x1}
	}
	return {cols = cols, rows = {y0, y1}}, true
}

// Walks the canonical tiles of a range at one zoom, column by column, with
// `tile_range_iter_next`.
Tile_Range_Iter :: struct {
	z:     u8,
	spans: Zoom_Spans,
	// The next tile: its span of columns, and its place from the start of that
	// span and of the rows, in u64 as a row or column can be `max(u32)`.
	col:   int,
	x, y:  u64,
}

// The tiles of this range at `z`: none when `z` is outside the range's zoom
// span.
@(require_results)
tile_range_iter_at_zoom :: proc(self: ^Tile_Range, z: u8) -> Tile_Range_Iter {
	spans, _ := tile_range_spans_at_zoom(self, z)
	return {z = z, spans = spans}
}

// The ids are literals, as `mln_style.canonical_tile_id_make` asserts that a
// zoom is at most 32: an offline region of a source whose `maxzoom` is past
// that gets here with that zoom.
tile_range_iter_next :: proc(it: ^Tile_Range_Iter) -> (id: mln_style.Canonical_Tile_ID, ok: bool) {
	for it.col < len(it.spans.cols) {
		xs, has_columns := it.spans.cols[it.col].?
		x, y := u64(xs.start) + it.x, u64(it.spans.rows.start) + it.y
		switch {
		case !has_columns || x > u64(xs.end):
			it.col, it.x = it.col + 1, 0
		case y > u64(it.spans.rows.end):
			it.x, it.y = it.x + 1, 0
		case:
			it.y += 1
			return {z = it.z, x = u32(x), y = u32(y)}, true
		}
	}
	return
}

// The number of canonical tiles in this range at `z`, saturating at
// `max(u64)`.
@(require_results)
tile_range_count_at_zoom :: proc(self: ^Tile_Range, z: u8) -> u64 {
	spans, ok := tile_range_spans_at_zoom(self, z)
	if !ok {
		return 0
	}
	span_len :: proc(r: support.Range_Inclusive(u32)) -> u64 {
		return u64(r.end) - u64(r.start) + 1
	}
	col_count := u64(0)
	for col in spans.cols {
		xs := col.? or_continue
		col_count += span_len(xs)
	}
	return support.saturating_mul(col_count, span_len(spans.rows))
}

@(require_results)
tile_range_contains :: proc(self: ^Tile_Range, tile_id: mln_style.Canonical_Tile_ID) -> bool {
	spans := tile_range_spans_at_zoom(self, tile_id.z) or_return
	if !support.range_inclusive_contains(spans.rows, tile_id.y) {
		return false
	}
	for col in spans.cols {
		xs := col.? or_continue
		if support.range_inclusive_contains(xs, tile_id.x) {
			return true
		}
	}
	return false
}
