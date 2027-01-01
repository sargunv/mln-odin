package mln_builtins

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// Cuts GeoJSON features into vector tiles, as geojson-vt does, from their
// places in the world square that tile 0/0/0 covers, with y down.
//
// `Tile_Index` takes the features once, simplifies their lines for its
// maximum zoom and ranks each point by how much it matters, so that a tile
// at any zoom keeps the points that matter at that zoom. It cuts tiles down
// to a shallow zoom up front, and deeper ones on request, from the nearest
// tile above that it kept the features of. `cut_tile` cuts one tile
// without an index.
//
// A tile of the index that holds a part of a polygon holds the polygon
// whole beside it, if it is under `mln_engine.WHOLE_POLYGON_TILES` tiles across
// and has no more points than a building's footprint
// (`mln_engine.Feature_Parts.whole_polygons`): what a layer lays out over a
// whole polygon, such as a pitched roof, then comes out the same in each tile
// that the polygon reaches into.

// How tiles are cut and written.
//
// The defaults are `TILE_OPTIONS_DEFAULT`.
Tile_Options :: struct {
	// How far simplifying may move a line, in tile units.
	tolerance:    f64,
	// The size of a tile, in tile units.
	extent:       u16,
	// How far past its edges a tile has its features, in tile units.
	buffer:       u16,
	// Whether a line's pieces say where along the line they start and end,
	// for line gradients.
	line_metrics: bool,
}

TILE_OPTIONS_DEFAULT :: Tile_Options {
	tolerance = 3.0,
	extent    = 4096,
	buffer    = 64,
}

// How many tiles across a polygon has to be for a tile that holds a
// part of it not to hold the whole of it too: `mln_engine.WHOLE_POLYGON_TILES`,
// or fewer with a buffer so wide that a whole polygon reaching into it
// could end past the coordinates a tile holds.
@(private = "file", require_results)
tile_options_whole_polygon_tiles :: proc(self: ^Tile_Options) -> f64 {
	extent, buffer := f64(self.extent), f64(self.buffer)
	return support.clamp_nan((f64(max(i16)) - buffer) / extent - 1.0, 0.0, f64(mln_engine.WHOLE_POLYGON_TILES))
}

// How a `Tile_Index` cuts tiles.
//
// The defaults are `GEOJSON_TILE_OPTIONS_DEFAULT`.
Geojson_Tile_Options :: struct {
	tile:             Tile_Options,
	// The deepest zoom with tiles, at most `TILE_MAX_ZOOM`. Its tiles keep
	// every point.
	max_zoom:         u8,
	// The deepest zoom that the index cuts up front.
	index_max_zoom:   u8,
	// The most points that a tile cut up front keeps without being cut
	// further.
	index_max_points: u32,
	// Whether the world wraps around the antimeridian, so that a tile at
	// its left or right edge has what lies past it, from the other side.
	// A world that doesn't ends at the square's edges: the index cuts its
	// features at the tile buffer around the square, and a tile past its
	// last column is empty.
	wrap:             bool,
}

GEOJSON_TILE_OPTIONS_DEFAULT :: Geojson_Tile_Options {
	tile             = TILE_OPTIONS_DEFAULT,
	max_zoom         = 18,
	index_max_zoom   = 5,
	index_max_points = 100_000,
	wrap             = true,
}

// The deepest `Geojson_Tile_Options.max_zoom`. A deeper one counts as this.
TILE_MAX_ZOOM :: u8(31)

// Why a tile can't be cut; nil is success. Compare two with `==`.
Tile_Error :: union {
	Tile_Error_Zoom_Past_Max,
	Tile_Error_Row_Past_End,
}

Tile_Error_Zoom_Past_Max :: distinct u8

Tile_Error_Row_Past_End :: struct {
	z: u8,
	y: u32,
}

