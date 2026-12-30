package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:strings"
import "core:sync"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// The ground a frame drew, as the map's camera reads it.
//
// Inclusive point bounds in tile units are a `[2][2]i16`: the least x and y,
// then the greatest.

// The DEM a terrain tile drew with.
@(private)
Drawn_Dem :: struct {
	// The DEM tile it read.
	id:       Data_Tile_ID,
	// The DEM tile's bordered image, `dim + 4` texels a side.
	image:    ^mln_style.Shared_Premultiplied_Image, // Strong.
	// Monotonic identity of `image`'s contents.
	image_id: u64,
	dim:      u32,
	coords:   Dem_Coords,
	// The lowest and highest heights of the DEM tile's own pixels, in
	// meters, not exaggerated.
	min:      f32,
	max:      f32,
}

@(private = "file")
drawn_dem_destroy :: proc(self: ^Drawn_Dem) {
	support.arc_release(self.image)
	self^ = {}
}

// Identity of one drawn terrain tile's DEM binding in `Tile_Ground_Stamp`.
@(private)
Drawn_Tile_Stamp :: struct {
	tile: Overscaled_Tile_ID,
	dem:  Maybe(Drawn_Tile_Stamp_Dem),
}

// A DEM tile, where the drawn tile read it, and its image's identity.
@(private)
Drawn_Tile_Stamp_Dem :: struct {
	tile_id:  Data_Tile_ID,
	coords:   Dem_Coords,
	image_id: u64,
}

// Effective ground surface in one cell of a normalized `Tile_Ground_Stamp`.
@(private)
Cell_Surface :: union #no_nil {
	Cell_Surface_Uncovered,
	Cell_Surface_Flat,
	Cell_Surface_Dem,
}

@(private)
Cell_Surface_Uncovered :: struct {}

@(private)
Cell_Surface_Flat :: struct {}

// A DEM tile and its image's identity.
@(private)
Cell_Surface_Dem :: struct {
	tile_id:  Data_Tile_ID,
	image_id: u64,
}

// Minimal tensor-product partition of the queried world box into
// `Cell_Surface` regions. Two terrain covers produce the same `Surface_Grid`
// if and only if they define the same effective surface at every point in the
// box, making stamps invariant to terrain mesh LOD splits/merges even across
// DEM seams and partially covered frustum edges.
//
// Compared with `surface_grid_equal`; free one with `surface_grid_destroy`.
@(private)
Surface_Grid :: struct {
	xs:    [dynamic]u64,
	ys:    [dynamic]u64,
	cells: [dynamic]Cell_Surface,
}

@(private = "file", require_results)
surface_grid_equal :: proc(a, b: ^Surface_Grid) -> bool {
	return slice.equal(a.xs[:], b.xs[:]) && slice.equal(a.ys[:], b.ys[:]) && slice.equal(a.cells[:], b.cells[:])
}

@(private = "file")
surface_grid_destroy :: proc(self: ^Surface_Grid) {
	delete(self.xs)
	delete(self.ys)
	delete(self.cells)
	self^ = {}
}

// How `Tile_Ground_Stamp` identifies the ground surface over a tile's point
// bounds.
//
// Compared with `stamp_coverage_equal`; free one with `stamp_coverage_destroy`.
@(private)
Stamp_Coverage :: union #no_nil {
	// Canonical minimal grid of effective DEM/flat/uncovered surfaces over
	// the queried box.
	Surface_Grid, // Owned.
	// Full-globe antimeridian wrap, non-canonical DEM coordinate bindings, or
	// grids above the subdivision cap.
	Stamp_Coverage_Drawn, // Owned.
}

@(private)
Stamp_Coverage_Drawn :: struct {
	tiles:     [dynamic]Drawn_Tile_Stamp,
	clearance: [dynamic]Stamp_Coverage_Drawn_Clearance,
}

// A DEM tile and its image's identity.
@(private)
Stamp_Coverage_Drawn_Clearance :: struct {
	tile_id:  mln_style.Canonical_Tile_ID,
	image_id: u64,
}

@(private = "file", require_results)
stamp_coverage_equal :: proc(a, b: ^Stamp_Coverage) -> bool {
	switch &coverage in a {
	case Surface_Grid:
		return surface_grid_equal(&coverage, (&b.(Surface_Grid)) or_return)
	case Stamp_Coverage_Drawn:
		other := (&b.(Stamp_Coverage_Drawn)) or_return
		return slice.equal(coverage.tiles[:], other.tiles[:]) && slice.equal(coverage.clearance[:], other.clearance[:])
	}
	return false
}

@(private = "file")
stamp_coverage_destroy :: proc(self: ^Stamp_Coverage) {
	switch &coverage in self {
	case Surface_Grid:
		surface_grid_destroy(&coverage)
	case Stamp_Coverage_Drawn:
		delete(coverage.tiles)
		delete(coverage.clearance)
	}
	self^ = {}
}

// Identity of the subset of a `Terrain_Elevation` surface that overlaps one
// tile's sampled points, so adding or dropping distant terrain tiles does not
// invalidate unaffected tiles' cached ground heights.
//
// Compared with `tile_ground_stamp_equal`; free one with
// `tile_ground_stamp_destroy`.
@(private)
Tile_Ground_Stamp :: struct {
	unpack:            Dem_Unpack,
	exaggeration_bits: u32,
	valid_y_bits:      [2]u64,
	full_globe:        bool,
	coverage:          Stamp_Coverage, // Owned.
}

@(private, require_results)
tile_ground_stamp_equal :: proc(a, b: ^Tile_Ground_Stamp) -> bool {
	// Compared as values: through two pointers to one place, a NaN could equal itself.
	unpack_a, unpack_b := a.unpack, b.unpack
	return(
		unpack_a == unpack_b &&
		a.exaggeration_bits == b.exaggeration_bits &&
		a.valid_y_bits == b.valid_y_bits &&
		a.full_globe == b.full_globe &&
		stamp_coverage_equal(&a.coverage, &b.coverage) \
	)
}

@(private)
tile_ground_stamp_destroy :: proc(self: ^Tile_Ground_Stamp) {
	stamp_coverage_destroy(&self.coverage)
	self^ = {}
}

// A terrain tile as a frame drew it.
@(private)
Drawn_Tile :: struct {
	id:      Overscaled_Tile_ID,
	dem:     Maybe(Drawn_Dem), // Owned.
	// A resolved flat read rules out coarser clearance DEMs. A tile
	// still waiting for data has no such observation.
	flat_at: Maybe(u8),
	// Whether the frame drew it: all but the tile under the center that
	// the cover keeps undrawn (`Terrain_Cover.center`).
	drawn:   bool,
}

@(private = "file")
drawn_tile_destroy :: proc(self: ^Drawn_Tile) {
	if dem, ok := &self.dem.?; ok {
		drawn_dem_destroy(dem)
	}
	self^ = {}
}

// The terrain's tiles as a frame drew them, with the DEM data each read,
// sampled by the height rule the shaders follow, and the finest DEM data
// loaded, which the map's camera stands on and keeps its eye above, the
// same whichever camera drew the frame. It shares the DEM tiles' images, which
// don't change once shared.
//
// Outside the engine it is a read-only height lookup: through
// `Elevation`, or under a tile's points (`Tile_Ground`).
//
// The procs that make one return a strong `^Terrain_Elevation`: release it with
// `support.arc_release`. `&ground.elevation`, which the camera reads it
// through, shares the count. Crosses threads.
Terrain_Elevation :: struct {
	using arc:       support.Arc,
	elevation:       Elevation,
	// Unique identifier for this immutable terrain surface, used by placement
	// caches to detect ground changes without holding an extra reference.
	id:              u64,
	// Nearest the center first, then the tile under the center when none
	// drew there (`Terrain_Cover.center`).
	tiles:           [dynamic]Drawn_Tile, // Each owned.
	// The zoom levels of the drawn tiles, finest first.
	zooms:           [dynamic]u8,
	// Where each drawn tile is in `tiles`, the first of its world copies,
	// which all read the same DEM.
	index:           map[mln_style.Canonical_Tile_ID]int,
	// Where each drawn tile is in `tiles`, by its world copy.
	copies:          map[Unwrapped_Tile_ID]int,
	// Bounds standing samples, including the borders and clearance DEMs.
	height_limit:    f32,
	// `elevation_range`'s.
	range:           Maybe([2]f64),
	unpack:          Dem_Unpack,
	exaggeration:    f32,
	// How the map's lng/lat maps to the world square the tiles are in.
	world:           mln_style.World_Mapping, // Owned.
	// Whether the terrain cover is on the full globe (`projection_transition >= 1`),
	// where every drawn tile has wrap 0 and every world copy maps onto the same
	// sphere.
	full_globe:      bool,
	// The DEM tiles with data that the terrain's source held when this
	// ground was made, drawn or not, by their id (with image, dim, and
	// monotonic `image_id`), and their zoom levels, finest first.
	clearance:       map[mln_style.Canonical_Tile_ID]Terrain_Elevation_Clearance, // Each owned.
	clearance_zooms: [dynamic]u8,
}

// A DEM tile's bordered image, its pixels a side without the border, and the
// image's identity.
@(private)
Terrain_Elevation_Clearance :: struct {
	image:    ^mln_style.Shared_Premultiplied_Image, // Strong.
	size:     u32,
	image_id: u64,
}

// Destroys what it holds, but not the block.
terrain_elevation_destroy :: proc(self: ^Terrain_Elevation) {
	support.destroy_list(&self.tiles, drawn_tile_destroy)
	delete(self.zooms)
	delete(self.index)
	delete(self.copies)
	mln_style.world_mapping_destroy(&self.world)
	for _, held in self.clearance {
		support.arc_release(held.image)
	}
	delete(self.clearance)
	delete(self.clearance_zooms)
}

