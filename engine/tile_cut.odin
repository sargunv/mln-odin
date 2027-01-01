package mln_engine

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// Tiles deeper than their tileset's last zoom, cut from its tiles there.
//
// The tiles cut from one tile share its data as an `Ancestor`, which
// decodes each layer they read once into a few lists for all of its features, and
// keeps where each feature lies, so that a cut tile clips only the features that
// reach it (`Cut_Data`).

// How far a cut tile's geometry reaches past its edges, in its units, for
// a source layer of `extent` units across: 128 of these, and no less than 16
// pixels of a 512-pixel tile, so that the ends that clipping
// makes of lines stay off screen.
@(private, require_results)
buffer :: proc(extent: u32) -> i64 {
	extent := i64(max(extent, 1))
	units := max((extent + 16) / 32, 128)
	return units * i64(mln_style.EXTENT) / extent
}

// How many tiles across a polygon has to be for a tile that holds a part of
// it not to hold the whole of it too
// (`mln_style.geometry_tile_feature_whole_polygons`). The whole of a smaller
// polygon that reaches into a tile's buffer, which is at most a tile wide, fits
// the tile's coordinates.
WHOLE_POLYGON_TILES :: u8(2)

// The part of a list that is the item `index`'s, where `ends` holds the end of
// each item's: none past the last item.
@(private = "file", require_results)
end_range :: #force_inline proc(ends: []u32, index: int) -> support.Range(int) {
	if index < 0 || index >= len(ends) {
		return {}
	}
	return {int(ends[index - 1]) if index > 0 else 0, int(ends[index])}
}

// The geometry of a layer's features, in a list each for the points, the rings
// and the heights of all.
@(private)
Geometry_Pool :: struct {
	points:       [dynamic][2]i16, // Owned.
	// Where each ring ends in `points`, and each feature in `ring_ends`.
	ring_ends:    [dynamic]u32, // Owned.
	feature_ends: [dynamic]u32, // Owned.
	// A height for each point, where the layer's features have heights.
	heights:      [dynamic]f32, // Owned.
	height_mode:  Maybe(mln_style.Height_Mode),
}

// An empty pool whose lists grow in memory from `allocator`, with room for
// `features` of a ring. Free it with `geometry_pool_destroy`.
@(private = "file", require_results)
geometry_pool_make :: proc(features: int, allocator: runtime.Allocator) -> Geometry_Pool {
	return {
		points = make([dynamic][2]i16, allocator),
		ring_ends = make([dynamic]u32, 0, features, allocator),
		feature_ends = make([dynamic]u32, 0, features, allocator),
		heights = make([dynamic]f32, allocator),
	}
}

// Frees the lists.
@(private = "file")
geometry_pool_destroy :: proc(self: ^Geometry_Pool) {
	delete(self.points)
	delete(self.ring_ends)
	delete(self.feature_ends)
	delete(self.heights)
	self^ = {}
}

// Fails for more points or rings than a `u32` counts. The error lives in temp
// memory.
@(private = "file", require_results)
geometry_pool_check :: proc(self: ^Geometry_Pool) -> Tile_Error {
	if u64(len(self.points)) > u64(max(u32)) || u64(len(self.ring_ends)) > u64(max(u32)) {
		return tile_error_geometry("geometry pool exceeds u32 index limit")
	}
	return nil
}

// A copy of exactly the pool's size. Returns memory from `allocator`; free it with
// `geometry_pool_destroy`.
@(private = "file", require_results)
geometry_pool_clone :: proc(self: ^Geometry_Pool, allocator: runtime.Allocator) -> Geometry_Pool {
	return {
		points = slice.clone_to_dynamic(self.points[:], allocator),
		ring_ends = slice.clone_to_dynamic(self.ring_ends[:], allocator),
		feature_ends = slice.clone_to_dynamic(self.feature_ends[:], allocator),
		heights = slice.clone_to_dynamic(self.heights[:], allocator),
		height_mode = self.height_mode,
	}
}

// Ends a ring, or a feature, at the points or rings added so far.
@(private = "file")
geometry_pool_end_ring :: #force_inline proc(self: ^Geometry_Pool) {
	append(&self.ring_ends, u32(len(self.points)))
}

@(private = "file")
geometry_pool_end_feature :: proc(self: ^Geometry_Pool) {
	append(&self.feature_ends, u32(len(self.ring_ends)))
}

// Gives the pool heights of `mode`, 0 for each point so far, and fails where it
// has heights of another.
@(private = "file", require_results)
geometry_pool_set_height_mode :: proc(self: ^Geometry_Pool, mode: mln_style.Height_Mode) -> Tile_Error {
	if known, ok := self.height_mode.?; ok {
		return nil if known == mode else tile_error_geometry("inconsistent feature heights in tile layer")
	}
	self.height_mode = mode
	resize(&self.heights, len(self.points))
	return nil
}

// Adds `geometry` as the next feature.
@(private = "file", require_results)
geometry_pool_add :: proc(self: ^Geometry_Pool, geometry: ^mln_style.Tile_Feature_Geometry_Collection) -> Tile_Error {
	if geometry.heights != nil {
		geometry_pool_set_height_mode(self, geometry.heights.mode) or_return
		append(&self.heights, ..geometry.heights.meters[:])
	}
	for ring in geometry.rings {
		append(&self.points, ..ring[:])
		geometry_pool_end_ring(self)
	}
	if self.height_mode != nil {
		resize(&self.heights, len(self.points))
	}
	geometry_pool_end_feature(self)
	return nil
}

// The ring `index` of the pool. Borrowed: valid while the pool doesn't change.
@(private = "file", require_results)
geometry_pool_ring :: #force_inline proc(self: ^Geometry_Pool, index: int) -> [][2]i16 {
	range := end_range(self.ring_ends[:], index)
	return self.points[range.start:range.end]
}

// Where the points of the feature `index` are.
@(private = "file", require_results)
geometry_pool_feature_points :: proc(self: ^Geometry_Pool, index: int) -> support.Range(int) {
	rings := end_range(self.feature_ends[:], index)
	if rings.start == rings.end {
		return {}
	}
	return {end_range(self.ring_ends[:], rings.start).start, int(self.ring_ends[rings.end - 1])}
}

// `items` as a list, which must neither grow nor be freed.
@(private = "file", require_results)
list_view :: proc(items: []$T) -> [dynamic]T {
	return transmute([dynamic]T)runtime.Raw_Dynamic_Array{raw_data(items), len(items), len(items), {}}
}

