package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// Which terrain tiles cover the view, the DEM tiles they read, and the
// elevation ranges that cull them and every source's tiles while terrain
// draws.

// The zoom levels of terrain tiles over a DEM that is one zoom coarser
// (`terrain_zoom_range`).
@(private = "file")
TERRAIN_ZOOM_RANGE :: mln_style.Range(u8) {
	min = 0,
	max = 22,
}

// The highest zoom of any terrain tile: the tiles across a zoom fit a u32.
@(private = "file")
MAX_TERRAIN_ZOOM :: u8(31)

// The deepest zoom of the coarse DEM tiles the terrain loads for culling,
// so that a far, coarse tile has a range before its own DEM tile loads.
@(private = "file")
CULLING_DEM_MAX_ZOOM :: u8(5)

// The most pixels a side of a terrain tile. Such tiles line up with vector tiles
// of 512 pixels, and their drapes stay small over DEMs of large tiles. Over
// smaller DEM tiles terrain tiles are smaller too, so that each reads one DEM
// tile.
@(private = "file")
MAX_TERRAIN_TILE_SIZE :: u32(512)

// How many zooms deeper than tiles twice as wide as the DEM's terrain tiles are,
// to have at most `MAX_TERRAIN_TILE_SIZE` pixels a side: 0 over DEM tiles of up
// to 256 pixels, 1 up to 512, 2 up to 1024, and so on.
@(private = "file", require_results)
terrain_zoom_shift :: proc(dem_tile_size: u16) -> u8 {
	size := u32(dem_tile_size) * 2
	shift := u8(0)
	for size > MAX_TERRAIN_TILE_SIZE {
		size = support.div_ceil(size, 2)
		shift += 1
	}
	return shift
}

// The size in pixels of a terrain tile over a DEM of `dem_tile_size`: twice
// as wide, halved until it is at most `MAX_TERRAIN_TILE_SIZE`.
@(private, require_results)
terrain_tile_size :: proc(dem_tile_size: u16) -> u16 {
	return u16(max(support.div_ceil(u32(dem_tile_size) * 2, u32(1) << terrain_zoom_shift(dem_tile_size)), 1))
}

// How many zooms coarser than a terrain tile the DEM tile that it reads is: 1
// for DEM tiles of up to 256 pixels, 2 up to 512, 3 up to 1024, and so on.
@(private, require_results)
dem_zoom_delta :: proc(dem_tile_size: u16) -> u8 {
	return 1 + terrain_zoom_shift(dem_tile_size)
}

// The zoom levels of terrain tiles over a DEM of `dem_tile_size`, as much deeper
// as the tiles are, so that the deepest read the same DEM zoom.
@(private = "file", require_results)
terrain_zoom_range :: proc(dem_tile_size: u16) -> mln_style.Range(u8) {
	return {TERRAIN_ZOOM_RANGE.min, min(TERRAIN_ZOOM_RANGE.max + terrain_zoom_shift(dem_tile_size), MAX_TERRAIN_ZOOM)}
}

// The zoom of the DEM tile that a tile at zoom `z` reads: z − `delta`, within
// the DEM's zoom levels `dem_zooms`. `ok` is false where the DEM's lowest zoom is
// deeper than the tile, which then reads no DEM, and for a DEM whose lowest
// zoom is above its highest, which has no zoom to read.
@(private, require_results)
dem_zoom :: proc(z, delta: u8, dem_zooms: mln_style.Range(u8)) -> (zoom: u8, ok: bool) {
	zoom = max(min(intrinsics.saturating_sub(z, delta), dem_zooms.max), dem_zooms.min)
	return zoom, zoom <= z && zoom <= dem_zooms.max
}

// The world copy of `x`, a Web Mercator x at zoom 0, and where it is
// across that copy, from 0 up to but not including 1.
@(private, require_results)
world_copy :: proc(x: f64) -> (copy_, across: f64) {
	copy_ = support.floor(x)
	across = x - copy_
	// A hair west of a copy's west edge rounds to its east edge, which is
	// the next copy's west edge.
	if across < 1.0 {
		return copy_, across
	}
	return copy_ + 1.0, 0.0
}