// Writes how many tiles it has, and how their DEM decodes and is raised, for
// debugging.
terrain_elevation_debug_format :: proc(b: ^strings.Builder, self: ^Terrain_Elevation) {
	fmt.sbprintf(b, "TerrainElevation {{ tiles: %d, unpack: DemUnpack {{ weights: [", len(self.tiles))
	for weight, i in self.unpack.weights {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		support.write_rust_debug_f32(b, weight)
	}
	strings.write_string(b, "], base: ")
	support.write_rust_debug_f32(b, self.unpack.base)
	strings.write_string(b, ", scale: ")
	support.write_rust_debug_f32(b, self.unpack.scale)
	strings.write_string(b, " }, exaggeration: ")
	support.write_rust_debug_f32(b, self.exaggeration)
	strings.write_string(b, ", .. }")
}

// The lowest and highest heights of `tile`, in meters raised by
// `exaggeration`; 0 and 0 for a tile drawn flat.
@(private = "file", require_results)
tile_elevation_range :: proc(tile: ^Drawn_Tile, exaggeration: f32) -> (low, high: f64) {
	dem, ok := &tile.dem.?
	if !ok {
		return 0.0, 0.0
	}
	min_, max_ := f64(dem.min * exaggeration), f64(dem.max * exaggeration)
	return support.min_num(min_, max_), support.max_num(min_, max_)
}

// The part of the tile `id` in the world box from `qx0`, `qy0` to `qx1`,
// `qy1`, from 0 to 1 across the tile; `ok` is false where none is.
@(private = "file", require_results)
drawn_tile_overlap_uv :: proc(
	id: Overscaled_Tile_ID,
	full_globe: bool,
	qx0, qy0, qx1, qy1: f64,
) -> (
	u0, v0, u1, v1: f64,
	ok: bool,
) {
	dx0, dy0, dx1, dy1 := tile_world_bounds(id)
	if dy0 > qy1 || dy1 < qy0 {
		return
	}
	ix0, ix1: f64
	if full_globe {
		if qx1 - qx0 >= 1.0 {
			ix0, ix1 = dx0, dx1
		} else {
			c0 := support.floor(qx0)
			c1 := support.floor(qx1)
			overlaps0 := dx0 + c0 <= qx1 && dx1 + c0 >= qx0
			a0, a1 := support.max_num(dx0 + c0, qx0) - c0, support.min_num(dx1 + c0, qx1) - c0
			overlaps1 := c1 != c0 && dx0 + c1 <= qx1 && dx1 + c1 >= qx0
			b0, b1 := support.max_num(dx0 + c1, qx0) - c1, support.min_num(dx1 + c1, qx1) - c1
			switch {
			case overlaps0 && overlaps1:
				ix0, ix1 = support.min_num(a0, b0), support.max_num(a1, b1)
			case overlaps0:
				ix0, ix1 = a0, a1
			case overlaps1:
				ix0, ix1 = b0, b1
			case:
				return
			}
		}
	} else if dx0 <= qx1 && dx1 >= qx0 {
		ix0, ix1 = support.max_num(dx0, qx0), support.min_num(dx1, qx1)
	} else {
		return
	}
	span := dx1 - dx0
	u0 = support.clamp_nan((ix0 - dx0) / span, 0.0, 1.0)
	u1 = support.clamp_nan((ix1 - dx0) / span, 0.0, 1.0)
	v0 = support.clamp_nan((support.max_num(dy0, qy0) - dy0) / span, 0.0, 1.0)
	v1 = support.clamp_nan((support.min_num(dy1, qy1) - dy0) / span, 0.0, 1.0)
	return u0, v0, u1, v1, true
}

@(private = "file", require_results)
drawn_tile_overlaps_box :: proc(id: Overscaled_Tile_ID, full_globe: bool, qx0, qy0, qx1, qy1: f64) -> bool {
	_, _, _, _, overlaps := drawn_tile_overlap_uv(id, full_globe, qx0, qy0, qx1, qy1)
	return overlaps
}

// Whether `dem` maps `tile` to its canonical sub-rectangle inside `dem.id`.
@(private = "file", require_results)
is_canonical_dem_coords :: proc(tile: mln_style.Canonical_Tile_ID, dem: ^Drawn_Dem) -> bool {
	dem_id := dem.id.canonical
	if tile.z < dem_id.z {
		return false
	}
	dz := tile.z - dem_id.z
	if dz >= 32 {
		return false
	}
	scale := 1.0 / f32(u32(1) << dz)
	mask := (u32(1) << dz) - 1
	expected := Dem_Coords {
		scale  = scale,
		offset = {f32(tile.x & mask) * scale, f32(tile.y & mask) * scale},
	}
	return (tile.x >> dz) == dem_id.x && (tile.y >> dz) == dem_id.y && dem.coords == expected
}

// World-square bounds of a tile in its world copy.
@(private = "file", require_results)
tile_world_bounds :: proc(id: Overscaled_Tile_ID) -> (x0, y0, x1, y1: f64) {
	dtiles := f64(u64(1) << id.canonical.z)
	x0 = f64(id.wrap) + f64(id.canonical.x) / dtiles
	x1 = f64(id.wrap) + (f64(id.canonical.x) + 1.0) / dtiles
	y0 = f64(id.canonical.y) / dtiles
	y1 = (f64(id.canonical.y) + 1.0) / dtiles
	return x0, y0, x1, y1
}

// Whether `x`, `y` falls in the tile box from `dx0`, `dy0` to `dx1`, `dy1` under
// `terrain_elevation_drawn_tile_at`'s half-open rule (closed on the bottom
// edge of the world `y == 1.0`).
@(private = "file", require_results)
tile_box_contains :: proc(dx0, dy0, dx1, dy1, x, y: f64) -> bool {
	return dx0 <= x && x < dx1 && dy0 <= y && (y < dy1 || (y == 1.0 && dy1 == 1.0))
}

// Conservative min/max exaggerated elevation across every DEM texel that
// bilinear sampling over `uv` in `[u0..=u1, v0..=v1]` can touch. `ok` is
// false when the sub-rectangle exceeds the per-tile scan cap so callers fall
// back to the precomputed tile-wide `dem.min` and `dem.max`.
@(private = "file", require_results)
dem_subrect_range :: proc(
	dem: ^Drawn_Dem,
	unpack: Dem_Unpack,
	exaggeration: f32,
	u0, v0, u1, v1: f64,
) -> (
	low, high: f64,
	ok: bool,
) {
	MAX_SCAN_TEXELS :: 2048

	unpack := unpack
	dim := f64(dem.dim)
	stride := int(dem.dim) + 2 * int(DEM_DATA_BORDER)
	last_f := f64(stride - 1)
	scale := f64(dem.coords.scale)
	ox := f64(dem.coords.offset[0])
	oy := f64(dem.coords.offset[1])

	// Match `sample`: `coord = (uv * scale + offset) * dim + 1.5`,
	// touching integer texels `floor(coord)` and `floor(coord) + 1`.
	cx0 := (u0 * scale + ox) * dim + 1.5
	cx1 := (u1 * scale + ox) * dim + 1.5
	cy0 := (v0 * scale + oy) * dim + 1.5
	cy1 := (v1 * scale + oy) * dim + 1.5

	tx0 := support.saturating_cast(int, support.clamp_nan(support.floor(cx0), 0.0, last_f))
	tx1 := support.saturating_cast(int, support.clamp_nan(support.floor(cx1) + 1.0, 0.0, last_f))
	ty0 := support.saturating_cast(int, support.clamp_nan(support.floor(cy0), 0.0, last_f))
	ty1 := support.saturating_cast(int, support.clamp_nan(support.floor(cy1) + 1.0, 0.0, last_f))

	count, overflow := intrinsics.overflow_mul(tx1 - tx0 + 1, ty1 - ty0 + 1)
	data := dem.image.premultiplied_image.data[:]
	if overflow || count > MAX_SCAN_TEXELS || len(data) < stride * stride * 4 {
		return
	}

	lo := math.INF_F32
	hi := math.NEG_INF_F32
	for y in ty0 ..= ty1 {
		row := y * stride
		for x in tx0 ..= tx1 {
			start := (row + x) * 4
			texel := [4]u8{data[start], data[start + 1], data[start + 2], data[start + 3]}
			h := dem_unpack_decode(&unpack, texel) * exaggeration
			lo = support.min_num(lo, h)
			hi = support.max_num(hi, h)
		}
	}
	if support.is_finite(lo) && support.is_finite(hi) {
		return f64(lo), f64(hi), true
	}
	return
}

// The DEM that a tile of `cover` bound, as `dem`, the terrain source's tiles
// (nil where there are none), hold it. It holds a reference of its own to the
// image; free it with `drawn_dem_destroy`.
@(private = "file", require_results)
drawn_dem :: proc(dem: ^Source_Tiles, bound: Maybe(Terrain_Tile_Dem)) -> Maybe(Drawn_Dem) {
	read, ok := bound.?
	if !ok || dem == nil {
		return nil
	}
	tile := source_tiles_tile(dem, read.tile_id)
	if tile == nil {
		return nil
	}
	contents := dem_contents(tile)
	if contents == nil {
		return nil
	}
	data := &contents.dem
	dim, fits := support.try_int_cast(u32, data.dim)
	if !fits {
		return nil
	}
	min_, max_ := dem_data_range(data)
	return Drawn_Dem {
		id = read.tile_id,
		image = support.arc_clone(data.image),
		image_id = data.image_id,
		dim = dim,
		coords = read.coords,
		min = min_,
		max = max_,
	}
}