// The geometry of the feature `index`, in temp memory but for the points and the
// heights, which are borrowed: valid while the pool doesn't change.
@(private = "file", require_results)
geometry_pool_feature :: proc(
	self: ^Geometry_Pool,
	index: int,
) -> (
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
) {
	geometry = new(mln_style.Tile_Feature_Geometry_Collection, context.temp_allocator)
	range := end_range(self.feature_ends[:], index)
	rings := make([]mln_style.Geometry_Coordinates, range.end - range.start, context.temp_allocator)
	for &ring, i in rings {
		ring = list_view(geometry_pool_ring(self, range.start + i))
	}
	geometry.rings = list_view(rings)
	if mode, ok := self.height_mode.?; ok {
		points := geometry_pool_feature_points(self, index)
		heights := mln_style.Heights {
			mode   = mode,
			meters = list_view(self.heights[points.start:points.end]),
		}
		geometry.heights = new_clone(heights, context.temp_allocator)
	}
	return geometry
}

// Where a tile lies in the tile of a shallower zoom it's cut from.
Cut :: struct {
	// How many zooms deeper the tile is.
	dz: u8,
	// The tile's column and row among the `2^dz` by `2^dz` tiles that the
	// source tile holds.
	x:  u32,
	y:  u32,
}

// Where `tile` lies in its ancestor at zoom `z`; not ok unless
// `tile` is deeper.
@(require_results)
cut_of :: proc(tile: mln_style.Canonical_Tile_ID, z: u8) -> (cut: Cut, ok: bool) {
	if tile.z <= z {
		return {}, false
	}
	dz := tile.z - z
	mask := (u64(1) << dz) - 1
	return {dz = dz, x = u32(u64(tile.x) & mask), y = u32(u64(tile.y) & mask)}, true
}

// The part of the source tile, in its units and widened to whole ones,
// that the cut tile and `buffer` around it cover.
@(private, require_results)
cut_reach :: proc(self: Cut, buffer: i64) -> Cut_Bounds {
	size := i64(1) << self.dz
	edge :: proc(at: u32, end: i64) -> i64 {
		return (i64(at) + end) * i64(mln_style.EXTENT)
	}
	min_ := [2]i64 {
		support.div_euclid(edge(self.x, 0) - buffer, size),
		support.div_euclid(edge(self.y, 0) - buffer, size),
	}
	ceil :: proc(at, size: i64) -> i64 {
		return support.div_euclid(at + size - 1, size)
	}
	max_ := [2]i64{ceil(edge(self.x, 1) + buffer, size), ceil(edge(self.y, 1) + buffer, size)}
	return {min = min_, max = max_}
}

// Adds the rings of `polygon` of the source tile, which `bounds` bound, to `out`
// in the cut tile's units, where they reach past its buffer. Adds none and returns
// false for a polygon `WHOLE_POLYGON_TILES` tiles across or more, and for one
// past the cut tile's coordinates.
@(private = "file", require_results)
cut_add_whole :: proc(
	self: Cut,
	polygon: ^mln_style.Tile_Feature_Geometry_Collection,
	bounds: Feature_Bounds,
	out: ^Geometry_Pool,
) -> (
	ok: bool,
) {
	scale := i64(1) << self.dz
	extent := i64(mln_style.EXTENT)
	limit := i64(WHOLE_POLYGON_TILES) * extent
	for axis in 0 ..< 2 {
		if (i64(bounds.max[axis]) - i64(bounds.min[axis])) * scale >= limit {
			return false
		}
	}
	in_tile :: proc(at: i16, tile: u32, scale, extent: i64) -> (value: i16, ok: bool) {
		return support.try_int_cast(i16, i64(at) * scale - i64(tile) * extent)
	}
	points, rings := len(out.points), len(out.ring_ends)
	defer if !ok {
		resize(&out.points, points)
		resize(&out.ring_ends, rings)
	}
	for ring in polygon.rings {
		for p in ring {
			x := in_tile(p.x, self.x, scale, extent) or_return
			y := in_tile(p.y, self.y, scale, extent) or_return
			append(&out.points, [2]i16{x, y})
		}
		geometry_pool_end_ring(out)
	}
	return true
}

// Rings as clipping makes them, with points of `N` coordinates: x and y, and with
// 3 the height.
@(private)
Clip_Plane :: struct($N: int) {
	points:    [dynamic][N]f64, // Owned.
	// Where each ring ends in `points`.
	ring_ends: [dynamic]int, // Owned.
}

@(private = "file", require_results)
clip_plane_make :: proc($N: int, allocator := context.allocator) -> Clip_Plane(N) {
	return {points = make([dynamic][N]f64, allocator), ring_ends = make([dynamic]int, allocator)}
}

@(private = "file")
clip_plane_clear :: proc(self: ^Clip_Plane($N)) {
	clear(&self.points)
	clear(&self.ring_ends)
}

// The two planes that a feature's rings go between as each axis clips them, in
// temp memory, which the next feature uses again. Make one with
// `clip_scratch_make`.
@(private = "file")
Clip_Scratch :: struct {
	flat:   [2]Clip_Plane(2),
	// Of points with heights.
	raised: [2]Clip_Plane(3),
}

@(private = "file", require_results)
clip_scratch_make :: proc() -> (scratch: Clip_Scratch) {
	for &plane in scratch.flat {
		plane = clip_plane_make(2, context.temp_allocator)
	}
	for &plane in scratch.raised {
		plane = clip_plane_make(3, context.temp_allocator)
	}
	return scratch
}

// Rings of an ancestor's feature to cut, in the ancestor's units.
@(private = "file")
Cut_Rings :: struct {
	points:    [][2]i16, // Borrowed: valid while the caller's geometry doesn't change.
	// Where each ring ends in the points of the pool that they are of, where
	// `points` starts at `start`.
	ring_ends: []u32, // Borrowed: as `points`.
	start:     int,
	// A height for each point, or none.
	heights:   []f32, // Borrowed: as `points`.
	mode:      Maybe(mln_style.Height_Mode),
	kind:      mln_style.Feature_Type,
	// Whether all of the points are within the tile and its buffer.
	inside:    bool,
}