// Where `tile` has the point `world` of the world, in units of the world's
// width, y down, from 0 to 1 across the tile; `ok` is false outside it. Every
// world copy of the tile has it. A point on an edge between two tiles is
// in the one east or south of it, but on the world's bottom edge, which is
// in the last row.
@(private, require_results)
place_in :: proc(tile: mln_style.Canonical_Tile_ID, world: [2]f64) -> (place: [2]f64, ok: bool) {
	tiles := f64(u32(1) << (tile.z & 31)) // A source's zooms can be past 31: the shift wraps.
	_, across := world_copy(world.x)
	u := across * tiles - f64(tile.x)
	v := support.clamp_nan(world.y, 0.0, 1.0) * tiles - f64(tile.y)
	last_row := f64(tile.y) == tiles - 1.0
	if 0.0 <= u && u < 1.0 && ((0.0 <= v && v < 1.0) || (last_row && v == 1.0)) {
		return {u, v}, true
	}
	return
}

// The contents of `tile`, a raster-dem source's tile, if it has a DEM with
// data, else nil. Borrowed: valid until the tile's contents change.
@(private, require_results)
dem_contents :: proc(tile: ^Tile) -> ^Dem_Contents {
	contents := tile_contents(tile)
	if contents == nil {
		return nil
	}
	if dem, ok := &contents.(Dem_Contents); ok && dem_contents_has_data(dem) {
		return dem
	}
	return nil
}

// A missing tile constrains which ancestor can serve it. Its height
// depends on which of those ancestors have since loaded.
@(private = "file")
Observation :: union #no_nil {
	Observation_Heights,
	Observation_Missing,
}

// The lowest and the highest height.
@(private = "file")
Observation_Heights :: struct {
	lowest:  f32,
	highest: f32,
}

@(private = "file")
Observation_Missing :: struct {
	lowest_zoom: Maybe(u8),
}

// How many DEM tiles' ranges `Elevation_Ranges` remembers before it
// forgets those of the tiles its source no longer holds. Far more than one
// view reads, ancestors and the source's cache included, so a camera at
// rest never forgets twice.
@(private)
REMEMBERED_RANGES :: 8192

// The elevation range of the ground under tiles, from the DEM tiles that
// have loaded.
//
// It remembers the range of each DEM tile from the moment its data
// loads, after its source lets go of the tile too, so the cover culls by
// what has loaded, not by what it reads. A DEM tile whose range culls the
// terrain tiles that read it, so that the terrain no longer reads it,
// keeps culling them once its source lets it go, rather than leave them
// to an ancestor's wider range, which keeps them, and flip for ever. It
// forgets them all when the terrain's DEM is another tileset, and, past
// `REMEMBERED_RANGES`, those of the tiles the source no longer holds.
// They are in meters as the DEM decodes them; the exaggeration applies
// as they are read.
//
// Made by `elevation_ranges_default`; free it with `elevation_ranges_destroy`.
@(private)
Elevation_Ranges :: struct {
	// The source of the DEM tiles whose ranges it holds, and the version
	// of its data (`Source_Info.data_version`).
	made_of:        Maybe(Elevation_Ranges_Made_Of),
	dem_tiles:      map[mln_style.Canonical_Tile_ID]Observation,
	// Bounds of all observations at or below each quadtree node, including
	// sea level for descendants that draw flat. Only widen until eviction.
	bounds:         map[mln_style.Canonical_Tile_ID][2]f32,
	// The zoom levels of the DEM.
	dem_zooms:      mln_style.Range(u8),
	// How many zooms coarser than a terrain tile its DEM tile is
	// (`dem_zoom_delta`).
	dem_zoom_delta: u8,
	max_overscale:  Maybe(u8),
	exaggeration:   f64,
}

// A source and the version of its data.
@(private)
Elevation_Ranges_Made_Of :: struct {
	source:  Source_Key,
	version: u64,
}

// No ranges, of a DEM of every zoom. Returns memory from `allocator`; free it
// with `elevation_ranges_destroy`.
@(private, require_results)
elevation_ranges_default :: proc(allocator := context.allocator) -> Elevation_Ranges {
	return {
		dem_tiles = make(map[mln_style.Canonical_Tile_ID]Observation, allocator),
		bounds = make(map[mln_style.Canonical_Tile_ID][2]f32, allocator),
		dem_zooms = TERRAIN_ZOOM_RANGE,
		dem_zoom_delta = 1,
		exaggeration = 1.0,
	}
}

@(private)
elevation_ranges_destroy :: proc(self: ^Elevation_Ranges) {
	delete(self.dem_tiles)
	delete(self.bounds)
	self^ = {}
}