// The ground of the tiles of `cover`, as they bound their DEM from `dem`, the
// terrain source's tiles (nil where there are none), decoded by `unpack` and
// raised by `exaggeration`. A strong reference from `allocator`; release it
// with `support.arc_release`.
@(private, require_results)
terrain_elevation_create :: proc(
	cover: ^Terrain_Cover,
	dem: ^Source_Tiles,
	unpack: Dem_Unpack,
	exaggeration: f32,
	allocator := context.allocator,
) -> ^Terrain_Elevation {
	drawn_tile :: proc(tile: ^Terrain_Tile, dem: ^Source_Tiles, drawn: bool) -> Drawn_Tile {
		data := drawn_dem(dem, tile.dem)
		flat_at: Maybe(u8)
		if read, ok := tile.dem.?; ok && data == nil {
			flat_at = read.tile_id.canonical.z
		}
		return {id = tile.id, dem = data, flat_at = flat_at, drawn = drawn}
	}
	tiles := make([dynamic]Drawn_Tile, 0, len(cover.tiles) + 1, allocator)
	for &tile in cover.tiles {
		append(&tiles, drawn_tile(&tile, dem, true))
	}
	if center, ok := &cover.center.?; ok {
		append(&tiles, drawn_tile(center, dem, false))
	}
	world := mln_style.world_mapping_clone(&cover.world)
	return terrain_elevation_of_drawn(tiles, unpack, exaggeration, world, cover.full_globe, allocator)
}

when FEATURE_BENCH {
	// The ground of a frame that drew `tile` alone, over `dem`, the DEM
	// of `dem_id`, the tile or one of its ancestors, raised by
	// `exaggeration`. A strong reference from `allocator`; release it with
	// `support.arc_release`.
	@(private, require_results)
	terrain_elevation_of_tile :: proc(
		tile: Overscaled_Tile_ID,
		dem_id: Overscaled_Tile_ID,
		dem: ^DEM_Data,
		exaggeration: f32,
		allocator := context.allocator,
	) -> ^Terrain_Elevation {
		min_, max_ := dem_data_range(dem)
		image := support.arc_clone(dem.image)
		dim, _ := support.try_int_cast(u32, dem.dim) // 0 where it doesn't fit.
		dz := intrinsics.saturating_sub(tile.canonical.z, dem_id.canonical.z)
		count, mask := f32(u32(1) << dz), (u32(1) << dz) - 1
		place := [2]f32{f32(tile.canonical.x & mask), f32(tile.canonical.y & mask)}
		dem_tile := Drawn_Dem {
			id = overscaled_tile_id_data_id(dem_id),
			image = image,
			image_id = dem.image_id,
			dim = dim,
			coords = {scale = 1.0 / count, offset = place / count},
			min = min_,
			max = max_,
		}
		tiles := make([dynamic]Drawn_Tile, 0, 1, allocator)
		append(&tiles, Drawn_Tile{id = tile, dem = dem_tile, drawn = true})
		unpack := dem_unpack_of(dem.encoding)
		ground := terrain_elevation_of_drawn(tiles, unpack, exaggeration, {}, false, allocator)
		ground.height_limit = dem_data_height_limit(dem) * abs(exaggeration)
		return ground
	}
}

// `range` widened to hold `low` and `high`, or the two alone where it is nil.
@(private = "file", require_results)
widened_range :: proc(range: Maybe([2]f64), low, high: f64) -> Maybe([2]f64) {
	if so_far, ok := range.?; ok {
		return [2]f64{support.min_num(so_far[0], low), support.max_num(so_far[1], high)}
	}
	return [2]f64{low, high}
}

// Sorts zoom levels, the finest first.
@(private = "file")
sort_finest_first :: proc(zooms: []u8) {
	mln_style.sort_by(zooms, proc(a, b: ^u8) -> slice.Ordering {return slice.cmp(b^, a^)})
}

// The next ground's id.
@(private = "file")
next_ground_id: u64 = 1 // atomic

// The ground of `tiles`, nearest the center first, decoded by `unpack`
// and raised by `exaggeration`, in the world square of `world`. Takes
// ownership of `tiles` and `world`. A strong reference from `allocator`;
// release it with `support.arc_release`.
@(private, require_results)
terrain_elevation_of_drawn :: proc(
	tiles: [dynamic]Drawn_Tile,
	unpack: Dem_Unpack,
	exaggeration: f32,
	world: mln_style.World_Mapping,
	full_globe: bool,
	allocator := context.allocator,
) -> ^Terrain_Elevation {
	tiles := tiles
	index := make(map[mln_style.Canonical_Tile_ID]int, allocator)
	copies := make(map[Unwrapped_Tile_ID]int, allocator)
	zooms := make([dynamic]u8, allocator)
	range: Maybe([2]f64)
	for &tile, at in tiles {
		if !tile.drawn {
			continue
		}
		if tile.id.canonical not_in index {
			index[tile.id.canonical] = at
		}
		copies[overscaled_tile_id_to_unwrapped(tile.id)] = at
		if !slice.contains(zooms[:], tile.id.canonical.z) {
			append(&zooms, tile.id.canonical.z)
		}
		min_, max_ := tile_elevation_range(&tile, exaggeration)
		range = widened_range(range, min_, max_)
	}
	sort_finest_first(zooms[:])
	id := sync.atomic_add_explicit(&next_ground_id, 1, .Relaxed)
	self := support.arc_create(
		Terrain_Elevation {
			id = id,
			tiles = tiles,
			zooms = zooms,
			index = index,
			copies = copies,
			range = range,
			unpack = unpack,
			exaggeration = exaggeration,
			world = world,
			full_globe = full_globe,
			clearance = make(map[mln_style.Canonical_Tile_ID]Terrain_Elevation_Clearance, allocator),
			clearance_zooms = make([dynamic]u8, allocator),
		},
		terrain_elevation_destroy,
		allocator,
	)
	self.elevation = {
		owner  = &self.arc,
		vtable = &terrain_elevation_vtable,
	}
	return self
}

// Conservative exaggerated elevation bounds in meters across the
// portions of all drawn terrain tiles intersecting the normalized
// world-square box `[min_x..=max_x, min_y..=max_y]`; `ok` is false if no drawn
// tile overlaps.
//
// When a coarse DEM tile only partially overlaps the box (for example a
// zoomed-in viewport inside a low-zoom DEM tile), scans the exact DEM
// texels covering the clipped overlap so bounds stay tight without missing
// intervening hills.
@(private, require_results)
terrain_elevation_range_in_world_box :: proc(
	self: ^Terrain_Elevation,
	min_x, min_y, max_x, max_y: f64,
) -> (
	low, high: f64,
	ok: bool,
) {
	qy0 := support.clamp_nan(min_y, 0.0, 1.0)
	qy1 := support.clamp_nan(max_y, 0.0, 1.0)
	range: Maybe([2]f64)
	for &drawn in self.tiles {
		if !drawn.drawn {
			continue
		}
		u0, v0, u1, v1 := drawn_tile_overlap_uv(drawn.id, self.full_globe, min_x, qy0, max_x, qy1) or_continue
		min_, max_: f64
		if dem, has_dem := &drawn.dem.?; has_dem {
			scanned := false
			if !(u0 <= 0.0 && u1 >= 1.0 && v0 <= 0.0 && v1 >= 1.0) {
				min_, max_, scanned = dem_subrect_range(dem, self.unpack, self.exaggeration, u0, v0, u1, v1)
			}
			if !scanned {
				min_, max_ = tile_elevation_range(&drawn, self.exaggeration)
			}
		}
		range = widened_range(range, min_, max_)
	}
	found := range.? or_return
	return found[0], found[1], true
}

// World-square bounds for inclusive tile-unit `bounds` inside `tile`, with `y`
// clamped to `[0.0, 1.0]`.
@(private = "file", require_results)
terrain_elevation_query_world_box :: proc(tile: Unwrapped_Tile_ID, bounds: [2][2]i16) -> (qx0, qy0, qx1, qy1: f64) {
	tiles := f64(u64(1) << tile.canonical.z)
	extent := f64(mln_style.EXTENT)
	low, high := bounds[0], bounds[1]
	qx0 = f64(tile.wrap) + (f64(tile.canonical.x) + f64(low.x) / extent) / tiles
	qx1 = f64(tile.wrap) + (f64(tile.canonical.x) + f64(high.x) / extent) / tiles
	qy0 = support.clamp_nan((f64(tile.canonical.y) + f64(low.y) / extent) / tiles, 0.0, 1.0)
	qy1 = support.clamp_nan((f64(tile.canonical.y) + f64(high.y) / extent) / tiles, 0.0, 1.0)
	return qx0, qy0, qx1, qy1
}