@(private = "file", require_results)
cut_rings_of :: proc(pool: ^Geometry_Pool, index: int, kind: mln_style.Feature_Type, inside := false) -> Cut_Rings {
	rings := end_range(pool.feature_ends[:], index)
	points := geometry_pool_feature_points(pool, index)
	return {
		points = pool.points[points.start:points.end],
		ring_ends = pool.ring_ends[rings.start:rings.end],
		start = points.start,
		heights = pool.heights[points.start:points.end] if pool.height_mode != nil else nil,
		mode = pool.height_mode,
		kind = kind,
		inside = inside,
	}
}

// Adds `source`'s rings to `out` in the cut tile's units, clipped to the cut tile
// and the `buffer` around it: each point of a multipoint, each piece of a line
// that leaves and comes back, and each ring are geometries of their own,
// and a ring that leaves runs along the edge it left by. Whether anything is left;
// the rings are then a feature of `out`.
@(private = "file")
cut_add_clipped :: proc(
	self: Cut,
	source: Cut_Rings,
	buffer: i64,
	out: ^Geometry_Pool,
	scratch: ^Clip_Scratch,
) -> (
	added: bool,
	err: Tile_Error,
) {
	if source.kind == .Unknown {
		return false, nil
	}
	if mode, ok := source.mode.?; ok {
		geometry_pool_set_height_mode(out, mode) or_return
	}
	rings := len(out.ring_ends)
	if source.kind == .Point || source.inside {
		cut_add_inside(self, source, buffer, out)
	} else if source.mode != nil {
		cut_add_planes(self, source, buffer, out, &scratch.raised)
	} else {
		cut_add_planes(self, source, buffer, out, &scratch.flat)
	}
	if len(out.ring_ends) == rings {
		return false, nil
	}
	geometry_pool_end_feature(out)
	return true, nil
}

// Every coordinate is within the buffer, so an `i16`.
@(private = "file", require_results)
round_to_tile :: #force_inline proc(p: [2]f64) -> [2]i16 {
	return {support.saturating_cast(i16, support.round(p.x)), support.saturating_cast(i16, support.round(p.y))}
}

// `cut_add_clipped` for points, and for lines and rings that are `inside`, which
// clipping leaves as they are but for closing a ring.
@(private = "file")
cut_add_inside :: proc(self: Cut, source: Cut_Rings, buffer: i64, out: ^Geometry_Pool) {
	scale := f64(u64(1) << self.dz)
	offset := [2]f64{f64(self.x), f64(self.y)} * f64(mln_style.EXTENT)
	if source.kind == .Point {
		start, end := f64(-buffer), f64(i64(mln_style.EXTENT) + buffer)
		for p, i in source.points {
			at := ([2]f64)(p) * scale - offset
			if start <= at.x && at.x <= end && start <= at.y && at.y <= end {
				append(&out.points, round_to_tile(at))
				if source.mode != nil {
					append(&out.heights, source.heights[i])
				}
				geometry_pool_end_ring(out)
			}
		}
		return
	}
	from := 0
	for ring_end in source.ring_ends {
		to := int(ring_end) - source.start
		ring := support.Range(int){from, to}
		from = to
		if ring.start == ring.end {
			continue
		}
		reserve(&out.points, len(out.points) + ring.end - ring.start)
		for p in source.points[ring.start:ring.end] {
			append(&out.points, round_to_tile(([2]f64)(p) * scale - offset))
		}
		closed := source.points[ring.start] == source.points[ring.end - 1]
		if source.mode != nil {
			append(&out.heights, ..source.heights[ring.start:ring.end])
			closed &&= source.heights[ring.start] == source.heights[ring.end - 1]
		}
		if source.kind == .Polygon && !closed {
			first := out.points[len(out.points) - (ring.end - ring.start)]
			append(&out.points, first)
			if source.mode != nil {
				append(&out.heights, source.heights[ring.start])
			}
		}
		geometry_pool_end_ring(out)
	}
}

// `cut_add_clipped` for lines and rings. Clips in floating point before rounding
// the positions into tile coordinates.
@(private = "file")
cut_add_planes :: proc(self: Cut, source: Cut_Rings, buffer: i64, out: ^Geometry_Pool, planes: ^[2]Clip_Plane($N)) {
	scale := f64(u64(1) << self.dz)
	offset := [2]f64{f64(self.x), f64(self.y)} * f64(mln_style.EXTENT)
	start, end := f64(-buffer), f64(i64(mln_style.EXTENT) + buffer)
	a, b := &planes[0], &planes[1]
	clip_plane_clear(a)
	resize(&a.points, len(source.points))
	for &point, i in a.points {
		at := ([2]f64)(source.points[i]) * scale - offset
		when N == 3 {
			point = {at.x, at.y, f64(source.heights[i])}
		} else {
			point = at
		}
	}
	for ring_end in source.ring_ends {
		append(&a.ring_ends, int(ring_end) - source.start)
	}
	clip_on_axis(a, b, source.kind, start, end, 0)
	clip_on_axis(b, a, source.kind, start, end, 1)
	reserve(&out.points, len(out.points) + len(a.points))
	from := 0
	for to in a.ring_ends {
		for p in a.points[from:to] {
			append(&out.points, round_to_tile({p[0], p[1]}))
			when N == 3 {
				append(&out.heights, f32(p[2]))
			}
		}
		geometry_pool_end_ring(out)
		from = to
	}
}

// `geometry` of the source tile, as a feature of `kind` of a layer of
// `extent` units across, in the cut tile's units, clipped to the cut
// tile and its buffer as `cut_add_clipped` does. Empty if nothing is left. In
// temp memory, as is the error.
@(private)
cut_geometry :: proc(
	self: Cut,
	kind: mln_style.Feature_Type,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	extent: u32,
) -> (
	cut: ^mln_style.Tile_Feature_Geometry_Collection,
	err: Tile_Error,
) {
	source := geometry_pool_make(1, context.temp_allocator)
	geometry_pool_add(&source, geometry) or_return
	out := new_clone(geometry_pool_make(1, context.temp_allocator), context.temp_allocator)
	scratch := clip_scratch_make()
	cut_add_clipped(self, cut_rings_of(&source, 0, kind), buffer(extent), out, &scratch) or_return
	return geometry_pool_feature(out, 0), nil
}

// Clips the rings in `src` to `start..=end` on `axis` (0 for `x`) into `dst`,
// in place of what it holds.
@(private)
clip_on_axis :: proc(src, dst: ^Clip_Plane($N), kind: mln_style.Feature_Type, start, end: f64, axis: int) {
	clip_plane_clear(dst)
	switch kind {
	case .Point:
		for p in src.points {
			if start <= p[axis] && p[axis] <= end {
				append(&dst.points, p)
				append(&dst.ring_ends, len(dst.points))
			}
		}
	case .Line_String, .Polygon:
		from := 0
		for to in src.ring_ends {
			clip_line(src.points[from:to], start, end, axis, kind == .Polygon, dst)
			from = to
		}
	case .Unknown:
	}
}