// Remembers the source's responses, including cached tiles. A new
// source or data version invalidates all previous observations.
@(private)
elevation_ranges_update :: proc(
	self: ^Elevation_Ranges,
	dem: ^Source_Tiles,
	dem_zooms: mln_style.Range(u8),
	dem_zoom_delta: u8,
	max_overscale: Maybe(u8),
	exaggeration: f64,
) {
	made_of := Elevation_Ranges_Made_Of{dem.info.key, dem.info.data_version}
	if self.made_of != made_of || self.dem_zooms != dem_zooms {
		// The maps keep their storage.
		self.made_of = made_of
		clear(&self.dem_tiles)
		clear(&self.bounds)
		self.dem_zooms = dem_zooms
	}
	self.dem_zoom_delta = dem_zoom_delta
	self.exaggeration = exaggeration
	self.max_overscale = max_overscale
	if len(self.dem_tiles) > REMEMBERED_RANGES {
		clear(&self.dem_tiles)
		clear(&self.bounds)
	}
	for &slot in source_tiles_slots(dem) {
		tile := &slot.tile
		id := tile.id.canonical
		contents := tile_contents(tile)
		if contents != nil {
			#partial switch &data in contents {
			case Dem_Contents:
				if dem_contents_has_data(&data) {
					min_, max_ := dem_data_range(&data.dem)
					elevation_ranges_insert(self, id, min_, max_)
					continue
				}
			case Contents_Empty:
				elevation_ranges_insert(self, id, 0.0, 0.0)
				continue
			}
		}
		if missing, ok := tile.load.stand_in.(Stand_In_Missing); ok {
			elevation_ranges_record(self, id, Observation_Missing{lowest_zoom = missing.lowest_zoom})
		}
	}
}

// Bounds on the ground of a leaf. A missing read can gain a parent
// on any update, even after the source releases the missing tile.
@(private, require_results)
elevation_ranges_range :: proc(
	self: ^Elevation_Ranges,
	tile: mln_style.Canonical_Tile_ID,
) -> (
	low, high: f64,
	ok: bool,
) {
	zoom := dem_zoom(tile.z, self.dem_zoom_delta, self.dem_zooms) or_return
	// Not `canonical_tile_id_scaled_to`, as in `elevation_ranges_record`.
	own := source_tiles_scaled_to(tile, zoom)
	stand_in: Stand_In = Stand_In_Normal{}
	if own_observation, known := self.dem_tiles[own]; known {
		switch observation in own_observation {
		case Observation_Heights:
			low, high = elevation_ranges_exaggerate(self, observation.lowest, observation.highest)
			return low, high, true
		case Observation_Missing:
			stand_in = Stand_In_Missing {
				lowest_zoom = observation.lowest_zoom,
			}
		}
	}
	parent_zooms := stand_in_parent_zooms(stand_in, zoom, self.dem_zooms.min, self.max_overscale)
	for z in stand_in_parent_zooms_next(&parent_zooms) {
		observation := self.dem_tiles[source_tiles_scaled_to(tile, z)] or_continue
		if heights, is_heights := observation.(Observation_Heights); is_heights {
			low, high = elevation_ranges_exaggerate(self, heights.lowest, heights.highest)
			return low, high, true
		}
	}
	_, is_missing := stand_in.(Stand_In_Missing)
	return 0.0, 0.0, is_missing
}

@(private = "file", require_results)
elevation_ranges_exaggerate :: proc(self: ^Elevation_Ranges, min_, max_: f32) -> (low, high: f64) {
	return f64(min_) * self.exaggeration, f64(max_) * self.exaggeration
}

// A node can contain finer terrain even when it is a leaf of a
// source's cover. Include both the DEM it would read and the bounds
// of the finer observations in its footprint.
@(private, require_results)
elevation_ranges_culling_range :: proc(
	self: ^Elevation_Ranges,
	tile: mln_style.Canonical_Tile_ID,
) -> (
	low, high: f64,
	ok: bool,
) {
	if len(self.dem_tiles) == 0 {
		return
	}
	// 0 and 0 without a range.
	lo, hi, read := elevation_ranges_range(self, tile)
	bounds, bounded := self.bounds[tile]
	if !bounded {
		return lo, hi, read
	}
	min_, max_ := elevation_ranges_exaggerate(self, bounds[0], bounds[1])
	return support.min_num(lo, min_), support.max_num(hi, max_), true
}