// Builds the minimal canonical `Surface_Grid` over the closed world box
// `[qx0, qx1] × [qy0, qy1]` from `matched` (falling back to loaded
// `clearance` DEMs for points outside the drawn terrain frustum),
// with `ok` false on full-globe wrap or if any covering tile uses
// non-canonical DEM coordinates. Returns memory from `allocator`; free it with
// `surface_grid_destroy`.
@(private = "file", require_results)
terrain_elevation_build_surface_grid :: proc(
	self: ^Terrain_Elevation,
	matched: []int,
	qx0, qy0, qx1, qy1: f64,
	allocator := context.allocator,
) -> (
	surface: Surface_Grid,
	ok: bool,
) {
	MAX_SURFACE_GRID_CELLS :: 1024
	Matched_Tile :: struct {
		idx: int,
		z:   u8,
		dx0: f64,
		dy0: f64,
		dx1: f64,
		dy1: f64,
	}
	// Adds `at` to `breaks` if it is inside the box from `q0` to `q1`.
	add_break :: proc(breaks: ^[dynamic]f64, at, q0, q1: f64) {
		if at > q0 && at < q1 {
			append(breaks, at)
		}
	}
	sort_breaks :: proc(breaks: ^[dynamic]f64) {
		mln_style.sort_by(breaks[:], proc(a, b: ^f64) -> slice.Ordering {return support.total_cmp(a^, b^)})
		resize(breaks, len(slice.unique(breaks[:])))
	}
	if self.full_globe || qx0 > qx1 || qy0 > qy1 {
		return
	}
	rects := make([dynamic]Matched_Tile, 0, len(matched), context.temp_allocator)
	xs := make([dynamic]f64, 0, 16, context.temp_allocator)
	ys := make([dynamic]f64, 0, 16, context.temp_allocator)
	append(&xs, qx0)
	if qx1 != qx0 {
		append(&xs, qx1)
	}
	append(&ys, qy0)
	if qy1 != qy0 {
		append(&ys, qy1)
	}
	for idx in matched {
		id := self.tiles[idx].id
		dx0, dy0, dx1, dy1 := tile_world_bounds(id)
		append(&rects, Matched_Tile{idx = idx, z = id.canonical.z, dx0 = dx0, dy0 = dy0, dx1 = dx1, dy1 = dy1})
		add_break(&xs, dx0, qx0, qx1)
		add_break(&xs, dx1, qx0, qx1)
		add_break(&ys, dy0, qy0, qy1)
		add_break(&ys, dy1, qy0, qy1)
	}
	valid := mln_style.world_mapping_valid_world_box(&self.world)
	wraps := mln_style.world_mapping_wraps(&self.world)
	if !wraps {
		add_break(&xs, valid.min.x, qx0, qx1)
		add_break(&xs, valid.max.x, qx0, qx1)
	}
	// Include boundaries of loaded clearance DEMs that overlap the queried
	// box so uncovered frustum corners resolve across DEM seams without
	// enumerating unloaded tiles at fine DEM zooms.
	if len(self.clearance) > 0 {
		copy_first := support.saturating_cast(i64, support.floor(qx0))
		copy_last := support.saturating_cast(i64, support.floor(qx1))
		if intrinsics.saturating_sub(copy_last, copy_first) > 2 {
			return
		}
		for cid in self.clearance {
			cx0, cy0, cx1, cy1 := tile_world_bounds(overscaled_tile_id_make(cid.z, 0, cid))
			if cy0 > qy1 || cy1 < qy0 {
				continue
			}
			overlaps_x := false
			for copy_ in copy_first ..= copy_last {
				dx0 := f64(copy_) + cx0
				dx1 := f64(copy_) + cx1
				if dx0 > qx1 || dx1 < qx0 {
					continue
				}
				overlaps_x = true
				add_break(&xs, dx0, qx0, qx1)
				add_break(&xs, dx1, qx0, qx1)
			}
			if overlaps_x {
				add_break(&ys, cy0, qy0, qy1)
				add_break(&ys, cy1, qy0, qy1)
			}
		}
	}
	sort_breaks(&xs)
	sort_breaks(&ys)

	cols := len(xs)
	rows := len(ys)
	if cells, overflow := intrinsics.overflow_mul(rows, cols); overflow || cells > MAX_SURFACE_GRID_CELLS {
		return
	}
	grid := make([dynamic]Cell_Surface, 0, rows * cols, context.temp_allocator)
	for y in ys {
		for x in xs {
			best: ^Matched_Tile
			for &rect in rects {
				if tile_box_contains(rect.dx0, rect.dy0, rect.dx1, rect.dy1, x, y) &&
				   (best == nil || rect.z > best.z) {
					best = &rect
				}
			}
			cell: Cell_Surface = Cell_Surface_Uncovered{}
			if best == nil {
				if wraps || (valid.min.x <= x && x < valid.max.x) {
					if id, _, _, image_id, found := terrain_elevation_finest_clearance_dem(self, {x, y}); found {
						cell = Cell_Surface_Dem{data_tile_id_make(id.z, id), image_id}
					}
				}
			} else {
				drawn := &self.tiles[best.idx]
				if dem, has_dem := &drawn.dem.?; has_dem {
					if !is_canonical_dem_coords(drawn.id.canonical, dem) {
						return
					}
					cell = Cell_Surface_Dem{dem.id, dem.image_id}
				} else {
					cell = Cell_Surface_Flat{}
				}
			}
			append(&grid, cell)
		}
	}

	// Drop redundant interior X breakpoints where adjacent columns match across all rows.
	kept_cols := make([dynamic]int, 0, cols, context.temp_allocator)
	append(&kept_cols, 0)
	for c_ in 1 ..< cols {
		prev := kept_cols[len(kept_cols) - 1]
		for r in 0 ..< rows {
			if grid[r * cols + c_] != grid[r * cols + prev] {
				append(&kept_cols, c_)
				break
			}
		}
	}
	// Drop redundant interior Y breakpoints where adjacent rows match across all kept columns.
	kept_rows := make([dynamic]int, 0, rows, context.temp_allocator)
	append(&kept_rows, 0)
	for r in 1 ..< rows {
		prev := kept_rows[len(kept_rows) - 1]
		for c_ in kept_cols {
			if grid[r * cols + c_] != grid[prev * cols + c_] {
				append(&kept_rows, r)
				break
			}
		}
	}

	kept := Surface_Grid {
		xs    = make([dynamic]u64, 0, len(kept_cols), allocator),
		ys    = make([dynamic]u64, 0, len(kept_rows), allocator),
		cells = make([dynamic]Cell_Surface, 0, len(kept_rows) * len(kept_cols), allocator),
	}
	for r in kept_rows {
		for c_ in kept_cols {
			append(&kept.cells, grid[r * cols + c_])
		}
	}
	for c_ in kept_cols {
		append(&kept.xs, transmute(u64)xs[c_])
	}
	for r in kept_rows {
		append(&kept.ys, transmute(u64)ys[r])
	}
	return kept, true
}

// Identity of the drawn terrain tiles overlapping the inclusive tile-unit
// bounding box `bounds` inside `tile`. Returns memory from `allocator`; free
// it with `tile_ground_stamp_destroy`.
@(private, require_results)
terrain_elevation_tile_stamp :: proc(
	self: ^Terrain_Elevation,
	tile: Unwrapped_Tile_ID,
	bounds: [2][2]i16,
	allocator := context.allocator,
) -> Tile_Ground_Stamp {
	qx0, qy0, qx1, qy1 := terrain_elevation_query_world_box(tile, bounds)

	matched_indices := make([dynamic]int, 0, 8, context.temp_allocator)
	for drawn, idx in self.tiles {
		if drawn.drawn && drawn_tile_overlaps_box(drawn.id, self.full_globe, qx0, qy0, qx1, qy1) {
			append(&matched_indices, idx)
		}
	}
	coverage: Stamp_Coverage
	grid, has_grid := terrain_elevation_build_surface_grid(self, matched_indices[:], qx0, qy0, qx1, qy1, allocator)
	if has_grid {
		coverage = grid
	} else {
		matched := make([dynamic]Drawn_Tile_Stamp, 0, len(matched_indices), allocator)
		for idx in matched_indices {
			drawn := &self.tiles[idx]
			dem: Maybe(Drawn_Tile_Stamp_Dem)
			if d, ok := &drawn.dem.?; ok {
				dem = Drawn_Tile_Stamp_Dem{d.id, d.coords, d.image_id}
			}
			append(&matched, Drawn_Tile_Stamp{tile = drawn.id, dem = dem})
		}
		mln_style.sort_by(matched[:], proc(a, b: ^Drawn_Tile_Stamp) -> slice.Ordering {
			return overscaled_tile_id_cmp(a.tile, b.tile)
		})
		clearance := make([dynamic]Stamp_Coverage_Drawn_Clearance, allocator)
		for cid, held in self.clearance {
			if drawn_tile_overlaps_box(overscaled_tile_id_make(cid.z, 0, cid), true, qx0, qy0, qx1, qy1) {
				append(&clearance, Stamp_Coverage_Drawn_Clearance{cid, held.image_id})
			}
		}
		mln_style.sort_by(clearance[:], proc(a, b: ^Stamp_Coverage_Drawn_Clearance) -> slice.Ordering {
			return mln_style.canonical_tile_id_cmp(a.tile_id, b.tile_id)
		})
		coverage = Stamp_Coverage_Drawn {
			tiles     = matched,
			clearance = clearance,
		}
	}
	valid := mln_style.world_mapping_valid_world_box(&self.world)
	return {
		unpack = self.unpack,
		exaggeration_bits = transmute(u32)self.exaggeration,
		valid_y_bits = {transmute(u64)valid.min.y, transmute(u64)valid.max.y},
		full_globe = self.full_globe,
		coverage = coverage,
	}
}

// This ground, with the DEM tiles with data that `dem`, the terrain source's
// tiles (nil where there are none), holds, drawn or not, for
// `elevation_clearance_at` and frustum-edge standing lookups. Takes over the
// reference `self`, which must be the only one, and returns it.
@(private, require_results)
terrain_elevation_with_clearance :: proc(self: ^Terrain_Elevation, dem: ^Source_Tiles) -> ^Terrain_Elevation {
	if dem != nil {
		for &slot in source_tiles_slots(dem) {
			contents := dem_contents(&slot.tile)
			if contents == nil {
				continue
			}
			data := &contents.dem
			dim := support.try_int_cast(u32, data.dim) or_continue
			id := slot.tile.id.canonical
			height_limit := dem_data_height_limit(data) * abs(self.exaggeration)
			self.height_limit = support.max_num(self.height_limit, height_limit)
			if id not_in self.clearance {
				self.clearance[id] = {support.arc_clone(data.image), dim, data.image_id}
			}
			if !slice.contains(self.clearance_zooms[:], id.z) {
				append(&self.clearance_zooms, id.z)
			}
		}
	}
	sort_finest_first(self.clearance_zooms[:])
	return self
}

// The finest loaded DEM tile in `clearance` covering `world`. `image` is
// borrowed: valid while `self` lives.
@(private = "file", require_results)
terrain_elevation_finest_clearance_dem :: proc(
	self: ^Terrain_Elevation,
	world: [2]f64,
) -> (
	id: mln_style.Canonical_Tile_ID,
	image: ^mln_style.Premultiplied_Image,
	dim: u32,
	image_id: u64,
	ok: bool,
) {
	if !support.is_finite(world.x) || len(self.clearance_zooms) == 0 {
		return
	}
	_, x := world_copy(world.x)
	y := support.clamp_nan(world.y, 0.0, 1.0)
	for z in self.clearance_zooms {
		tiles := u64(1) << z
		tiles_f := f64(tiles)
		max_coord := f64(tiles - 1)
		column := support.min_num(support.floor(x * tiles_f), max_coord)
		row := support.min_num(support.floor(y * tiles_f), max_coord)
		// Not `canonical_tile_id_make`, which asserts a zoom of at most 32: a
		// source's can be past it.
		tile_id := mln_style.Canonical_Tile_ID {
			z = z,
			x = support.saturating_cast(u32, column),
			y = support.saturating_cast(u32, row),
		}
		held := self.clearance[tile_id] or_continue
		return tile_id, &held.image.premultiplied_image, held.size, held.image_id, true
	}
	return
}