// Clips a closed ring to the box `bounds` (left, top, right, bottom), keeping
// the edges where it crosses the box. The returned ring is closed, or empty.
// Returns memory from `allocator`.
@(require_results)
clip_ring :: proc(ring: [][2]f64, bounds: [4]f64, allocator := context.allocator) -> [dynamic][2]f64 {
	left, top, right, bottom := bounds[0], bounds[1], bounds[2], bounds[3]
	x, y := clip_plane_make(2, allocator), clip_plane_make(2, allocator)
	defer {
		delete(x.points)
		delete(x.ring_ends)
		delete(y.ring_ends)
	}
	// A polygon's ring is left with one part, if any.
	clip_line(ring, left, right, 0, true, &x)
	clip_line(x.points[:], top, bottom, 1, true, &y)
	return y.points
}

// Adds the parts of `line` within `start..=end` on `axis` to `out`; for a
// `polygon`'s ring, the one ring that runs along the bounds where it left them.
@(private)
clip_line :: proc(line: [][$N]f64, start, end: f64, axis: int, polygon: bool, out: ^Clip_Plane(N)) {
	if len(line) == 0 {
		return
	}
	last := line[len(line) - 1]
	ring_start := len(out.points)
	for i in 0 ..< len(line) - 1 {
		p1, p2 := line[i], line[i + 1]
		a, b := p1[axis], p2[axis]
		exited := false
		if a < start {
			if b >= start {
				append(&out.points, intersection(p1, p2, start, axis))
			}
		} else if a > end {
			if b <= end {
				append(&out.points, intersection(p1, p2, end, axis))
			}
		} else {
			append(&out.points, p1)
		}
		if b < start && a >= start {
			append(&out.points, intersection(p1, p2, start, axis))
			exited = true
		}
		if b > end && a <= end {
			append(&out.points, intersection(p1, p2, end, axis))
			exited = true
		}
		if !polygon && exited {
			append(&out.ring_ends, len(out.points))
			ring_start = len(out.points)
		}
	}
	if start <= last[axis] && last[axis] <= end {
		append(&out.points, last)
	}
	if len(out.points) == ring_start {
		return
	}
	if polygon {
		if first := out.points[ring_start]; first != out.points[len(out.points) - 1] {
			append(&out.points, first)
		}
	}
	append(&out.ring_ends, len(out.points))
}

// The point of `p1`–`p2` whose `axis` coordinate is `at`.
@(private = "file", require_results)
intersection :: proc(p1, p2: [$N]f64, at: f64, axis: int) -> [N]f64 {
	t := (at - p1[axis]) / (p2[axis] - p1[axis])
	p := p1 + (p2 - p1) * t
	p[axis] = at
	return p
}

// A box in a tile's units, its edges included.
@(private)
Cut_Bounds :: struct {
	min: [2]i64 `debug:"min"`,
	max: [2]i64 `debug:"max"`,
}

// The bounds of a feature's points, in its tile's units: those of none are
// `FEATURE_BOUNDS_EMPTY`.
@(private = "file")
Feature_Bounds :: struct {
	min: [2]i16,
	max: [2]i16,
}

@(private = "file")
FEATURE_BOUNDS_EMPTY :: Feature_Bounds{max(i16), min(i16)}

@(private = "file")
feature_bounds_add :: proc(self: ^Feature_Bounds, points: [][2]i16) {
	for p in points {
		self.min = {min(self.min.x, p.x), min(self.min.y, p.y)}
		self.max = {max(self.max.x, p.x), max(self.max.y, p.y)}
	}
}

@(private = "file", require_results)
feature_bounds_overlaps :: proc(self: Feature_Bounds, reach: ^Cut_Bounds) -> bool {
	return(
		self.min.x <= self.max.x &&
		i64(self.min.x) <= reach.max.x &&
		reach.min.x <= i64(self.max.x) &&
		i64(self.min.y) <= reach.max.y &&
		reach.min.y <= i64(self.max.y) \
	)
}

// Whether each point within the bounds, which aren't empty, is in the cut tile
// or the `buffer` around it.
@(private = "file", require_results)
feature_bounds_inside :: proc(self: Feature_Bounds, cut: Cut, buffer: i64) -> bool {
	scale, extent := i64(1) << cut.dz, i64(mln_style.EXTENT)
	offset := [2]i64{i64(cut.x), i64(cut.y)} * extent
	low, high := ([2]i64)(self.min) * scale - offset, ([2]i64)(self.max) * scale - offset
	return min(low.x, low.y) >= -buffer && max(high.x, high.y) <= extent + buffer
}

// A tile's data at its tileset's last zoom, which the deeper tiles cut from
// it share, and each of its layers that they have read, decoded once for
// all of them and kept while any of them is.
//
// Made by `support.arc_create(ancestor_make(data), ancestor_destroy)`. Crosses
// threads.
Ancestor :: struct {
	using arc:          support.Arc,
	data:               Tile_Tile_Data, // Owned.
	mutex:              sync.Mutex,
	// By layer name; nil for a layer the data lacks.
	layers:             map[string]^Ancestor_Layer, // Owned, its keys too; each value Strong; guarded by mutex.
	contents_allocator: runtime.Allocator,
}

// An ancestor's layer, decoded once for all the tiles cut from it. Lives only
// behind its refcount. Crosses threads.
@(private)
Ancestor_Layer :: struct {
	using arc:          support.Arc,
	name:               string, // Owned.
	// The units across the tile of the layer as encoded.
	extent:             u32,
	features:           []Ancestor_Feature_Data, // Owned.
	properties:         union #no_nil {
		Mvt_Tag_Pool, // Owned.
		// Of each feature.
		[]mln_style.Property_Map, // Owned, and each map.
	},
	geometries:         Geometry_Pool, // Owned.
	contents_allocator: runtime.Allocator,
}

@(private = "file")
Ancestor_Feature_Data :: struct {
	id:     mln_style.Identifier, // Owned.
	bounds: Feature_Bounds,
	kind:   mln_style.Feature_Type,
}