tile_error_format :: proc(b: ^strings.Builder, err: Tile_Error) {
	switch e in err {
	case Tile_Error_Zoom_Past_Max:
		fmt.sbprintf(b, "tile zoom %d is past the maximum zoom", u8(e))
	case Tile_Error_Row_Past_End:
		fmt.sbprintf(b, "tile row %d is past the last row of zoom %d", e.y, e.z)
	}
}

// A tile's position. Compared with `==`, and a map key.
@(private)
Tile_Id :: struct {
	z: u8,
	x: u32,
	y: u32,
}

@(private = "file")
TILE_ID_ROOT :: Tile_Id {
	z = 0,
	x = 0,
	y = 0,
}

@(private = "file", require_results)
tile_id_parent :: proc(self: Tile_Id) -> (parent: Tile_Id, ok: bool) {
	if self.z == 0 {
		return {}, false
	}
	return {z = self.z - 1, x = self.x / 2, y = self.y / 2}, true
}

@(private = "file", require_results)
tile_id_child :: proc(self: Tile_Id, dx, dy: u32) -> Tile_Id {
	return {z = self.z + 1, x = self.x * 2 + dx, y = self.y * 2 + dy}
}

// The tile below `self` on the way to `other`, which is below it.
@(private = "file", require_results)
tile_id_child_toward :: proc(self, other: Tile_Id) -> Tile_Id {
	shift := other.z - self.z - 1
	return {z = self.z + 1, x = other.x >> shift, y = other.y >> shift}
}

// Whether `self` is `other` or above it.
@(private = "file", require_results)
tile_id_contains :: proc(self, other: Tile_Id) -> bool {
	return self.z <= other.z && other.x >> (other.z - self.z) == self.x && other.y >> (other.z - self.z) == self.y
}

// A tile that the index cut.
//
// Lives only behind its refcount; its allocator is the index's. Crosses
// threads.
@(private = "file")
Node :: struct {
	using arc: support.Arc,
	features:  ^mln_engine.Feature_Parts, // Strong.
	bbox:      Bbox,
	// Cutting the tiles below holds it, so that they're cut once.
	mutex:     sync.Mutex,
	// The features it was cut from, while the tiles below it aren't cut.
	source:    Feature_Pool, // Owned; guarded by mutex.
}

@(private = "file")
node_destroy :: proc(self: ^Node) {
	support.arc_release(self.features)
	feature_pool_destroy(&self.source)
}

// What cutting tiles takes, which the next tiles of the same zoom use again.
//
// Free it with `cut_scratch_destroy`.
@(private = "file")
Cut_Scratch :: struct {
	// For each zoom, the pools that the tiles below a tile there are cut in.
	levels: [int(TILE_MAX_ZOOM) + 1]^Cut_Level, // Owned.
}

@(private = "file")
Cut_Level :: struct {
	column:   Feature_Pool, // Owned.
	quadrant: Feature_Pool, // Owned.
}

// Frees the levels, which come from `allocator`.
@(private = "file")
cut_scratch_destroy :: proc(self: ^Cut_Scratch, allocator: runtime.Allocator) {
	for level in self.levels {
		if level != nil {
			feature_pool_destroy(&level.column)
			feature_pool_destroy(&level.quadrant)
			free(level, allocator)
		}
	}
	self^ = {}
}

// GeoJSON features, cut into tiles up to a maximum zoom. Tiles can be cut
// from several threads at once.
//
// Must not move once another thread uses it. Free it with
// `tile_index_destroy`. Crosses threads.
Tile_Index :: struct {
	options:   Geojson_Tile_Options,
	mutex:     sync.RW_Mutex,
	tiles:     map[Tile_Id]^Node, // Owned, each value Strong; guarded by mutex.
	allocator: runtime.Allocator,
}

tile_index_destroy :: proc(self: ^Tile_Index) {
	for _, node in self.tiles {
		support.arc_release(node)
	}
	delete(self.tiles)
	self^ = {}
}