// The finest observation at this point, including flat ground.
@(private = "file", require_results)
terrain_elevation_finest_height :: proc(self: ^Terrain_Elevation, world: [2]f64) -> (height: f64, ok: bool) {
	flat_at: Maybe(u8)
	if tile, _, found := terrain_elevation_tile_at_world(self, world); found {
		flat_at = tile.flat_at
	}
	flat_zoom, is_flat := flat_at.?
	id, image, dim, _, found := terrain_elevation_finest_clearance_dem(self, world)
	if !found {
		if is_flat {
			return 0.0, true
		}
		return
	}
	if is_flat && flat_zoom >= id.z {
		return 0.0, true
	}
	place := place_in(id, world) or_return
	uv := ([2]f32)(place)
	return dem_height(image, dim, DEM_COORDS_OWN, uv, self.unpack, self.exaggeration), true
}

// The ground height a standing feature reads at `world`: the drawn
// terrain tile's height when drawn there, otherwise the finest loaded
// clearance DEM so buffer points in frustum-culled neighbor tiles don't
// drop to sea level.
@(private = "file", require_results)
terrain_elevation_standing_surface_at :: proc(self: ^Terrain_Elevation, world: [2]f64) -> (height: f64, ok: bool) {
	valid := mln_style.world_mapping_valid_world_box(&self.world)
	if !(valid.min.y <= world.y && world.y <= valid.max.y) {
		return
	}
	if tile, uv, found := terrain_elevation_drawn_tile_at(self, world, !self.full_globe); found {
		return terrain_elevation_height_of(self, tile, uv), true
	}
	if !mln_style.world_mapping_wraps(&self.world) && !(valid.min.x <= world.x && world.x < valid.max.x) {
		return
	}
	return terrain_elevation_finest_height(self, world)
}

// Whether `other` is the same ground: the same tiles, drawn or kept
// under the center, reading the same DEM images in the same places,
// decoded and raised alike.
@(private, require_results)
terrain_elevation_draws_as :: proc(self: ^Terrain_Elevation, other: ^Terrain_Elevation) -> bool {
	// A DEM image this holds can't be freed and its address reused, and
	// one that changes after it is shared is copied first, so equal
	// addresses are equal images.
	same_dem :: proc(a, b: ^Drawn_Dem) -> bool {
		// Compared as values: through two pointers to one place, a NaN could equal itself.
		coords_a, coords_b := a.coords, b.coords
		return a.id == b.id && coords_a == coords_b && a.image == b.image
	}
	same_tile :: proc(a, b: ^Drawn_Tile) -> bool {
		if a.id != b.id || a.drawn != b.drawn || a.flat_at != b.flat_at {
			return false
		}
		dem_a, has_a := &a.dem.?
		dem_b, has_b := &b.dem.?
		if has_a && has_b {
			return same_dem(dem_a, dem_b)
		}
		return has_a == has_b
	}
	// Compared as values, as the DEMs' places are.
	unpack, other_unpack := self.unpack, other.unpack
	exaggeration, other_exaggeration := self.exaggeration, other.exaggeration
	if unpack != other_unpack ||
	   exaggeration != other_exaggeration ||
	   !mln_style.world_mapping_equal(self.world, other.world) ||
	   self.full_globe != other.full_globe ||
	   len(self.tiles) != len(other.tiles) {
		return false
	}
	for &tile, i in self.tiles {
		if !same_tile(&tile, &other.tiles[i]) {
			return false
		}
	}
	return true
}

// The drawn tile at `world`, a Web Mercator point at zoom 0 whose y is
// within the world, and where in it, from 0 to 1 across, y down: the
// finest that has it (`place_in`'s, which puts a point on an edge
// between tiles in one of them). In `world`'s copy (`in_copy`), else in
// any copy: every world copy of a tile reads the same DEM. `tile` is borrowed:
// valid while `self` lives.
@(private = "file", require_results)
terrain_elevation_drawn_tile_at :: proc(
	self: ^Terrain_Elevation,
	world: [2]f64,
	in_copy: bool,
) -> (
	tile: ^Drawn_Tile,
	uv: [2]f32,
	ok: bool,
) {
	if !support.is_finite(world.x) {
		return
	}
	copy_, x := world_copy(world.x)
	// No tile is in a copy past the range of the wraps.
	wrap: i16
	if in_copy {
		wrap = support.try_int_cast(i16, support.saturating_cast(i64, copy_)) or_return
	}
	for z in self.zooms {
		tiles := f64(u64(1) << z)
		u, v := x * tiles, world.y * tiles
		// The world's bottom edge is in the last row's tiles.
		column, row := support.floor(u), support.min_num(support.floor(v), tiles - 1.0)
		canonical := mln_style.canonical_tile_id_make(
			z,
			support.saturating_cast(u32, column),
			support.saturating_cast(u32, row),
		)
		at: int
		if in_copy {
			at = self.copies[Unwrapped_Tile_ID{wrap, canonical}] or_continue
		} else {
			at = self.index[canonical] or_continue
		}
		return &self.tiles[at], {f32(u - column), f32(v - row)}, true
	}
	return
}

// The tile at `location`, and where in it: a drawn one, else the tile
// the cover keeps under the center. A world that doesn't wrap has no
// copies, and no ground outside its square. `tile` is borrowed: valid while
// `self` lives.
@(private = "file", require_results)
terrain_elevation_tile_at_location :: proc(
	self: ^Terrain_Elevation,
	location: mln_style.Lat_Lng,
) -> (
	tile: ^Drawn_Tile,
	uv: [2]f32,
	ok: bool,
) {
	location := location
	world := mln_style.world_mapping_world_from_lat_lng(&self.world, &location)
	valid := mln_style.world_mapping_valid_world_box(&self.world)
	if (!mln_style.world_mapping_wraps(&self.world) && !(valid.min.x <= world.x && world.x < valid.max.x)) ||
	   !(valid.min.y <= world.y && world.y <= valid.max.y) {
		return
	}
	return terrain_elevation_tile_at_world(self, {world.x, support.clamp_nan(world.y, valid.min.y, valid.max.y)})
}

@(private = "file", require_results)
terrain_elevation_tile_at_world :: proc(
	self: ^Terrain_Elevation,
	world: [2]f64,
) -> (
	tile: ^Drawn_Tile,
	uv: [2]f32,
	ok: bool,
) {
	tile, uv, ok = terrain_elevation_drawn_tile_at(self, world, false)
	if ok || len(self.tiles) == 0 {
		return
	}
	center := &self.tiles[len(self.tiles) - 1]
	if center.drawn {
		return
	}
	place := place_in(center.id.canonical, world) or_return
	return center, ([2]f32)(place), true
}

when ODIN_TEST {
	// `elevation_at` and `elevation_min_at` as the tiles, scanned in
	// order, give them, which the index must agree with.
	@(private, require_results)
	terrain_elevation_scanned :: proc(
		self: ^Terrain_Elevation,
		location: mln_style.Lat_Lng,
	) -> (
		at, min_at: Maybe(f64),
	) {
		location := location
		world := mln_style.world_mapping_world_from_lat_lng(&self.world, &location)
		for &tile in self.tiles {
			place := place_in(tile.id.canonical, world) or_continue
			uv := ([2]f32)(place)
			return terrain_elevation_height_of(self, &tile, uv), terrain_elevation_min_of(self, &tile)
		}
		return nil, nil
	}

	// `elevation_surface_at` as the drawn tiles of `world`'s copy,
	// scanned in order, give it, which the index must agree with.
	@(private, require_results)
	terrain_elevation_scanned_surface :: proc(self: ^Terrain_Elevation, world: [2]f64) -> (height: f64, ok: bool) {
		copy_, _ := world_copy(world.x)
		for &tile in self.tiles {
			if !(tile.drawn && (self.full_globe || f64(tile.id.wrap) == copy_)) {
				continue
			}
			place := place_in(tile.id.canonical, world) or_continue
			return terrain_elevation_height_of(self, &tile, ([2]f32)(place)), true
		}
		return
	}
}

// The height `tile` draws at `uv`: its DEM's, or sea level where it
// draws flat.
@(private = "file", require_results)
terrain_elevation_height_of :: proc(self: ^Terrain_Elevation, tile: ^Drawn_Tile, uv: [2]f32) -> f64 {
	if dem, ok := &tile.dem.?; ok {
		return terrain_elevation_height(self, dem, uv)
	}
	return 0.0
}

// The lowest height of the DEM `tile` reads, 0 for none.
@(private = "file", require_results)
terrain_elevation_min_of :: proc(self: ^Terrain_Elevation, tile: ^Drawn_Tile) -> f64 {
	if dem, ok := &tile.dem.?; ok {
		return f64(dem.min * self.exaggeration)
	}
	return 0.0
}

// The height that `dem` gives at `uv` by the height rule, in meters with
// the exaggeration.
@(private = "file", require_results)
terrain_elevation_height :: proc(self: ^Terrain_Elevation, dem: ^Drawn_Dem, uv: [2]f32) -> f64 {
	return dem_height(&dem.image.premultiplied_image, dem.dim, dem.coords, uv, self.unpack, self.exaggeration)
}