@(private = "file")
ancestor_layer_destroy :: proc(self: ^Ancestor_Layer) {
	allocator := self.contents_allocator
	delete(self.name, allocator)
	for &feature in self.features {
		mln_style.identifier_destroy(&feature.id, allocator)
	}
	delete(self.features, allocator)
	switch &properties in self.properties {
	case Mvt_Tag_Pool:
		mvt_tag_pool_destroy(&properties)
	case []mln_style.Property_Map:
		for &map_ in properties {
			mln_style.sorted_map_destroy(&map_)
		}
		delete(properties, allocator)
	}
	geometry_pool_destroy(&self.geometries)
}

// The value of `key` of the feature `index`; not ok for none or a null value.
// Borrowed: valid while the layer lives.
@(private = "file")
ancestor_layer_value_ref :: proc(
	self: ^Ancestor_Layer,
	index: int,
	key: string,
) -> (
	value: mln_style.Value_Ref,
	ok: bool,
) {
	property: ^mln_style.Feature_Value
	switch &properties in self.properties {
	case Mvt_Tag_Pool:
		property = mvt_tag_pool_get(&properties, index, key)
	case []mln_style.Property_Map:
		property = mln_style.sorted_map_get(&properties[index], key) or_else nil
	}
	if property == nil {
		return {}, false
	}
	if _, is_null := property.(mln_style.Feature_Value_Null); is_null {
		return {}, false
	}
	return mln_style.value_ref_from_value(property), true
}

// Every property of the feature `index`: borrowed, valid while the layer lives,
// or in temp memory.
@(private = "file", require_results)
ancestor_layer_properties :: proc(self: ^Ancestor_Layer, index: int) -> ^mln_style.Property_Map {
	switch &properties in self.properties {
	case Mvt_Tag_Pool:
		return new_clone(mvt_tag_pool_properties(&properties, index, context.temp_allocator), context.temp_allocator)
	case []mln_style.Property_Map:
		return &properties[index]
	}
	return nil
}

// Every property of the feature `index`. Returns memory from `allocator`; free it
// with `mln_style.sorted_map_destroy`.
@(private = "file", require_results)
ancestor_layer_own_properties :: proc(
	self: ^Ancestor_Layer,
	index: int,
	allocator: runtime.Allocator,
) -> mln_style.Property_Map {
	switch &properties in self.properties {
	case Mvt_Tag_Pool:
		return mvt_tag_pool_properties(&properties, index, allocator)
	case []mln_style.Property_Map:
		return mln_style.value_object_clone(&properties[index], allocator)
	}
	return {}
}

// A feature of an ancestor's layer. Goes by value. Read it as a
// `mln_style.Geometry_Tile_Feature`: `&feature.geometry_tile_feature`.
Ancestor_Feature :: struct {
	geometry_tile_feature: mln_style.Geometry_Tile_Feature,
	layer:                 ^Ancestor_Layer, // Borrowed: valid while the layer lives.
	index:                 int,
}

// Where the feature's first line or ring starts and ends, in its ancestor's
// units; not ok without points in it.
@(require_results)
ancestor_feature_first_ring_ends :: proc(self: Ancestor_Feature) -> (ends: [2][2]i16, ok: bool) {
	return first_ring_ends(&self.layer.geometries, self.index)
}

@(private = "file", require_results)
first_ring_ends :: proc(pool: ^Geometry_Pool, index: int) -> (ends: [2][2]i16, ok: bool) {
	rings := end_range(pool.feature_ends[:], index)
	if rings.start == rings.end {
		return {}, false
	}
	ring := geometry_pool_ring(pool, rings.start)
	if len(ring) == 0 {
		return {}, false
	}
	return {ring[0], ring[len(ring) - 1]}, true
}

// Takes ownership of `data`. The layers it decodes come from `allocator`; free
// it with `ancestor_destroy`.
@(require_results)
ancestor_make :: proc(data: Tile_Tile_Data, allocator := context.allocator) -> Ancestor {
	return {data = data, layers = make(map[string]^Ancestor_Layer, allocator), contents_allocator = allocator}
}

// Destroys the data and releases the layers, in that order.
ancestor_destroy :: proc(self: ^Ancestor) {
	tile_tile_data_destroy(&self.data)
	for name, layer in self.layers {
		delete(name, self.contents_allocator)
		support.arc_release(layer)
	}
	delete(self.layers)
}

// Layer `name`, decoded: a new strong reference, to release with
// `support.arc_release`; nil if the data has none. The error lives in temp
// memory.
@(private)
ancestor_layer :: proc(self: ^Ancestor, name: string) -> (layer: ^Ancestor_Layer, err: Tile_Error) {
	{
		sync.guard(&self.mutex)
		if known, found := self.layers[name]; found {
			return support.arc_clone(known), nil
		}
	}
	// Decoded unlocked: a cut tile reading another layer needn't wait.
	allocator := self.contents_allocator
	made: ^Ancestor_Layer
	data_layer, ok := tile_tile_data_layer(&self.data, name, allocator) or_return
	defer tile_layer_destroy(&data_layer)
	if ok {
		decoded := ancestor_layer_decode(&data_layer, allocator) or_return
		made = support.arc_create(decoded, ancestor_layer_destroy, allocator)
	}
	// What another thread put in first stands; ours is then released unlocked.
	unused: ^Ancestor_Layer
	{
		sync.guard(&self.mutex)
		if known, found := self.layers[name]; found {
			layer, unused = support.arc_clone(known), made
		} else {
			self.layers[strings.clone(name, allocator)] = made
			layer = support.arc_clone(made)
		}
	}
	support.arc_release(unused)
	return layer, nil
}