// Indexes `features`, whose positions are their places in the world
// square, for tiles. It keeps what lies within the tile buffer above
// and below the square, and in a world that doesn't wrap, beside it.
//
// Borrows `features`. Its tiles, those cut on request too, come from
// `allocator`, which any thread can use; free the index with
// `tile_index_destroy`.
@(require_results)
geojson_tile_index_make :: proc(
	features: []mln_style.Feature(f64, mln_style.Property_Map),
	options: Geojson_Tile_Options,
	allocator := context.allocator,
) -> Tile_Index {
	return tile_index_build(features, nil, nil, options, false, allocator)
}

// `geojson_tile_index_make` for a source in `world`'s square, retaining its
// heights. Takes ownership of `features`, which come from `allocator`.
@(private, require_results)
tile_index_from_source :: proc(
	features: mln_style.Source_Features,
	world: ^mln_style.World_Mapping,
	options: Geojson_Tile_Options,
	allocator := context.allocator,
) -> Tile_Index {
	features := features
	defer mln_style.source_features_destroy(&features)
	heights: []mln_style.Heights
	if list, ok := features.heights.?; ok {
		heights = list[:]
	}
	return tile_index_build(features.features[:], heights, world, options, true, allocator)
}

// `heights` are empty for two-dimensional features, whose `world` may be nil.
// With `take` the properties move out of `features`, as `convert` says.
@(private = "file", require_results)
tile_index_build :: proc(
	features: []mln_style.Feature(f64, mln_style.Property_Map),
	heights: []mln_style.Heights,
	world: ^mln_style.World_Mapping,
	options: Geojson_Tile_Options,
	take: bool,
	allocator: runtime.Allocator,
) -> Tile_Index {
	options := options
	options.max_zoom = min(options.max_zoom, TILE_MAX_ZOOM)
	tile := &options.tile
	all_tolerances: [int(TILE_MAX_ZOOM) + 1]f64
	tolerances := all_tolerances[:int(options.max_zoom) + 1]
	for &squared, z in tolerances {
		tolerance := tile.tolerance / (f64(tile.extent) * support.powi(f64(2.0), i32(z)))
		squared = tolerance * tolerance
	}
	buffer := f64(tile.buffer) / f64(tile.extent)
	converted := convert(features, heights, world, tolerances, tile.line_metrics, take, allocator)
	if options.wrap {
		converted = wrap(converted, buffer, tile.line_metrics, allocator)
	} else {
		converted = clip_to_world(X, converted, buffer, tile.line_metrics, allocator)
	}
	converted = clip_to_world(Y, converted, buffer, tile.line_metrics, allocator)
	defer feature_pool_destroy(&converted)
	index := Tile_Index {
		options   = options,
		tiles     = make(map[Tile_Id]^Node, allocator),
		allocator = allocator,
	}
	scratch: Cut_Scratch
	defer cut_scratch_destroy(&scratch, allocator)
	tile_index_add(&index, &converted, true, feature_pool_bbox(&converted), TILE_ID_ROOT, nil, &scratch)
	return index
}

// The features of tile `x`, `y` at zoom `z`, cut now if they aren't
// yet. Columns wrap around a world that wraps; in one that doesn't, a
// tile past the last column is empty.
//
// A new strong reference, nil only with an `err`; release it with
// `support.arc_release`.
tile_index_tile :: proc(self: ^Tile_Index, z: u8, x, y: u32) -> (features: ^Shared_Tile_Features, err: Tile_Error) {
	parts := tile_index_parts(self, z, x, y) or_return
	defer support.arc_release(parts)
	return support.arc_clone(parts.features), nil
}