// The height, in meters raised by `exaggeration`, that the DEM of `dim`
// pixels a side whose bordered image is `image` gives at `uv` through
// `coords`, decoded by `unpack`: the height rule of `sample`, which
// the shaders follow.
@(private, require_results)
dem_height :: proc(
	image: ^mln_style.Premultiplied_Image,
	dim: u32,
	coords: Dem_Coords,
	uv: [2]f32,
	unpack: Dem_Unpack,
	exaggeration: f32,
) -> f64 {
	Texels :: struct {
		data:   []u8,
		stride: int,
		unpack: Dem_Unpack,
	}
	texels := Texels {
		data   = image.data[:],
		stride = int(dim) + 2 * int(DEM_DATA_BORDER),
		unpack = unpack,
	}
	texel :: proc(x, y: u32, texels: ^Texels) -> f32 {
		start := (int(y) * texels.stride + int(x)) * 4
		// In bounds: `DEM_Data` never holds an image smaller than its `dim`.
		data := texels.data[start:start + 4]
		return dem_unpack_decode(&texels.unpack, {data[0], data[1], data[2], data[3]})
	}
	return f64(sample(dim, coords, uv, texel, &texels) * exaggeration)
}

// Pre-resolved affine sampler for one DEM tile with a 1-cell register cache.
// Adjacent building vertices (especially rounded corners) typically fall in
// the same DEM texel cell, turning 4 image loads and RGBA decodes into 3 FMAs.
//
// Owns nothing.
@(private = "file")
Dem_Cell_Sampler :: struct {
	data:         []u8, // Borrowed: valid until the ground sampled is released.
	stride:       int,
	last:         i32,
	sx:           f64,
	ox:           f64,
	sy:           f64,
	oy:           f64,
	w0:           f32,
	w1:           f32,
	w2:           f32,
	base:         f32,
	scale:        f32,
	exaggeration: f32,
	last_x:       i32,
	last_y:       i32,
	h00:          f32,
	h10:          f32,
	h01:          f32,
	h11:          f32,
}

// The sampler borrows `image`.
@(private = "file", require_results)
dem_cell_sampler_make :: proc(
	tile: Unwrapped_Tile_ID,
	copy_: f64,
	dem_id: mln_style.Canonical_Tile_ID,
	image: ^mln_style.Premultiplied_Image,
	dim: u32,
	unpack: Dem_Unpack,
	exaggeration: f32,
) -> (
	sampler: Dem_Cell_Sampler,
	ok: bool,
) {
	if dim == 0 || tile.canonical.z > 30 || dem_id.z > 30 {
		return
	}
	stride := int(dim) + 2 * int(DEM_DATA_BORDER)
	texels, texels_overflow := intrinsics.overflow_mul(stride, stride)
	required, overflow := intrinsics.overflow_mul(texels, 4)
	data := image.data[:]
	if texels_overflow || overflow || len(data) < required {
		return
	}
	tile_scale := f64(u64(1) << tile.canonical.z)
	dem_scale := f64(u64(1) << dem_id.z)
	extent := f64(mln_style.EXTENT)
	dim_f := f64(dim)
	ratio := dem_scale / tile_scale
	sx := (ratio / extent) * dim_f
	ox := ((f64(tile.canonical.x) / tile_scale + f64(tile.wrap) - copy_) * dem_scale - f64(dem_id.x)) * dim_f + 1.5
	oy := (f64(tile.canonical.y) * ratio - f64(dem_id.y)) * dim_f + 1.5
	sampler = {
		data         = data,
		stride       = stride,
		last         = i32(dim + 3),
		sx           = sx,
		ox           = ox,
		sy           = sx,
		oy           = oy,
		w0           = unpack.weights[0],
		w1           = unpack.weights[1],
		w2           = unpack.weights[2],
		base         = unpack.base,
		scale        = unpack.scale,
		exaggeration = exaggeration,
		last_x       = min(i32),
		last_y       = min(i32),
	}
	return sampler, true
}

@(private = "file", require_results)
dem_cell_sampler_sample :: #force_inline proc(self: ^Dem_Cell_Sampler, point: [2]i16) -> f32 {
	cx := f32(f64(point[0]) * self.sx + self.ox)
	cy := f32(f64(point[1]) * self.sy + self.oy)
	floor_x := support.floor(cx)
	floor_y := support.floor(cy)
	fx := cx - floor_x
	fy := cy - floor_y
	ix := support.saturating_cast(i32, floor_x)
	iy := support.saturating_cast(i32, floor_y)
	if ix != self.last_x || iy != self.last_y {
		dem_cell_sampler_load_cell(self, ix, iy)
	}
	top := self.h00 * (1.0 - fx) + self.h10 * fx
	bottom := self.h01 * (1.0 - fx) + self.h11 * fx
	return (top * (1.0 - fy) + bottom * fy) * self.exaggeration
}

@(private = "file")
dem_cell_sampler_load_cell :: #force_no_inline proc(self: ^Dem_Cell_Sampler, ix, iy: i32) {
	self.last_x = ix
	self.last_y = iy
	x0 := int(clamp(ix, 0, self.last))
	x1 := int(clamp(ix + 1, 0, self.last))
	y0 := int(clamp(iy, 0, self.last))
	y1 := int(clamp(iy + 1, 0, self.last))
	r0 := y0 * self.stride
	r1 := y1 * self.stride
	decode :: proc(self: ^Dem_Cell_Sampler, idx: int) -> f32 {
		start := idx * 4
		if start + 4 > len(self.data) {
			return 0.0
		}
		b := self.data[start:start + 4]
		return (f32(b[0]) * self.w0 + f32(b[1]) * self.w1 + f32(b[2]) * self.w2 + self.base) * self.scale
	}
	self.h00 = decode(self, r0 + x0)
	self.h10 = decode(self, r0 + x1)
	self.h01 = decode(self, r1 + x0)
	self.h11 = decode(self, r1 + x1)
}

// One drawn terrain tile's footprint in the queried tile's `EXTENT` units.
@(private = "file")
Drawn_Tile_Box :: struct {
	tx0:        f64,
	ty0:        f64,
	tx1:        f64,
	ty1:        f64,
	bottom_row: bool,
	dem_idx:    Maybe(u8),
}

@(private = "file", require_results)
drawn_tile_box_contains :: #force_inline proc(self: ^Drawn_Tile_Box, px, py: f64) -> bool {
	return self.tx0 <= px && px < self.tx1 && self.ty0 <= py && (py < self.ty1 || (self.bottom_row && py == self.ty1))
}

// The footprints of the tiles over the bounds, and the samplers of their DEMs.
// A block from its `allocator`.
@(private = "file")
Box_Sampler :: struct {
	boxes:     [dynamic]Drawn_Tile_Box,
	dems:      [dynamic]Dem_Cell_Sampler,
	disjoint:  bool,
	last_box:  int,
	allocator: runtime.Allocator,
}

// Frees the lists and the block.
@(private = "file")
box_sampler_destroy :: proc(self: ^Box_Sampler) {
	delete(self.boxes)
	delete(self.dems)
	free(self, self.allocator)
}

// `tile_ground_sampler_height` of a `^Box_Sampler`: from the first box that
// has `point`, 0 where none has.
@(private = "file", require_results)
box_sampler_height :: proc(self: ^Box_Sampler, point: [2]i16) -> f32 {
	height_in :: proc(self: ^Box_Sampler, box: ^Drawn_Tile_Box, point: [2]i16) -> f32 {
		if at, ok := box.dem_idx.?; ok {
			return dem_cell_sampler_sample(&self.dems[at], point)
		}
		return 0.0
	}
	px := f64(point[0])
	py := f64(point[1])
	if self.disjoint && self.last_box < len(self.boxes) {
		if box := &self.boxes[self.last_box]; drawn_tile_box_contains(box, px, py) {
			return height_in(self, box, point)
		}
	}
	for &box, i in self.boxes {
		if drawn_tile_box_contains(&box, px, py) {
			self.last_box = i
			return height_in(self, &box, point)
		}
	}
	return 0.0
}

// Pre-resolved terrain height sampler for a tile's point bounds.
//
// Created once per tile via `tile_ground_sampler` so batch sampling avoids
// per-point world transforms, zoom loops, and hash lookups.
//
// Borrows the ground: valid until it is released. Free it with
// `tile_ground_sampler_destroy`.
Tile_Ground_Sampler :: struct {
	kind: Sampler_Kind, // Owned.
}

@(private = "file")
Sampler_Kind :: union #no_nil {
	Sampler_Kind_Flat,
	Dem_Cell_Sampler, // One DEM over all of the bounds.
	^Box_Sampler, // Owned.
	Tile_Ground, // The ground, looked up at each point.
}

@(private = "file")
Sampler_Kind_Flat :: struct {}

@(private = "file")
sampler_kind_destroy :: proc(self: ^Sampler_Kind) {
	if sampler, ok := self.(^Box_Sampler); ok {
		box_sampler_destroy(sampler)
	}
	self^ = {}
}

tile_ground_sampler_destroy :: proc(self: ^Tile_Ground_Sampler) {
	sampler_kind_destroy(&self.kind)
}

// Height in meters (with exaggeration) at `point` in `EXTENT` tile units.
@(require_results)
tile_ground_sampler_height :: #force_inline proc(self: ^Tile_Ground_Sampler, point: [2]i16) -> f32 {
	switch &kind in self.kind {
	case Sampler_Kind_Flat:
		return 0.0
	case Dem_Cell_Sampler:
		return dem_cell_sampler_sample(&kind, point)
	case ^Box_Sampler:
		return box_sampler_height(kind, point)
	case Tile_Ground:
		return tile_ground_height(&kind, ([2]f32)(point))
	}
	return 0.0
}

// The ground under a tile's points, as a frame drew it: what the layers
// whose points the CPU places, as symbols, stand on.
//
// A plain value, held and passed on by value.
Tile_Ground :: struct {
	ground: ^Terrain_Elevation, // Borrowed: valid until it is released.
	tile:   Unwrapped_Tile_ID,
}