// Returns memory from `allocator`; free it with `ancestor_layer_destroy`. The
// error lives in temp memory.
@(private = "file")
ancestor_layer_decode :: proc(
	layer: ^Tile_Layer,
	allocator := context.allocator,
) -> (
	decoded: Ancestor_Layer,
	err: Tile_Error,
) {
	// Adds the feature `index` to the lists of `decoded`.
	add_feature :: proc(
		decoded: ^Ancestor_Layer,
		layer: ^Tile_Layer,
		index: int,
		allocator: runtime.Allocator,
	) -> Tile_Error {
		feature := tile_layer_feature(layer, index, context.temp_allocator) or_return
		view := &feature.geometry_tile_feature
		geometries := &decoded.geometries
		start := len(geometries.points)
		switch &properties in decoded.properties {
		case Mvt_Tag_Pool:
			mvt, is_mvt := &feature.variant.(Tile_Data_Feature_Mvt)
			assert(is_mvt, "a feature of an MVT layer")
			mvt_tag_pool_add(&properties, &mvt.feature)
			mvt_feature_decode_geometry_into(&mvt.feature, &geometries.points, &geometries.ring_ends) or_return
			geometry_pool_end_feature(geometries)
		case []mln_style.Property_Map:
			geometry_pool_add(geometries, tile_data_feature_geometry(&feature) or_return) or_return
			properties[index] = mln_style.geometry_tile_feature_own_properties(view, allocator)
		}
		data := &decoded.features[index]
		data.bounds = FEATURE_BOUNDS_EMPTY
		feature_bounds_add(&data.bounds, geometries.points[start:])
		data.kind = mln_style.geometry_tile_feature_feature_type(view)
		data.id = mln_style.geometry_tile_feature_id(view, allocator)
		return nil
	}

	count := tile_layer_len(layer)
	decoded = {
		name               = strings.clone(tile_layer_name(layer), allocator),
		extent             = tile_layer_extent(layer),
		features           = make([]Ancestor_Feature_Data, count, allocator),
		geometries         = geometry_pool_make(count, allocator),
		contents_allocator = allocator,
	}
	if mvt, is_mvt := &layer.(Tile_Layer_Mvt); is_mvt {
		decoded.properties = mvt_tag_pool_make(&mvt.layer, allocator)
	} else {
		decoded.properties = make([]mln_style.Property_Map, count, allocator)
	}
	defer if err != nil {
		ancestor_layer_destroy(&decoded)
		decoded = {}
	}
	for index in 0 ..< count {
		// A feature decodes into temp memory: given back after each, but for
		// an error, which lives there.
		temp: runtime.Arena_Temp
		if allocator != context.temp_allocator {
			temp = runtime.default_temp_allocator_temp_begin()
		}
		if feature_err := add_feature(&decoded, layer, index, allocator); feature_err != nil {
			if temp.arena != nil {
				runtime.arena_temp_ignore(temp)
			}
			return decoded, feature_err
		}
		runtime.default_temp_allocator_temp_end(temp)
	}
	geometry_pool_check(&decoded.geometries) or_return
	shrink(&decoded.geometries.points)
	shrink(&decoded.geometries.ring_ends)
	shrink(&decoded.geometries.heights)
	if tags, is_tags := &decoded.properties.(Mvt_Tag_Pool); is_tags {
		mvt_tag_pool_finish(tags)
	}
	return decoded, nil
}

// The `mln_wire` shared kind of ancestors, which cross to a worker once for all
// the tiles cut from them: the marker of `shared_ancestor_type`, whose values
// are `Ancestor`s.
@(private)
Shared_Ancestor :: struct {}

// The procs that write and read a `Shared_Ancestor`.
@(private, rodata)
shared_ancestor_type := mln_wire.Kind_Type(Shared_Ancestor, Ancestor) {
	write = shared_ancestor_write,
	read  = shared_ancestor_read,
}

@(private = "file")
shared_ancestor_write :: proc(ancestor: ^Ancestor, w: ^mln_wire.Writer) {
	tile_tile_data_write(&ancestor.data, w)
}

// A new strong reference, from `context.allocator`.
@(private = "file")
shared_ancestor_read :: proc(r: ^mln_wire.Reader) -> (value: ^Ancestor, ok: bool) {
	data := tile_tile_data_read(Tile_Tile_Data, r) or_return
	return support.arc_create(ancestor_make(data), ancestor_destroy), true
}

@(private = "file", rodata)
ancestor_feature_vtable := mln_style.Geometry_Tile_Feature_VTable {
	feature_type   = ancestor_feature_feature_type,
	value_ref      = ancestor_feature_value_ref,
	properties     = ancestor_feature_properties,
	own_properties = ancestor_feature_own_properties,
	id             = ancestor_feature_id,
	geometries     = ancestor_feature_geometries,
}

@(private = "file")
ancestor_feature_feature_type :: proc(f: ^mln_style.Geometry_Tile_Feature) -> mln_style.Feature_Type {
	self := container_of(f, Ancestor_Feature, "geometry_tile_feature")
	return self.layer.features[self.index].kind
}

@(private = "file")
ancestor_feature_value_ref :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
	key: string,
) -> (
	value: mln_style.Value_Ref,
	ok: bool,
) {
	self := container_of(f, Ancestor_Feature, "geometry_tile_feature")
	return ancestor_layer_value_ref(self.layer, self.index, key)
}

@(private = "file")
ancestor_feature_properties :: proc(f: ^mln_style.Geometry_Tile_Feature) -> ^mln_style.Property_Map {
	self := container_of(f, Ancestor_Feature, "geometry_tile_feature")
	return ancestor_layer_properties(self.layer, self.index)
}

@(private = "file")
ancestor_feature_own_properties :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
	allocator: runtime.Allocator,
) -> mln_style.Property_Map {
	self := container_of(f, Ancestor_Feature, "geometry_tile_feature")
	return ancestor_layer_own_properties(self.layer, self.index, allocator)
}

@(private = "file")
ancestor_feature_id :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
	allocator: runtime.Allocator,
) -> mln_style.Identifier {
	self := container_of(f, Ancestor_Feature, "geometry_tile_feature")
	return mln_style.identifier_clone(&self.layer.features[self.index].id, allocator)
}

// The feature's whole geometry, in its ancestor's units, as
// `geometry_pool_feature` gives it.
@(private = "file")
ancestor_feature_geometries :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
) -> (
	geometries: ^mln_style.Tile_Feature_Geometry_Collection,
	err: mln_style.Error,
) {
	self := container_of(f, Ancestor_Feature, "geometry_tile_feature")
	return geometry_pool_feature(&self.layer.geometries, self.index), nil
}

// A tile's data cut from its ancestor's, and each layer's cut once read.
//
// Made by `support.arc_create(cut_data_make(ancestor, cut), cut_data_destroy)`.
// Crosses threads.
Cut_Data :: struct {
	using arc:          support.Arc,
	ancestor:           ^Ancestor, // Strong.
	cut:                Cut,
	mutex:              sync.Mutex,
	// By layer name; nil for a layer the ancestor lacks.
	layers:             map[string]^Cut_Layer, // Owned, its keys too; each value Strong; guarded by mutex.
	contents_allocator: runtime.Allocator,
}