// `tile_index_tile`, with the polygons whole that the tile holds a part of.
//
// A new strong reference, nil only with an `err`, whose `features` are not nil
// for an empty tile either; release it with `support.arc_release`.
tile_index_parts :: proc(self: ^Tile_Index, z: u8, x, y: u32) -> (parts: ^mln_engine.Feature_Parts, err: Tile_Error) {
	if z > self.options.max_zoom {
		return nil, Tile_Error_Zoom_Past_Max(z)
	}
	z2 := u64(1) << z
	if u64(y) >= z2 {
		return nil, Tile_Error_Row_Past_End{z = z, y = y}
	}
	if !self.options.wrap && u64(x) >= z2 {
		return feature_parts_default(self.allocator), nil
	}
	// `x % z2` is less than `z2`, at most 2^31.
	id := Tile_Id {
		z = z,
		x = u32(u64(x) % z2),
		y = y,
	}

	for {
		ancestor := id
		node: ^Node // Strong.
		{
			sync.rw_mutex_shared_guard(&self.mutex)
			if found, ok := self.tiles[id]; ok {
				return support.arc_clone(found.features), nil
			}
			// The root tile is always there.
			for {
				ancestor = tile_id_parent(ancestor) or_break
				if found, ok := self.tiles[ancestor]; ok {
					node = support.arc_clone(found)
					break
				}
			}
		}
		if node == nil {
			return feature_parts_default(self.allocator), nil
		}
		defer support.arc_release(node)
		features: Feature_Pool
		defer feature_pool_destroy(&features)
		if sync.guard(&node.mutex) {
			// Another request may have cut the tiles below while this one
			// waited for the lock: then it starts over from them.
			if tile_index_has(self, tile_id_child_toward(ancestor, id)) {
				continue
			}
			features, node.source = node.source, {}
			if len(features.features) > 0 {
				scratch: Cut_Scratch
				defer cut_scratch_destroy(&scratch, self.allocator)
				tile_index_cut_below(self, &features, true, ancestor, node.bbox, id, &scratch)
			}
		}
		sync.rw_mutex_shared_guard(&self.mutex)
		if found, ok := self.tiles[id]; ok {
			return support.arc_clone(found.features), nil
		}
		return feature_parts_default(self.allocator), nil
	}
}

// Whether the index has cut tile `id`.
@(private = "file", require_results)
tile_index_has :: proc(self: ^Tile_Index, id: Tile_Id) -> bool {
	sync.rw_mutex_shared_guard(&self.mutex)
	return id in self.tiles
}

// A new strong reference to the parts of an empty tile, from `allocator`.
@(private, require_results)
feature_parts_default :: proc(allocator := context.allocator) -> ^mln_engine.Feature_Parts {
	parts := mln_engine.Feature_Parts {
		features       = mln_engine.shared_geo_json_features_create(make(Tile_Features, allocator), allocator),
		whole_polygons = make([dynamic]mln_engine.Whole_Polygon, allocator),
		heights        = make([dynamic]mln_style.Heights, allocator),
		line_distances = make([dynamic]Maybe(mln_style.Line_Distances), allocator),
	}
	return support.arc_create(parts, mln_engine.feature_parts_destroy, allocator)
}