when ODIN_TEST {
	// How many DEM tiles' ranges it holds.
	@(private, require_results)
	elevation_ranges_len :: proc(self: ^Elevation_Ranges) -> int {
		return len(self.dem_tiles)
	}
}

@(private)
elevation_ranges_insert :: proc(self: ^Elevation_Ranges, dem: mln_style.Canonical_Tile_ID, min_, max_: f32) {
	elevation_ranges_record(self, dem, Observation_Heights{min_, max_})
}

@(private = "file")
elevation_ranges_record :: proc(self: ^Elevation_Ranges, dem: mln_style.Canonical_Tile_ID, observation: Observation) {
	previous, known := self.dem_tiles[dem]
	self.dem_tiles[dem] = observation
	if known && previous == observation {
		return
	}
	// Sea level is a possible descendant height even for a missing
	// read. Its own range still follows whichever parent can serve it.
	min_, max_: f32
	if heights, ok := observation.(Observation_Heights); ok {
		min_, max_ = support.min_num(heights.lowest, 0.0), support.max_num(heights.highest, 0.0)
	}
	for z := int(dem.z); z >= 0; z -= 1 {
		// Not `canonical_tile_id_scaled_to`, which asserts a zoom of at most
		// 32: a source's can be past it.
		node := source_tiles_scaled_to(dem, u8(z))
		bounds := self.bounds[node] or_else [2]f32{math.INF_F32, math.NEG_INF_F32}
		if bounds[0] <= min_ && max_ <= bounds[1] {
			break
		}
		self.bounds[node] = {support.min_num(bounds[0], min_), support.max_num(bounds[1], max_)}
	}
}

// A tile of the terrain's surface, and the DEM it draws with.
@(private)
Terrain_Tile :: struct {
	id:  Overscaled_Tile_ID,
	// The source response serving this read and the mesh's coordinates
	// within it. An empty response draws flat, as does an unresolved read
	// (nil) while the source loads.
	dem: Maybe(Terrain_Tile_Dem),
}

// A DEM tile and where a terrain tile reads it.
@(private)
Terrain_Tile_Dem :: struct {
	tile_id: Data_Tile_ID,
	coords:  Dem_Coords,
}

// The cursor of `terrain_tile_dem_reads`. A plain value.
@(private = "file")
Terrain_Tile_Dem_Reads_Iter :: struct {
	data_id: Data_Tile_ID,
	// The zoom the tile reads the DEM at, then that of its culling range's DEM;
	// nil for one it doesn't load.
	zooms:   [2]Maybe(u8),
	index:   int, // the next of `zooms`
}

// The DEM tiles the tile loads, in `dem_zooms`: the one it reads, and
// a coarser one whose range culls it while that loads. Loop with `for id in
// terrain_tile_dem_reads_next(&it)`.
@(private = "file", require_results)
terrain_tile_dem_reads :: proc(
	self: ^Terrain_Tile,
	delta: u8,
	dem_zooms: mln_style.Range(u8),
) -> Terrain_Tile_Dem_Reads_Iter {
	z := self.id.canonical.z
	read, culling: Maybe(u8)
	if read_zoom, reads := dem_zoom(z, delta, dem_zooms); reads {
		read = read_zoom
		// Not a clamp, which means nothing on a DEM whose lowest zoom is above
		// its highest; that one has no `read`.
		culling_zoom := max(min(z, CULLING_DEM_MAX_ZOOM, dem_zooms.max), dem_zooms.min)
		if culling_zoom < read_zoom {
			culling = culling_zoom
		}
	}
	return {data_id = overscaled_tile_id_data_id(self.id), zooms = {read, culling}}
}

@(private = "file")
terrain_tile_dem_reads_next :: proc(it: ^Terrain_Tile_Dem_Reads_Iter) -> (id: Data_Tile_ID, ok: bool) {
	for it.index < len(it.zooms) {
		zoom, reads := it.zooms[it.index].?
		it.index += 1
		if reads {
			return data_tile_id_scaled_to(it.data_id, zoom), true
		}
	}
	return {}, false
}