// Pre-resolves the DEM tile(s) covering inclusive tile-unit `bounds` for
// fast batch sampling via `tile_ground_sampler_height`. Returns memory from
// `allocator`; free it with `tile_ground_sampler_destroy`.
@(require_results)
tile_ground_sampler :: proc(
	self: ^Tile_Ground,
	bounds: [2][2]i16,
	allocator := context.allocator,
) -> Tile_Ground_Sampler {
	Dem_Key :: struct {
		id:       Data_Tile_ID,
		image_id: u64,
	}
	Clearance_Hit :: struct {
		id:       mln_style.Canonical_Tile_ID,
		image:    ^mln_style.Premultiplied_Image, // Borrowed: valid while the ground lives.
		dim:      u32,
		image_id: u64,
	}
	// What the samplers of the DEMs are made of, and those made so far.
	Dems :: struct {
		self:  ^Tile_Ground,
		copy:  f64,
		keys:  [dynamic]Dem_Key,
		cells: [dynamic]Dem_Cell_Sampler,
	}
	push_dem :: proc(
		dems: ^Dems,
		dem_id: Data_Tile_ID,
		image: ^mln_style.Premultiplied_Image,
		dim: u32,
		image_id: u64,
	) -> (
		at: u8,
		ok: bool,
	) {
		key := Dem_Key{dem_id, image_id}
		if known, found := slice.linear_search(dems.keys[:], key); found {
			return u8(known), true
		}
		at = support.try_int_cast(u8, len(dems.cells)) or_return
		ground := dems.self.ground
		cell := dem_cell_sampler_make(
			dems.self.tile,
			dems.copy,
			dem_id.canonical,
			image,
			dim,
			ground.unpack,
			ground.exaggeration,
		) or_return
		append(&dems.keys, key)
		append(&dems.cells, cell)
		return at, true
	}

	fallback := Tile_Ground_Sampler{self^}
	ground, tile := self.ground, self.tile
	low, high := bounds[0], bounds[1]
	if low.x > high.x || low.y > high.y || tile.canonical.z > 30 || ground.full_globe {
		return fallback
	}
	tiles := f64(u64(1) << tile.canonical.z)
	extent := f64(mln_style.EXTENT)
	qx0 := f64(tile.wrap) + (f64(tile.canonical.x) + f64(low.x) / extent) / tiles
	qx1 := f64(tile.wrap) + (f64(tile.canonical.x) + f64(high.x) / extent) / tiles
	raw_qy0 := (f64(tile.canonical.y) + f64(low.y) / extent) / tiles
	raw_qy1 := (f64(tile.canonical.y) + f64(high.y) / extent) / tiles
	valid := mln_style.world_mapping_valid_world_box(&ground.world)
	if raw_qy0 < valid.min.y ||
	   raw_qy1 > valid.max.y ||
	   support.floor(qx0) != support.floor(qx1) ||
	   (!mln_style.world_mapping_wraps(&ground.world) && (qx0 < valid.min.x || qx1 >= valid.max.x)) {
		return fallback
	}
	matched := make([dynamic]int, 0, 8, context.temp_allocator)
	all_flat := true
	for &drawn, idx in ground.tiles {
		if drawn.drawn && drawn_tile_overlaps_box(drawn.id, false, qx0, raw_qy0, qx1, raw_qy1) {
			append(&matched, idx)
			all_flat &&= drawn.dem == nil
		}
	}
	if all_flat && len(ground.clearance_zooms) == 0 {
		return {Sampler_Kind_Flat{}}
	}
	copy_ := support.floor(qx0)

	// Fast path: if the canonical surface grid collapses to a single DEM
	// (including frustum-culled corners served by the same loaded DEM),
	// skip all per-point box checks.
	grid, has_grid := terrain_elevation_build_surface_grid(
		ground,
		matched[:],
		qx0,
		raw_qy0,
		qx1,
		raw_qy1,
		context.temp_allocator,
	)
	if has_grid && len(grid.cells) == 1 {
		dem, is_dem := grid.cells[0].(Cell_Surface_Dem)
		if !is_dem {
			return {Sampler_Kind_Flat{}}
		}
		image: ^mln_style.Premultiplied_Image
		dim: u32
		for idx in matched {
			drawn, ok := &ground.tiles[idx].dem.?
			if ok && drawn.id == dem.tile_id && drawn.image_id == dem.image_id {
				image, dim = &drawn.image.premultiplied_image, drawn.dim
				break
			}
		}
		if image == nil {
			if held, ok := ground.clearance[dem.tile_id.canonical]; ok && held.image_id == dem.image_id {
				image, dim = &held.image.premultiplied_image, held.size
			}
		}
		if image != nil {
			cell, made := dem_cell_sampler_make(
				tile,
				copy_,
				dem.tile_id.canonical,
				image,
				dim,
				ground.unpack,
				ground.exaggeration,
			)
			if made {
				return {cell}
			}
		}
	}

	// Sort finest-zoom first to match `terrain_elevation_drawn_tile_at`.
	mln_style.sort_by(matched[:], proc(a, b: ^int, ground: ^Terrain_Elevation) -> slice.Ordering {
			return slice.cmp(ground.tiles[b^].id.canonical.z, ground.tiles[a^].id.canonical.z)
		}, ground)

	dems := Dems {
		self  = self,
		copy  = copy_,
		keys  = make([dynamic]Dem_Key, 0, 4, context.temp_allocator),
		cells = make([dynamic]Dem_Cell_Sampler, 0, 4, allocator),
	}
	boxes := make([dynamic]Drawn_Tile_Box, 0, len(matched), allocator)
	kept := false
	defer if !kept {
		delete(boxes)
		delete(dems.cells)
	}
	tile_wrap := f64(tile.wrap)
	tile_x := f64(tile.canonical.x)
	tile_y := f64(tile.canonical.y)

	for idx in matched {
		drawn := &ground.tiles[idx]
		dem_idx: Maybe(u8)
		if dem, has_dem := &drawn.dem.?; has_dem {
			if !is_canonical_dem_coords(drawn.id.canonical, dem) {
				return fallback
			}
			pos, ok := push_dem(&dems, dem.id, &dem.image.premultiplied_image, dem.dim, dem.image_id)
			if !ok {
				return fallback
			}
			dem_idx = pos
		}
		dx0, dy0, dx1, dy1 := tile_world_bounds(drawn.id)
		append(
			&boxes,
			Drawn_Tile_Box {
				tx0 = ((dx0 - tile_wrap) * tiles - tile_x) * extent,
				ty0 = (dy0 * tiles - tile_y) * extent,
				tx1 = ((dx1 - tile_wrap) * tiles - tile_x) * extent,
				ty1 = (dy1 * tiles - tile_y) * extent,
				bottom_row = dy1 == 1.0,
				dem_idx = dem_idx,
			},
		)
	}
	// Append overlapping clearance DEM tiles after drawn tiles (finest-zoom
	// first) so uncovered frustum corners resolve without falling back.
	if len(ground.clearance) > 0 {
		wrap, in_range := support.try_int_cast(i16, support.saturating_cast(i64, copy_))
		if !in_range {
			return fallback
		}
		clearance_hits := make([dynamic]Clearance_Hit, 0, 4, context.temp_allocator)
		for cid, held in ground.clearance {
			id := overscaled_tile_id_make(cid.z, wrap, cid)
			if drawn_tile_overlaps_box(id, false, qx0, raw_qy0, qx1, raw_qy1) {
				append(&clearance_hits, Clearance_Hit{cid, &held.image.premultiplied_image, held.size, held.image_id})
			}
		}
		mln_style.sort_by(clearance_hits[:], proc(a, b: ^Clearance_Hit) -> slice.Ordering {
			if order := slice.cmp(b.id.z, a.id.z); order != .Equal {
				return order
			}
			return mln_style.canonical_tile_id_cmp(a.id, b.id)
		})
		for hit in clearance_hits {
			pos, ok := push_dem(&dems, data_tile_id_make(hit.id.z, hit.id), hit.image, hit.dim, hit.image_id)
			if !ok {
				return fallback
			}
			dx0, dy0, dx1, dy1 := tile_world_bounds(overscaled_tile_id_make(hit.id.z, wrap, hit.id))
			append(
				&boxes,
				Drawn_Tile_Box {
					tx0 = ((dx0 - tile_wrap) * tiles - tile_x) * extent,
					ty0 = (dy0 * tiles - tile_y) * extent,
					tx1 = ((dx1 - tile_wrap) * tiles - tile_x) * extent,
					ty1 = (dy1 * tiles - tile_y) * extent,
					bottom_row = dy1 == 1.0,
					dem_idx = pos,
				},
			)
		}
	}

	// Check whether drawn boxes are mutually disjoint so `last_box` lookup
	// can short-circuit without checking finer-zoom predecessors.
	disjoint := true
	overlap: for i in 0 ..< len(boxes) {
		for j in (i + 1) ..< len(boxes) {
			a, b := &boxes[i], &boxes[j]
			if a.tx0 < b.tx1 && b.tx0 < a.tx1 && a.ty0 < b.ty1 && b.ty0 < a.ty1 {
				disjoint = false
				break overlap
			}
		}
	}
	kept = true
	return {
		new_clone(
			Box_Sampler{boxes = boxes, dems = dems.cells, disjoint = disjoint, allocator = allocator},
			allocator,
		),
	}
}

// The height of the surface the frame drew at `point`, in `EXTENT`
// units of the tile, in meters with the exaggeration
// (`elevation_surface_at`, falling back to loaded DEM data for points
// outside the drawn terrain frustum); 0 where none is available. A point
// past the tile's edges reads the ground there.
@(require_results)
tile_ground_height :: proc(self: ^Tile_Ground, point: [2]f32) -> f32 {
	tiles := f64(u64(1) << self.tile.canonical.z)
	extent := f64(mln_style.EXTENT)
	tile := [2]f64{f64(self.tile.canonical.x), f64(self.tile.canonical.y)}
	world := (tile + ([2]f64)(point) / extent) / tiles + [2]f64{f64(self.tile.wrap), 0.0}
	return f32(terrain_elevation_standing_surface_at(self.ground, world) or_else 0.0)
}