// Adds tile `id`, cut from `features`, which `bbox` bounds, and cuts the tiles
// below it: down to `target` with one, or down to the index's limits without.
//
// Where `owned`, the tile may take what `features` holds, from the index's
// allocator, and leave the zero value; else it copies what it keeps.
@(private = "file")
tile_index_add :: proc(
	self: ^Tile_Index,
	features: ^Feature_Pool,
	owned: bool,
	bbox: Bbox,
	id: Tile_Id,
	target: Maybe(Tile_Id),
	scratch: ^Cut_Scratch,
) {
	options := &self.options
	allocator := self.allocator
	tolerance := f64(0.0)
	if id.z < options.max_zoom {
		tolerance = options.tile.tolerance / (support.powi(f64(2.0), i32(id.z)) * f64(options.tile.extent))
	}
	whole_under := tile_options_whole_polygon_tiles(&options.tile) / support.powi(f64(2.0), i32(id.z))
	tile := tile_make(features, id, options.tile.extent, tolerance, whole_under, options.tile.line_metrics, allocator)

	deeper := len(features.features) > 0 && id.z < options.max_zoom
	cut_below := deeper
	if deeper {
		if toward, ok := target.?; ok {
			cut_below = id.z < toward.z && tile_id_contains(id, toward)
		} else {
			cut_below = id.z < options.index_max_zoom && tile.num_points > options.index_max_points
		}
	}
	source: Feature_Pool
	if deeper && !cut_below {
		if owned {
			source, features^ = features^, {}
			feature_pool_shrink(&source)
		} else {
			source = feature_pool_clone(features, allocator)
		}
	}
	parts := mln_engine.Feature_Parts {
		features       = mln_engine.shared_geo_json_features_create(tile.features, allocator),
		whole_polygons = tile.whole_polygons,
		heights        = tile.heights,
		line_distances = tile.line_distances,
	}
	node := support.arc_create(
		Node {
			features = support.arc_create(parts, mln_engine.feature_parts_destroy, allocator),
			bbox = bbox,
			source = source,
		},
		node_destroy,
		allocator,
	)
	defer support.arc_release(node)
	// A request that finds the tile before the tiles below it are cut
	// waits for them.
	if cut_below {
		sync.mutex_lock(&node.mutex)
	}
	defer if cut_below {
		sync.mutex_unlock(&node.mutex)
	}
	if sync.guard(&self.mutex) {
		// A tile is cut once, so none is replaced.
		self.tiles[id] = support.arc_clone(node)
	}
	if cut_below {
		tile_index_cut_below(self, features, owned, id, bbox, target, scratch)
	}
}

// Cuts the four tiles below tile `id` from `features`, its features,
// which `bbox` bounds. Where `owned`, it frees them as soon as it has cut them
// apart, and leaves the zero value.
@(private = "file")
tile_index_cut_below :: proc(
	self: ^Tile_Index,
	features: ^Feature_Pool,
	owned: bool,
	id: Tile_Id,
	bbox: Bbox,
	target: Maybe(Tile_Id),
	scratch: ^Cut_Scratch,
) {
	line_metrics := self.options.tile.line_metrics
	z2 := support.powi(f64(2.0), i32(id.z))
	p := 0.5 * f64(self.options.tile.buffer) / f64(self.options.tile.extent)
	// The tiles below are half as wide.
	whole := 0.5 * tile_options_whole_polygon_tiles(&self.options.tile) / z2
	level := scratch.levels[id.z]
	if level == nil {
		pools := Cut_Level{feature_pool_make(self.allocator), feature_pool_make(self.allocator)}
		level = new_clone(pools, self.allocator)
		scratch.levels[id.z] = level
	}
	none := Feature_Pool{}
	for dx in u32(0) ..< 2 {
		x := f64(id.x) + 0.5 * f64(dx)
		x1, x2 := (x - p) / z2, (x + 0.5 + p) / z2
		column, column_bbox := clipped_pool(X, features, x1, x2, bbox, whole, line_metrics, &level.column, &none)
		if dx == 1 && owned && column != features {
			feature_pool_destroy(features)
		}
		for dy in u32(0) ..< 2 {
			y := f64(id.y) + 0.5 * f64(dy)
			y1, y2 := (y - p) / z2, (y + 0.5 + p) / z2
			quadrant, quadrant_bbox := clipped_pool(
				Y,
				column,
				y1,
				y2,
				column_bbox,
				whole,
				line_metrics,
				&level.quadrant,
				&none,
			)
			child := tile_id_child(id, dx, dy)
			tile_index_add(self, quadrant, false, quadrant_bbox, child, target, scratch)
		}
	}
}