// `dem` is nil where the terrain's source has no tiles: the tile then binds
// none.
@(private = "file")
terrain_tile_bind :: proc(self: ^Terrain_Tile, dem: ^Source_Tiles, delta: u8, dem_zooms: mln_style.Range(u8)) {
	self.dem = nil
	own, reads := dem_zoom(self.id.canonical.z, delta, dem_zooms)
	if !reads || dem == nil {
		return
	}
	if id, ok := dem.scratch.plan.terrain[data_tile_id_scaled_to(overscaled_tile_id_data_id(self.id), own)]; ok {
		self.dem = Terrain_Tile_Dem{id, terrain_tile_dem_coords(self, id.canonical.z)}
	}
}

// Where the tile is in its ancestor at zoom `z` (or itself).
@(private = "file", require_results)
terrain_tile_dem_coords :: proc(self: ^Terrain_Tile, z: u8) -> Dem_Coords {
	canonical := self.id.canonical
	dz := canonical.z - z
	tiles := f32(u32(1) << dz)
	mask := (u32(1) << dz) - 1
	return {scale = 1.0 / tiles, offset = {f32(canonical.x & mask) / tiles, f32(canonical.y & mask) / tiles}}
}

// The terrain tiles that cover a view, the DEM tiles they read and what
// culls them.
//
// Made by `terrain_cover_make`, or by a literal whose `source_id` comes from
// its `allocator`; free it with `terrain_cover_destroy`.
@(private)
Terrain_Cover :: struct {
	// The id of the terrain's raster-dem source.
	source_id:  string, // Owned.
	// The size of the tiles in pixels (`terrain_tile_size`).
	tile_size:  u16,
	// The tiles, nearest the center first.
	tiles:      [dynamic]Terrain_Tile,
	// The tile under the view's center at the cover's zoom, while none of
	// `tiles` is: the camera stands on its DEM. A camera below raised
	// ground looks over it, culling every tile, until it stands on it.
	center:     Maybe(Terrain_Tile),
	// The DEM tiles the source keeps loaded for the tiles and the center,
	// whether or not a layer draws them, nearest the center first, each
	// once.
	dem_tiles:  [dynamic]Data_Tile_ID,
	// The ranges that cull the tiles, and every source's tiles; the next
	// update's cover takes them over.
	ranges:     Elevation_Ranges, // Owned.
	// How the view's lng/lat maps to the world square the tiles are in.
	world:      mln_style.World_Mapping, // Owned.
	// Whether the cover is on the full globe (`projection_transition >= 1`),
	// where every tile lives at wrap 0 and all world copies wrap onto the same
	// sphere.
	full_globe: bool,
	allocator:  runtime.Allocator,
}

// The terrain tiles of `view`, of the raster-dem source `source_id`
// with tiles of `dem_tile_size` and zoom levels `dem_zooms`, culled by
// `ranges`, which this takes ownership of. The tiles bind no DEM until
// `terrain_cover_bind`. Returns memory from `allocator`; free it with
// `terrain_cover_destroy`.
@(private, require_results)
terrain_cover_make :: proc(
	view: ^View,
	source_id: string,
	dem_tile_size: u16,
	dem_zooms: mln_style.Range(u8),
	ranges: Elevation_Ranges,
	allocator := context.allocator,
) -> Terrain_Cover {
	ranges := ranges
	ranges.dem_zoom_delta = dem_zoom_delta(dem_tile_size)
	covering := cover_tiles(view, dem_tile_size, &ranges, context.temp_allocator)
	tiles := make([dynamic]Terrain_Tile, 0, len(covering), allocator)
	for id in covering {
		append(&tiles, Terrain_Tile{id = id})
	}
	// In the world copy that tile 0/0/0 is, on the square's rows.
	center_world := view_center_world(view)
	wraps := mln_style.world_mapping_wraps(view_world(view))
	x := support.rem_euclid(center_world.x, 1.0) if wraps else center_world.x
	center_place := [2]f64{x, support.clamp_nan(center_world.y, 0.0, 1.0)}
	is_covered := false
	for tile in tiles {
		if _, inside := place_in(tile.id.canonical, center_place); inside {
			is_covered = true
			break
		}
	}
	center: Maybe(Terrain_Tile)
	if !is_covered {
		z := cover_zoom(view, dem_tile_size)
		count := f64(u32(1) << z)
		last := (u32(1) << z) - 1
		column := support.saturating_cast(u32, center_place.x * count)
		row := support.saturating_cast(u32, center_place.y * count)
		center = Terrain_Tile {
			id = overscaled_tile_id_with_zxy(z, 0, z, min(column, last), min(row, last)),
		}
	}
	add_dem_reads :: proc(
		tile: ^Terrain_Tile,
		delta: u8,
		dem_zooms: mln_style.Range(u8),
		seen: ^map[Data_Tile_ID]struct{},
		dem_tiles: ^[dynamic]Data_Tile_ID,
	) {
		reads := terrain_tile_dem_reads(tile, delta, dem_zooms)
		for id in terrain_tile_dem_reads_next(&reads) {
			if id not_in seen {
				seen[id] = {}
				append(dem_tiles, id)
			}
		}
	}
	seen := make(map[Data_Tile_ID]struct{}, context.temp_allocator)
	dem_tiles := make([dynamic]Data_Tile_ID, allocator)
	for &tile in tiles {
		add_dem_reads(&tile, ranges.dem_zoom_delta, dem_zooms, &seen, &dem_tiles)
	}
	if tile, uncovered := &center.?; uncovered {
		add_dem_reads(tile, ranges.dem_zoom_delta, dem_zooms, &seen, &dem_tiles)
	}
	return {
		source_id = strings.clone(source_id, allocator),
		tile_size = terrain_tile_size(dem_tile_size),
		tiles = tiles,
		center = center,
		dem_tiles = dem_tiles,
		ranges = ranges,
		world = mln_style.world_mapping_clone(view_world(view)),
		full_globe = camera_view_projection_transition(view) >= 1.0,
		allocator = allocator,
	}
}