// The features of an ancestor's layer that reach a cut tile, with their geometry
// there; the ancestor's layer has the rest. Lives only behind its refcount. Crosses
// threads.
Cut_Layer :: struct {
	using arc:          support.Arc,
	ancestor:           ^Ancestor_Layer, // Strong.
	cut:                Cut,
	// The index of each feature in the ancestor's layer, which are in its order.
	ancestor_indices:   []u32, // Owned.
	// In the cut tile's units.
	geometries:         Geometry_Pool, // Owned.
	contents_allocator: runtime.Allocator,
}

// The last `support.arc_release` of a layer runs it.
cut_layer_destroy :: proc(self: ^Cut_Layer) {
	delete(self.ancestor_indices, self.contents_allocator)
	geometry_pool_destroy(&self.geometries)
	support.arc_release(self.ancestor)
}

// The height mode of the features; nil for two-dimensional ones and for none.
@(private, require_results)
cut_layer_height_mode :: proc(self: ^Cut_Layer) -> Maybe(mln_style.Height_Mode) {
	return self.geometries.height_mode if len(self.ancestor_indices) > 0 else nil
}

// Groups by geometry type and by the value-table index of each key, as
// `mvt_layer_group_features` does. Not ok where the ancestor isn't an MVT layer.
// Returns memory from `allocator`; free it with `feature_groups_destroy`.
@(private, require_results)
cut_layer_group_features :: proc(
	self: ^Cut_Layer,
	keys: []string,
	allocator := context.allocator,
) -> (
	groups: Feature_Groups,
	ok: bool,
) {
	pool := (&self.ancestor.properties.(Mvt_Tag_Pool)) or_return
	kind :: proc(ancestor_index: u32, self: ^Cut_Layer) -> u32 {
		return u32(self.ancestor.features[ancestor_index].kind)
	}
	return mvt_tag_pool_group_features(pool, keys, self.ancestor_indices, kind, self, allocator)
}

// The geometry of the feature `index`, in the cut tile's units, as
// `geometry_pool_feature` gives it.
@(private, require_results)
cut_layer_geometry :: proc(self: ^Cut_Layer, index: int) -> ^mln_style.Tile_Feature_Geometry_Collection {
	return geometry_pool_feature(&self.geometries, index)
}

// The feature `index` as its ancestor's layer has it, whole.
@(private, require_results)
cut_layer_ancestor_feature :: proc(self: ^Cut_Layer, index: int) -> Ancestor_Feature {
	return {{vtable = &ancestor_feature_vtable}, self.ancestor, int(self.ancestor_indices[index])}
}

// The geometry of the feature `index`, if it is a polygon feature, in
// the cut tile's units, with each polygon whole that reaches the tile's
// buffer and is under `WHOLE_POLYGON_TILES` tiles across; a larger
// one is clipped to the buffer, as the feature's own geometry is.
// Nil for a feature of another type. In temp memory.
@(private, require_results)
cut_layer_whole_polygons :: proc(self: ^Cut_Layer, index: int) -> ^mln_style.Tile_Feature_Geometry_Collection {
	if index < 0 || index >= len(self.ancestor_indices) {
		return nil
	}
	ancestor_index := int(self.ancestor_indices[index])
	if self.ancestor.features[ancestor_index].kind != .Polygon {
		return nil
	}
	whole := geometry_pool_feature(&self.ancestor.geometries, ancestor_index)
	buffer_ := buffer(self.ancestor.extent)
	reach := cut_reach(self.cut, buffer_)
	out := new_clone(geometry_pool_make(1, context.temp_allocator), context.temp_allocator)
	scratch := clip_scratch_make()
	for &polygon in mln_style.classify_rings(whole, context.temp_allocator) {
		bounds := FEATURE_BOUNDS_EMPTY
		for ring in polygon.rings {
			feature_bounds_add(&bounds, ring[:])
		}
		if !feature_bounds_overlaps(bounds, &reach) || cut_add_whole(self.cut, &polygon, bounds, out) {
			continue
		}
		source := geometry_pool_make(1, context.temp_allocator)
		if err := geometry_pool_add(&source, &polygon); err != nil {
			return nil
		}
		if _, err := cut_add_clipped(self.cut, cut_rings_of(&source, 0, .Polygon), buffer_, out, &scratch);
		   err != nil {
			return nil
		}
	}
	// One feature of all the rings, without heights.
	out.height_mode = nil
	clear(&out.feature_ends)
	geometry_pool_end_feature(out)
	return geometry_pool_feature(out, 0)
}

// A cut layer's view of its ancestor's layer: each feature's whole
// geometry, in the ancestor's units, and the features near the cut tile
// that don't reach it. A layout that lays a label out along a whole line
// reads it here, so that where the tile was cut doesn't show. Goes by value.
Uncut :: struct {
	layer: ^Cut_Layer, // Borrowed: valid while the tile's layer lives.
}

// The cut tile's units in one of the ancestor's: `2^dz`.
@(require_results)
uncut_scale :: proc(self: Uncut) -> f64 {
	return f64(u64(1) << self.layer.cut.dz)
}

// `point`, in the ancestor's units, in the cut tile's.
@(require_results)
uncut_to_cut :: proc(self: Uncut, point: [2]f64) -> [2]f64 {
	cut := self.layer.cut
	return point * uncut_scale(self) - [2]f64{f64(cut.x), f64(cut.y)} * f64(mln_style.EXTENT)
}

// The whole geometry of the cut layer's feature `index`, in the
// ancestor's units; nil past the end. In temp memory but for the points and the
// heights, which are borrowed: valid while the layer lives.
@(require_results)
uncut_geometry :: proc(self: Uncut, index: int) -> ^mln_style.Tile_Feature_Geometry_Collection {
	if index < 0 || index >= len(self.layer.ancestor_indices) {
		return nil
	}
	return geometry_pool_feature(&self.layer.ancestor.geometries, int(self.layer.ancestor_indices[index]))
}

// Where the first line or ring of the cut layer's feature `index` starts and
// ends, in the ancestor's units; not ok past the end or without points in it.
@(require_results)
uncut_first_ring_ends :: proc(self: Uncut, index: int) -> (ends: [2][2]i16, ok: bool) {
	if index < 0 || index >= len(self.layer.ancestor_indices) {
		return {}, false
	}
	return first_ring_ends(&self.layer.ancestor.geometries, int(self.layer.ancestor_indices[index]))
}