// The features that `tile_clip` leaves of `src`, and their bounds: `src`, `out`, or
// `none`, an empty pool.
@(private = "file", require_results)
clipped_pool :: proc(
	$AXIS: int,
	src: ^Feature_Pool,
	k1, k2: f64,
	bbox: Bbox,
	whole_under: f64,
	line_metrics: bool,
	out, none: ^Feature_Pool,
) -> (
	^Feature_Pool,
	Bbox,
) {
	result, clipped := tile_clip(AXIS, src, k1, k2, bbox, whole_under, line_metrics, out)
	switch result {
	case .Borrowed:
		return src, bbox
	case .Empty:
		return none, BBOX_EMPTY
	case .Clipped:
		return out, clipped
	}
	return none, BBOX_EMPTY
}

// `wrap`, under a name that `cut_tile`'s parameter doesn't hide.
@(private = "file", require_results)
wrap_features :: proc(
	features: Feature_Pool,
	buffer: f64,
	line_metrics: bool,
	allocator: runtime.Allocator,
) -> Feature_Pool {
	return wrap(features, buffer, line_metrics, allocator)
}

// Cuts tile `x`, `y` at zoom `z` from `features`, whose positions are their
// places in the world square, without an index. `wrap` also gives it what
// lies past the antimeridian. `clip` cuts away what lies past its buffer;
// without it, the tile also keeps what lies farther, up to the coordinates
// that its layers' vertices hold, which is about two tiles before its edges
// and one after them. A vertex past those would move onto them one axis at
// a time, and bend its line. The tile has no polygon whole beside a part of
// it, as an index's tiles do.
//
// Borrows `features`. Returns memory from `allocator`; free it with
// `tile_features_destroy`.
@(require_results)
cut_tile :: proc(
	features: []mln_style.Feature(f64, mln_style.Property_Map),
	z: u8,
	x, y: u32,
	options: ^Tile_Options,
	wrap: bool,
	clip: bool,
	allocator := context.allocator,
) -> Tile_Features {
	z2 := support.powi(f64(2.0), i32(z))
	tolerance := options.tolerance / f64(options.extent) / z2
	buffer := f64(options.buffer) / f64(options.extent)
	converted := convert(features, nil, nil, {tolerance * tolerance}, options.line_metrics, false, allocator)
	if wrap {
		converted = wrap_features(converted, buffer, options.line_metrics, allocator)
	}
	defer feature_pool_destroy(&converted)
	// How far before and after the tile's edges a vertex holds a coordinate,
	// in tiles: half an `i16`'s range, as a vertex keeps a flag beside it. A
	// buffer wider than that is cut there too.
	extent := f64(options.extent)
	before, after := -f64(min(i16) / 2) / extent, f64(max(i16) / 2) / extent - 1.0
	if clip || options.line_metrics {
		before, after = support.min_num(buffer, before), support.min_num(buffer, after)
	}
	bbox := feature_pool_bbox(&converted)
	line_metrics := options.line_metrics
	x1, x2 := (f64(x) - before) / z2, (f64(x) + 1.0 + after) / z2
	y1, y2 := (f64(y) - before) / z2, (f64(y) + 1.0 + after) / z2
	none, column_pool, cut_pool := Feature_Pool{}, feature_pool_make(allocator), feature_pool_make(allocator)
	defer feature_pool_destroy(&column_pool)
	defer feature_pool_destroy(&cut_pool)
	column: ^Feature_Pool
	column, bbox = clipped_pool(X, &converted, x1, x2, bbox, NONE_WHOLE, line_metrics, &column_pool, &none)
	cut, _ := clipped_pool(Y, column, y1, y2, bbox, NONE_WHOLE, line_metrics, &cut_pool, &none)
	tile := tile_make(cut, {z = z, x = x, y = y}, options.extent, tolerance, NONE_WHOLE, line_metrics, allocator)
	delete(tile.whole_polygons) // Empty: `NONE_WHOLE` keeps none.
	delete(tile.heights) // Empty: the features have none.
	delete(tile.line_distances)
	return tile.features
}