// Whoever takes `ranges` out leaves the zero value there.
@(private)
terrain_cover_destroy :: proc(self: ^Terrain_Cover) {
	delete(self.source_id, self.allocator)
	delete(self.tiles)
	delete(self.dem_tiles)
	elevation_ranges_destroy(&self.ranges)
	mln_style.world_mapping_destroy(&self.world)
	self^ = {}
}

// Binds each tile's DEM from the tiles of `dem`, the terrain's source, nil
// where there are none.
@(private)
terrain_cover_bind :: proc(self: ^Terrain_Cover, dem: ^Source_Tiles) {
	for &tile in self.tiles {
		terrain_tile_bind(&tile, dem, self.ranges.dem_zoom_delta, self.ranges.dem_zooms)
	}
	if tile, uncovered := &self.center.?; uncovered {
		terrain_tile_bind(tile, dem, self.ranges.dem_zoom_delta, self.ranges.dem_zooms)
	}
}

// The zoom, with its fraction, that the terrain covers `view` at, over a DEM of
// `dem_tile_size`: that of tiles twice as wide as the DEM's, and as many zooms
// deeper as `terrain_zoom_shift` says, so that tiles read the DEM zooms that they
// would without it, whatever the DEM's size.
@(private = "file", require_results)
requested_terrain_zoom :: proc(view: ^View, dem_tile_size: u16) -> f64 {
	natural := max(u32(dem_tile_size) * 2, 1)
	return(
		view_zoom(view) +
		support.log2(mln_style.TILE_SIZE_D / f64(natural)) +
		f64(terrain_zoom_shift(dem_tile_size)) \
	)
}

// The zoom the terrain covers `view` at, over a DEM of `dem_tile_size`,
// before its tiles get coarser away from the camera.
@(private = "file", require_results)
cover_zoom :: proc(view: ^View, dem_tile_size: u16) -> u8 {
	requested := support.saturating_cast(i32, support.floor(requested_terrain_zoom(view, dem_tile_size)))
	return u8(clamp(requested, 0, i32(terrain_zoom_range(dem_tile_size).max)))
}

// The terrain tiles of `view` over a DEM of `dem_tile_size`, culled by
// `ranges`, nearest the center first. Returns memory from `allocator`.
@(private, require_results)
cover_tiles :: proc(
	view: ^View,
	dem_tile_size: u16,
	ranges: ^Elevation_Ranges,
	allocator := context.allocator,
) -> []Overscaled_Tile_ID {
	z := cover_zoom(view, dem_tile_size)
	parameters := tile_cover_parameters_make(view)
	// The surface is as fine as each tile's size on screen calls for,
	// whatever detail the map keeps of its sources.
	parameters.zoom_tolerance = 0.0
	parameters.requested_zoom = requested_terrain_zoom(view, dem_tile_size)
	return terrain_tile_cover(&parameters, z, terrain_zoom_range(dem_tile_size), nil, ranges, allocator)
}