// How much of what stands at `point`, in `EXTENT` units of the tile,
// `elevation` meters up, the ground in front of it leaves in `view`, as
// the shaders' `ground_visibility` fades it: 1 where it doesn't show,
// where no ground nearer the camera shows at its screen point, or where
// that point is outside the view, down to 0 where the nearest ground
// there is in front of it by their ramp of depth; where that leaves
// less than 0.95, averaged with the same test of the screen point 0.01
// clip units above. The line of sight is sampled every 4 pixels across
// the ground, at most 512 times, and the ground it first passes under
// found by bisection.
@(require_results)
tile_ground_visibility :: proc(self: ^Tile_Ground, view: ^View, point: [2]f64, elevation: f64) -> f64 {
	point := point
	tile := self.tile
	projector := tile_projector_make(view, tile)
	drawn := tile_projector_project_as_drawn(&projector, &point, elevation)
	size := view_size(view)
	width, view_height := f64(size.width), f64(size.height)
	// Where the point draws on the screen, from its top left; clip
	// space's y goes up.
	screen := Screen_Coordinate{(drawn.point.x + 1.0) * width * 0.5, (1.0 - drawn.point.y) * view_height * 0.5}
	if drawn.occluded ||
	   drawn.signed_distance_from_camera <= 0.0 ||
	   !(0.0 <= screen.x && screen.x <= width) ||
	   !(0.0 <= screen.y && screen.y <= view_height) {
		return 1.0
	}

	// The line of sight, as a line from the point to the eye, or to where
	// the near plane cuts it, through Mercator's tile units and meters, or
	// through the globe's unit-sphere space; and its point at `t`, from 0
	// at the point to 1, as a point of the tile and a height.
	Sight :: struct {
		ground:     ^Tile_Ground,
		view:       ^View,
		tiles:      f64, // across the world at the tile's zoom
		globe:      bool,
		start, end: [3]f64,
		point_x:    f64, // the point's, in the world square
	}
	to_tile :: proc(sight: ^Sight, x, y: f64) -> [2]f64 {
		tile := sight.ground.tile
		extent := f64(mln_style.EXTENT)
		return {
			((x - f64(tile.wrap)) * sight.tiles - f64(tile.canonical.x)) * extent,
			(y * sight.tiles - f64(tile.canonical.y)) * extent,
		}
	}
	at :: proc(sight: ^Sight, t: f64) -> (place: [2]f64, height: f64) {
		q := linalg.lerp(sight.start, sight.end, t)
		if !sight.globe {
			return q.xy, q.z
		}
		radius, n := linalg.length(q), glam.d_vec3_normalize(q)
		location := mln_style.lat_lng_saturating(
			math.to_degrees(support.asin(n.y)),
			math.to_degrees(support.atan2(n.x, n.z)),
			.Unwrapped,
		)
		p := mln_style.world_mapping_world_from_lat_lng(view_world(sight.view), &location)
		// In the world copy of the point.
		x := p.x + support.round(sight.point_x - p.x)
		return to_tile(sight, x, p.y), (radius - 1.0) * VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS
	}
	under :: proc(sight: ^Sight, t: f64) -> bool {
		place, ray := at(sight, t)
		return f64(tile_ground_height(sight.ground, ([2]f32)(place))) > ray
	}
	extent := f64(mln_style.EXTENT)
	tiles := f64(u64(1) << tile.canonical.z)
	sight := Sight {
		ground  = self,
		view    = view,
		tiles   = tiles,
		globe   = view_is_globe(view),
		point_x = (f64(tile.canonical.x) + point.x / extent) / tiles + f64(tile.wrap),
	}
	if sight.globe {
		surface := vertical_perspective_projection_tile_coordinates_to_sphere(&point, tile)
		sight.start = surface * (1.0 + elevation / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS)
		sight.end = view_globe_camera_position(view)
	} else {
		near, _, meets := view_line_of_sight(view, &screen)
		if !meets {
			return 1.0
		}
		eye := to_tile(&sight, near.x, near.y)
		sight.start = {point.x, point.y, elevation}
		sight.end = {eye[0], eye[1], near.z}
	}

	// The tile units that a logical pixel spans at the point.
	pixels_to_tile_units :=
		extent /
		(mln_style.TILE_SIZE * support.exp2(view_zoom(view) - f64(tile.canonical.z))) *
		tile_projector_map_aligned_scale_at(&projector, &point)
	eye, _ := at(&sight, 1.0)
	across := support.hypot(eye[0] - point.x, eye[1] - point.y) / pixels_to_tile_units
	steps := support.saturating_cast(u32, support.clamp_nan(support.ceil(across / 4.0), 1.0, 512.0))
	step: u32
	for i in 1 ..= steps {
		if under(&sight, 1.0 - f64(i) / f64(steps)) {
			step = i
			break
		}
	}
	if step == 0 {
		return 1.0
	}
	above, below := 1.0 - f64(step - 1) / f64(steps), 1.0 - f64(step) / f64(steps)
	for _ in 0 ..< 24 {
		mid := support.midpoint(above, below)
		if under(&sight, mid) {
			below = mid
		} else {
			above = mid
		}
	}
	place, ray := at(&sight, below)
	ground := tile_projector_project_as_drawn(&projector, &place, ray)

	// The shaders' `ground_depth_opacity` against the ground `distance`
	// from the camera, with its ramp's scale.
	depth_opacity :: proc(view_height, drawn_distance, distance: f64) -> f64 {
		d := view_height / 25.0 * (1.0 / drawn_distance - 1.0 / distance) + 0.0001
		return 1.0 - support.clamp_nan(-500.0 * d, 0.0, 1.0)
	}
	drawn_distance := drawn.signed_distance_from_camera
	visibility := depth_opacity(view_height, drawn_distance, ground.signed_distance_from_camera)
	if visibility > 0.95 {
		return 1.0
	}
	// Partly hidden, averaged with the screen point 0.01 clip units
	// above, where the line of sight meets the nearest ground the frame
	// drew; 1 where that point is outside the view or meets none.
	above_screen := Screen_Coordinate{screen.x, screen.y - 0.005 * view_height}
	above_visibility := f64(1.0)
	if above_screen.y >= 0.0 {
		if hit, ok := view_ground_at_pixel(view, &above_screen, &self.ground.elevation); ok {
			// On the globe, in the world copy of the point.
			x := hit.world.x + support.round(sight.point_x - hit.world.x) if sight.globe else hit.world.x
			hit_place := to_tile(&sight, x, hit.world.y)
			hit_ground := tile_projector_project_as_drawn(&projector, &hit_place, hit.height)
			above_visibility = depth_opacity(view_height, drawn_distance, hit_ground.signed_distance_from_camera)
		}
	}
	return support.midpoint(visibility, above_visibility)
}

@(private = "file", rodata)
terrain_elevation_vtable := Elevation_VTable {
	at           = terrain_elevation_at,
	ground_at    = terrain_elevation_ground_at,
	min_at       = terrain_elevation_min_at,
	surface_at   = terrain_elevation_surface_at,
	clearance_at = terrain_elevation_clearance_at,
	range        = terrain_elevation_range,
	world        = terrain_elevation_world,
}

@(private = "file")
terrain_elevation_world :: proc(self: ^Elevation) -> mln_style.World_Mapping {
	ground := container_of(self, Terrain_Elevation, "elevation")
	return mln_style.world_mapping_clone(&ground.world)
}

@(private = "file")
terrain_elevation_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	ground := container_of(self, Terrain_Elevation, "elevation")
	tile, uv := terrain_elevation_tile_at_location(ground, location) or_return
	return terrain_elevation_height_of(ground, tile, uv), true
}

@(private = "file")
terrain_elevation_ground_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	ground := container_of(self, Terrain_Elevation, "elevation")
	location := location
	world := mln_style.world_mapping_world_from_lat_lng(&ground.world, &location)
	valid := mln_style.world_mapping_valid_world_box(&ground.world)
	if (mln_style.world_mapping_wraps(&ground.world) || (valid.min.x <= world.x && world.x < valid.max.x)) &&
	   valid.min.y <= world.y &&
	   world.y <= valid.max.y {
		if height, found := terrain_elevation_finest_height(ground, world); found {
			return height, true
		}
	}
	return terrain_elevation_at(self, location)
}

@(private = "file")
terrain_elevation_min_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	ground := container_of(self, Terrain_Elevation, "elevation")
	tile, _ := terrain_elevation_tile_at_location(ground, location) or_return
	return terrain_elevation_min_of(ground, tile), true
}

@(private = "file")
terrain_elevation_surface_at :: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	ground := container_of(self, Terrain_Elevation, "elevation")
	valid := mln_style.world_mapping_valid_world_box(&ground.world)
	if !(valid.min.y <= world.y && world.y <= valid.max.y) {
		return
	}
	tile, uv := terrain_elevation_drawn_tile_at(ground, world, !ground.full_globe) or_return
	return terrain_elevation_height_of(ground, tile, uv), true
}

@(private = "file")
terrain_elevation_clearance_at :: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	ground := container_of(self, Terrain_Elevation, "elevation")
	valid := mln_style.world_mapping_valid_world_box(&ground.world)
	if !(valid.min.y <= world.y && world.y <= valid.max.y) ||
	   (!mln_style.world_mapping_wraps(&ground.world) && !(valid.min.x <= world.x && world.x < valid.max.x)) {
		return
	}
	// The drawn tile's DEM, where the clearance's tiles have none.
	if height, found := terrain_elevation_finest_height(ground, world); found {
		return height, true
	}
	tile, uv := terrain_elevation_drawn_tile_at(ground, world, !ground.full_globe) or_return
	dem := (&tile.dem.?) or_return
	return terrain_elevation_height(ground, dem, uv), true
}

@(private = "file")
terrain_elevation_range :: proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
	ground := container_of(self, Terrain_Elevation, "elevation")
	range := ground.range.? or_return
	return range[0], range[1], true
}