// The cursor of `uncut_nearby_next`.
Uncut_Nearby_Iter :: struct {
	layer: ^Cut_Layer, // Borrowed: valid while the layer lives.
	reach: Cut_Bounds,
	index: int,
}

// The ancestor's features that aren't in the cut layer but come within
// `distance` of the cut tile, in its units, in the ancestor's order: `it :=
// uncut_nearby(uncut, distance); for feature in uncut_nearby_next(&it)`.
@(require_results)
uncut_nearby :: proc(self: Uncut, distance: i64) -> Uncut_Nearby_Iter {
	return {layer = self.layer, reach = cut_reach(self.layer.cut, distance), index = 0}
}

// The next feature, which borrows the layer.
uncut_nearby_next :: proc(it: ^Uncut_Nearby_Iter) -> (feature: Ancestor_Feature, ok: bool) {
	ancestor := it.layer.ancestor
	for it.index < len(ancestor.features) {
		index := it.index
		it.index += 1
		if !feature_bounds_overlaps(ancestor.features[index].bounds, &it.reach) {
			continue
		}
		// The cut layer's features are in the ancestor's order.
		if _, is_cut := support.binary_search(it.layer.ancestor_indices, u32(index)); !is_cut {
			return {{vtable = &ancestor_feature_vtable}, ancestor, index}, true
		}
	}
	return {}, false
}

// Takes ownership of the reference `ancestor`. The layers it cuts come from
// `allocator`; free it with `cut_data_destroy`.
@(require_results)
cut_data_make :: proc(ancestor: ^Ancestor, cut: Cut, allocator := context.allocator) -> Cut_Data {
	return {
		ancestor = ancestor,
		cut = cut,
		layers = make(map[string]^Cut_Layer, allocator),
		contents_allocator = allocator,
	}
}

// Releases the ancestor and the layers, in that order. Leaves the zero value
// but for `arc`.
cut_data_destroy :: proc(self: ^Cut_Data) {
	support.arc_release(self.ancestor)
	for name, layer in self.layers {
		delete(name, self.contents_allocator)
		support.arc_release(layer)
	}
	delete(self.layers)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// Layer `name`, cut to the tile: a new strong reference, to release with
// `support.arc_release`; nil if the ancestor has none. The error lives in temp
// memory.
@(private)
cut_data_layer :: proc(self: ^Cut_Data, name: string) -> (layer: ^Cut_Layer, err: Tile_Error) {
	{
		sync.guard(&self.mutex)
		if known, found := self.layers[name]; found {
			return support.arc_clone(known), nil
		}
	}
	allocator := self.contents_allocator
	made: ^Cut_Layer
	whole := ancestor_layer(self.ancestor, name) or_return
	defer support.arc_release(whole)
	if whole != nil {
		cut := cut_data_cut_layer(self, whole) or_return
		made = support.arc_create(cut, cut_layer_destroy, allocator)
	}
	// What another thread put in first stands; ours is then released unlocked.
	unused: ^Cut_Layer
	{
		sync.guard(&self.mutex)
		if known, found := self.layers[name]; found {
			layer, unused = support.arc_clone(known), made
		} else {
			self.layers[strings.clone(name, allocator)] = made
			layer = support.arc_clone(made)
		}
	}
	support.arc_release(unused)
	return layer, nil
}

// The features of the ancestor's `layer` that reach the cut tile. Returns
// memory from the data's allocator; free it with `cut_layer_destroy`. The error
// lives in temp memory.
@(private = "file")
cut_data_cut_layer :: proc(self: ^Cut_Data, layer: ^Ancestor_Layer) -> (cut: Cut_Layer, err: Tile_Error) {
	allocator := self.contents_allocator
	temp: runtime.Arena_Temp
	if allocator != context.temp_allocator {
		temp = runtime.default_temp_allocator_temp_begin()
	}
	defer if err != nil {
		if temp.arena != nil {
			runtime.arena_temp_ignore(temp)
		}
	} else {
		runtime.default_temp_allocator_temp_end(temp)
	}
	buffer_ := buffer(layer.extent)
	reach := cut_reach(self.cut, buffer_)
	indices := make([dynamic]u32, context.temp_allocator)
	pool := geometry_pool_make(0, context.temp_allocator)
	scratch := clip_scratch_make()
	for feature, index in layer.features {
		if !feature_bounds_overlaps(feature.bounds, &reach) {
			continue
		}
		inside := feature_bounds_inside(feature.bounds, self.cut, buffer_)
		source := cut_rings_of(&layer.geometries, index, feature.kind, inside)
		if cut_add_clipped(self.cut, source, buffer_, &pool, &scratch) or_return {
			append(&indices, u32(index))
		}
	}
	geometry_pool_check(&pool) or_return
	return {
			ancestor = support.arc_clone(layer),
			cut = self.cut,
			ancestor_indices = slice.clone(indices[:], allocator),
			geometries = geometry_pool_clone(&pool, allocator),
			contents_allocator = allocator,
		},
		nil
}

@(private)
cut_data_has_layer :: proc(self: ^Cut_Data, name: string) -> (has: bool, err: Tile_Error) {
	return tile_tile_data_has_layer(&self.ancestor.data, name)
}

@(private)
cut_data_write :: proc(self: ^Cut_Data, w: ^mln_wire.Writer) {
	mln_wire.write(&shared_ancestor_type, self.ancestor, w)
	mln_wire.writer_push(w, self.cut.dz)
	mln_wire.u32_write(&self.cut.x, w)
	mln_wire.u32_write(&self.cut.y, w)
}

// What the data owns comes from `context.allocator`; free it with
// `cut_data_destroy`.
@(private)
cut_data_read :: proc(r: ^mln_wire.Reader) -> (value: Cut_Data, ok: bool) {
	// What `cut_of` gives: a tile at most 32 zooms deeper, inside its
	// ancestor.
	read_cut :: proc(r: ^mln_wire.Reader) -> (cut: Cut, ok: bool) {
		cut.dz = mln_wire.reader_byte(r) or_return
		cut.x = mln_wire.u32_read(u32, r) or_return
		cut.y = mln_wire.u32_read(u32, r) or_return
		if cut.dz < 1 || cut.dz > 32 {
			return {}, false
		}
		side := u64(1) << cut.dz
		return cut, u64(cut.x) < side && u64(cut.y) < side
	}
	ancestor := mln_wire.read(&shared_ancestor_type, r) or_return
	defer if !ok {
		support.arc_release(ancestor)
	}
	return cut_data_make(ancestor, read_cut(r) or_return), true
}
