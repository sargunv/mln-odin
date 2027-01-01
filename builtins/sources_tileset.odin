package mln_builtins

import "base:intrinsics"
import "base:runtime"
import "core:bytes"
import "core:strings"
import "core:time"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// Vector, raster and raster-dem sources: a source loads the TileJSON at its
// URL, or else takes the tileset the style lists, the style's members
// winning, and its tiles load through the map's file source. A tile's first
// request only looks in the cache; a required tile then asks the network,
// unless it has data from there that never expires. The network request stays
// open while the tile is required: the file source answers it again as it
// retries an error or revalidates data that expired. The cache's copy shows at
// once unless caching rules forbid using it stale; then the tile holds it back
// until a 304 renews it.

// The engine half of the vector source type, whose style half is
// `mln_style.Vector_Source_Type`.
@(rodata)
vector_source_type := mln_engine.Source_Type_Type(mln_style.Vector_Source_Type, mln_style.Tileset) {
	load = load,
	describe = proc(
		options: ^mln_style.Tileset_Source_Options,
		world: ^mln_style.World_Mapping,
		data: mln_engine.Data,
		respond: support.Task(mln_engine.Described(mln_style.Tileset)),
	) {
		describe(mln_style.Vector_Kind, options, data, respond)
	},
	metadata_changed = tileset_source_metadata_changed,
	attribution = tileset_source_attribution,
	offline = offline,
	offline_tileset = tileset_source_offline_tileset,
	supply = proc(source: ^mln_style.Source, allocator: runtime.Allocator) -> mln_engine.Supply {
		return tilesets_supply(.Vector, allocator)
	},
	destroy_description = mln_style.tileset_destroy,
}

// The engine half of the raster source type.
@(rodata)
raster_source_type := mln_engine.Source_Type_Type(mln_style.Raster_Source_Type, mln_style.Tileset) {
	load = load,
	describe = proc(
		options: ^mln_style.Tileset_Source_Options,
		world: ^mln_style.World_Mapping,
		data: mln_engine.Data,
		respond: support.Task(mln_engine.Described(mln_style.Tileset)),
	) {
		describe(mln_style.Raster_Kind, options, data, respond)
	},
	metadata_changed = tileset_source_metadata_changed,
	attribution = tileset_source_attribution,
	offline = offline,
	offline_tileset = tileset_source_offline_tileset,
	supply = proc(source: ^mln_style.Source, allocator: runtime.Allocator) -> mln_engine.Supply {
		return tilesets_supply(.Raster, allocator)
	},
	destroy_description = mln_style.tileset_destroy,
}

// The engine half of the raster-dem source type.
@(rodata)
raster_dem_source_type := mln_engine.Source_Type_Type(mln_style.Raster_Dem_Source_Type, mln_style.Tileset) {
	load = load,
	describe = proc(
		options: ^mln_style.Tileset_Source_Options,
		world: ^mln_style.World_Mapping,
		data: mln_engine.Data,
		respond: support.Task(mln_engine.Described(mln_style.Tileset)),
	) {
		describe(mln_style.Raster_Dem_Kind, options, data, respond)
	},
	metadata_changed = tileset_source_metadata_changed,
	attribution = tileset_source_attribution,
	offline = offline,
	offline_tileset = tileset_source_offline_tileset,
	supply = proc(source: ^mln_style.Source, allocator: runtime.Allocator) -> mln_engine.Supply {
		return tilesets_supply(.Dem, allocator)
	},
	destroy_description = mln_style.tileset_destroy,
}

// A source's tiles of the kind `tiles`, which come from `allocator`.
@(private = "file")
tilesets_supply :: proc(tiles: Tiles, allocator: runtime.Allocator) -> mln_engine.Supply {
	return mln_engine.supply_tiles(tilesets_make(tiles, allocator), &tilesets_type, allocator)
}

// Either may be nil.
@(private = "file")
tileset_source_metadata_changed :: proc(old, new_: ^mln_style.Tileset) -> bool {
	if old == nil || new_ == nil {
		return old != new_
	}
	return !mln_style.tileset_equal(old, new_)
}

@(private = "file")
tileset_source_attribution :: proc(
	source: ^mln_style.Source_Data(mln_style.Tileset_Source_Type($K)),
	allocator: runtime.Allocator,
) -> (
	text: string,
	ok: bool,
) {
	tileset := mln_style.source_data_description(source, mln_style.Tileset)
	if tileset == nil {
		return
	}
	return strings.clone(tileset.attribution, allocator), true
}

// The error lives in temp memory.
@(private = "file")
tileset_source_offline_tileset :: proc(
	source: ^mln_style.Source_Data(mln_style.Tileset_Source_Type($K)),
	tilejson: []u8,
	allocator: runtime.Allocator,
) -> (
	tileset: mln_style.Tileset,
	err: Maybe(string),
) {
	return mln_style.tileset_source_options_tileset_with_tilejson(
		&source.options,
		tilejson,
		mln_style.tileset_kind_info(K).layer_kind,
		allocator,
	)
}

// The TileJSON at the source's URL, or else the tileset the style lists.
// Returns memory from `allocator`; free it with
// `mln_engine.source_loading_load_destroy`.
@(private = "file")
load :: proc(
	source: ^mln_style.Source_Data(mln_style.Tileset_Source_Type($K)),
	allocator: runtime.Allocator,
) -> mln_engine.Source_Loading_Load(mln_style.Tileset) {
	if url, ok := source.options.url.?; ok {
		return mln_engine.Fetch(mln_engine.Fetch_Source(strings.clone(url, allocator)))
	}
	return mln_style.tileset_from_partial_tileset(mln_style.partial_tileset_clone(&source.options.tileset, allocator))
}

// The tileset of the TileJSON `data`, with the style's members over its. Takes
// ownership of `data`, if there is any, and `respond` on every path.
@(private = "file")
describe :: proc(
	$K: typeid,
	options: ^mln_style.Tileset_Source_Options,
	data: mln_engine.Data,
	respond: support.Task(mln_engine.Described(mln_style.Tileset)),
) {
	defer support.arc_release(data)
	respond := respond
	described: mln_engine.Described(mln_style.Tileset)
	if data == nil {
		described.err = mln_style.error_failed("unexpectedly empty TileJSON")
	} else {
		tileset, err := mln_style.tileset_source_options_tileset_with_tilejson(
			options,
			data.bytes[:],
			mln_style.tileset_kind_info(K).layer_kind,
		)
		if message, failed := err.?; failed {
			described.err = mln_style.error_failed(message)
		} else {
			described.value = tileset
		}
	}
	support.task_run(&respond, described)
}

// Returns memory from `allocator`; free it with
// `mln_engine.offline_resources_destroy`.
@(private = "file")
offline :: proc(
	source: ^mln_style.Source_Data(mln_style.Tileset_Source_Type($K)),
	allocator: runtime.Allocator,
) -> mln_engine.Offline_Resources {
	options := &source.options
	tile_size, round_zoom := options.tile_size, K != mln_style.Vector_Kind
	if url, ok := options.url.?; ok {
		return mln_engine.Offline_Resources_Tile_Json{strings.clone(url, allocator), tile_size, round_zoom}
	}
	if tileset, ok := mln_style.tileset_source_options_inline_tileset(options, allocator); ok {
		return mln_engine.Offline_Resources_Tiles{tileset, tile_size, round_zoom}
	}
	return mln_engine.Offline_Resources_None{}
}

// The kinds of tiles a tileset's are, which decide what a tile's data
// delivers and how a view covers them.
@(private = "file")
Tiles :: enum u8 {
	// Vector tiles: always the default size, in the encoding that the
	// tileset names, cut past the tileset's last zoom.
	Vector,
	Raster,
	Dem,
}

// A tile's payload, and the data at the tileset's last zoom that the tile
// holds for the tiles cut from it, if it is that data.
@(private = "file")
Payload_Held :: struct {
	payload:  mln_engine.Tile_Payload, // Owned.
	ancestor: ^mln_engine.Ancestor, // Strong; may be nil.
}

// How many zooms, up to the map's last, draw a vector tileset's tiles
// scaled up. The zooms between the tileset's last and these have tiles cut
// from its tiles.
@(private = "file")
OVERSCALED_ZOOMS :: u8(4)

@(private = "file")
Vector_Tile_Encoding :: enum u8 {
	Mvt,
	Mlt,
}

// `data`, whose features take their ids from the properties that
// `promote_id` names; not ok if the build leaves out the tile's decoder.
//
// Takes ownership of `data`; borrows `promote_id`, which may be nil and of
// which the tile takes a reference of its own. Returns memory from `allocator`;
// free it with `mln_engine.tile_tile_data_destroy`.
@(private = "file", require_results)
vector_tile_encoding_decode :: proc(
	self: Vector_Tile_Encoding,
	data: mln_engine.Data,
	promote_id: ^mln_style.Shared_Promote_Id,
	allocator := context.allocator,
) -> (
	decoded: mln_engine.Tile_Tile_Data,
	ok: bool,
) {
	shared := support.arc_clone(promote_id)
	switch self {
	case .Mvt:
		return mln_engine.tile_tile_data_from_mvt(data, shared, allocator)
	case .Mlt:
		return mln_engine.tile_tile_data_from_mlt(data, shared, allocator)
	}
	return
}

// A tileset source's tiles: the tileset of the source's last version, and
// what the tiles load from. Make it with `tilesets_make`; free it with
// `tilesets_destroy`.
@(private = "file")
Tilesets :: struct {
	tiles:           Tiles,
	tileset:         Maybe(mln_style.Tileset), // Owned.
	// nil while the source has no tiles.
	data:            Maybe(Tileset_Data), // Owned.
	// What the source's last version says of network requests.
	params:          Network_Params,
	// Bumped whenever `params` changes so retained tiles refresh open network
	// requests.
	version:         u64,
	// The map's pixel ratio, which raster tiles' resources ask for.
	pixel_ratio:     f32,
	// The tile matrix set of the map's world as of the last update, whose
	// units the tiles' `{bbox}` is in.
	tile_matrix_set: mln_style.Tile_Matrix_Set,
	// That of the tilesets it copies and of its tiles' data, which any thread
	// may free to.
	allocator:       runtime.Allocator,
}

@(private = "file")
tilesets_destroy :: proc(self: ^Tilesets) {
	if tileset, ok := &self.tileset.?; ok {
		mln_style.tileset_destroy(tileset)
	}
	tilesets_clear_data(self)
	self^ = {}
}

// How a tile's network requests keep its data fresh, as its source says.
@(private)
Network_Params :: struct {
	// How long a tile waits before it loads again after its data expires.
	minimum_update_interval: time.Duration,
	// Whether the tile's data stays out of the offline cache.
	volatile:                bool,
}

@(private = "file")
network_params_of :: proc(common: ^mln_style.Source_Common) -> Network_Params {
	return {minimum_update_interval = common.minimum_tile_update_interval, volatile = common.volatile}
}

// What a tileset source's tiles load from. Free it with `tileset_data_destroy`.
@(private = "file")
Tileset_Data :: struct {
	tileset:     mln_style.Tileset, // Owned.
	encoding:    Vector_Tile_Encoding,
	promote_id:  ^mln_style.Shared_Promote_Id, // Strong; may be nil.
	file_source: ^mln_engine.File_Source, // Strong; may be nil.
	ancestors:   Ancestors, // Owned.
	// The `Tilesets`': that of the tiles' data.
	allocator:   runtime.Allocator,
}

@(private = "file")
tileset_data_destroy :: proc(self: ^Tileset_Data) {
	mln_style.tileset_destroy(&self.tileset)
	support.arc_release(self.promote_id)
	mln_engine.file_source_release(self.file_source)
	ancestors_destroy(&self.ancestors)
	self^ = {}
}

// Allocates nothing until it is updated; free it with `tilesets_destroy`.
@(private = "file")
tilesets_make :: proc(tiles: Tiles, allocator := context.allocator) -> Tilesets {
	return {
		tiles = tiles,
		pixel_ratio = 1.0,
		tile_matrix_set = mln_style.TILE_MATRIX_SET_WEB_MERCATOR,
		allocator = allocator,
	}
}

@(private = "file")
tilesets_clear_data :: proc(self: ^Tilesets) {
	if data, ok := &self.data.?; ok {
		tileset_data_destroy(data)
	}
	self.data = nil
}

// Starts a new tile's loading, whose first request only looks in the
// cache, even for a required tile, so that it can go on if the tile
// becomes optional.
@(private = "file")
tilesets_start_loading :: proc(self: ^Tilesets, tile: ^Tileset_Tile, cx: ^mln_engine.Load_Context) {
	data, ok := &self.data.?
	if !ok {
		return
	}
	if data.file_source == nil {
		fail(tile, mln_style.error_failed("Can't load tile."), cx)
	} else if mln_engine.file_source_supports_cache_only(data.file_source) {
		tilesets_request(self, tile, .Cache, cx)
	}
}

// Requests the tile's data with `method`, unless it can take it from
// another tile's in memory. A required tile that takes data from
// memory that expires still asks the network, which the file source
// holds until the data expires.
@(private = "file")
tilesets_request :: proc(self: ^Tilesets, tile: ^Tileset_Tile, method: Method, cx: ^mln_engine.Load_Context) {
	method := method
	if !tileset_tile_is_fresh(tile, mln_engine.now()) && tilesets_take_in_memory(self, tile, cx) {
		if mln_engine.load_context_necessity(cx) != .Required || tileset_tile_has_lasting_data(tile) {
			return
		}
		method = .Network
	}
	file_source: ^mln_engine.File_Source
	if data, ok := &self.data.?; ok {
		file_source = data.file_source
	}
	if file_source == nil {
		fail(tile, mln_style.error_failed("Can't load tile."), cx)
		return
	}
	mln_engine.load_context_report(cx, .Requested_From_Cache if method == .Cache else .Requested_From_Network)
	replier := mln_engine.load_context_begin_load(cx)
	// A cache-only request answers once; a network request stays open
	// while the tile is required.
	request: mln_engine.Request
	responder: mln_engine.Responder
	switch method {
	case .Cache:
		callback := support.task_make(replier, proc(replier: ^mln_engine.Replier, response: mln_engine.Response) {
				mln_engine.replier_send(replier, response, mln_engine.response_destroy)
			}, mln_engine.replier_destroy, self.allocator)
		request, responder = mln_engine.request_once(callback, self.allocator)
	case .Network:
		callback := support.closure_create(replier, proc(env: rawptr, response: mln_engine.Response) {
				mln_engine.replier_send((^mln_engine.Replier)(env), response, mln_engine.response_destroy)
			}, mln_engine.replier_destroy, self.allocator)
		request, responder = mln_engine.request_make(callback, self.allocator)
	}
	params := self.params
	mln_engine.file_source_load(file_source, tileset_tile_resource_for(tile, method, params), responder)
	// Every caller stops the tile's request before it makes another.
	assert(tileset_tile_is_idle(tile), "one request at a time")
	// A new request's errors are a new streak, which fails the tile.
	tile.failed = false
	switch method {
	case .Cache:
		tile.fetch = Fetch_Cache{request}
	case .Network:
		tile.fetch = Fetch_Network{request, params}
	}
}

// A tile whose data at its tileset's last zoom another tile's load
// brought fresh from the network, whether a tile cut from it or the
// tile itself, takes its data from that, as that load's answer, instead
// of loading it again.
@(private = "file")
tilesets_take_in_memory :: proc(self: ^Tilesets, tile: ^Tileset_Tile, cx: ^mln_engine.Load_Context) -> bool {
	data := (&self.data.?) or_return
	if self.tiles != .Vector {
		return false
	}
	taken, fetched := tileset_data_in_memory(
		data,
		mln_engine.load_context_id(cx),
		tile.resource.url,
		mln_engine.now(),
		self.allocator,
	) or_return
	// The prior takes over the etag.
	tileset_tile_set_prior(
		tile,
		{modified = fetched.modified, etag = fetched.etag, caching = fetched.caching, allocator = self.allocator},
	)
	tileset_tile_took(tile, fetched.modified, fetched.caching, true, cx)
	tile.data_hash = nil
	tileset_tile_set_held(tile, taken.ancestor)
	mln_engine.load_context_deliver(cx, taken.payload)
	return true
}

// Takes a copy of the tile's data that a request with `method`
// brought, which caching rules allow it to show: new data, or, for a
// 304, the data it has. The same bytes as the data it has count as a
// 304. Borrows `res`.
@(private = "file")
tilesets_take_response :: proc(
	self: ^Tilesets,
	tile: ^Tileset_Tile,
	method: Method,
	res: ^mln_engine.Response,
	cx: ^mln_engine.Load_Context,
) {
	from_network := method == .Network
	tileset_tile_took(tile, res.modified, res.caching, from_network, cx)
	hash: Maybe(u64)
	if data := mln_engine.response_data(res); data != nil {
		hash = mln_style.hash_bytes(data.bytes[:])
	}
	unchanged := mln_engine.response_is_not_modified(res) || (hash != nil && tile.data_hash == hash)
	if !unchanged {
		tile.data_hash = hash
	}
	mln_engine.load_context_report(cx, .Load_From_Network if from_network else .Load_From_Cache)
	if unchanged {
		mln_engine.load_context_keep_data(cx)
	} else if data, ok := &self.data.?; ok {
		// The tile lets go of the data it held only now, so that the same data
		// brought again is shared with it.
		tileset_tile_set_held(tile, tileset_data_deliver(data, self.tiles, cx, tile.resource.url, res, from_network))
	}
}

@(private = "file", rodata)
tilesets_type := mln_engine.Tile_Origin_Type(Tilesets, Tileset_Tile, mln_engine.Response) {
	kind           = tilesets_kind,
	source_version = tilesets_source_version,
	update         = tilesets_update,
	start          = tilesets_start,
	receive        = tilesets_receive,
	set_necessity  = tilesets_set_necessity,
	refresh        = tilesets_refresh,
	retry          = tilesets_retry,
	failed         = tilesets_failed,
	destroy        = tilesets_destroy,
	destroy_tile   = tileset_tile_destroy,
	destroy_reply  = mln_engine.response_destroy,
}

@(private = "file")
tilesets_kind :: proc(self: ^Tilesets) -> mln_engine.Tile_Kind {
	switch self.tiles {
	case .Vector:
		return .Geometry
	case .Raster:
		return .Raster
	case .Dem:
		return .Dem
	}
	return {}
}

@(private = "file")
tilesets_source_version :: proc(self: ^Tilesets) -> u64 {
	return self.version
}

// Takes in a version of the source and returns its cover.
@(private = "file")
tilesets_update :: proc(self: ^Tilesets, update: ^mln_engine.Origin_Update) -> Maybe(mln_engine.Cover) {
	source := mln_engine.origin_update_source(update)
	options: ^mln_style.Tileset_Source_Options
	loaded: ^mln_style.Tileset
	switch self.tiles {
	case .Vector:
		data := mln_style.source_data_recover(mln_style.Vector_Source_Type, source)
		if data == nil {
			return nil
		}
		options, loaded = &data.options, mln_style.source_data_description(data, mln_style.Tileset)
	case .Raster:
		data := mln_style.source_data_recover(mln_style.Raster_Source_Type, source)
		if data == nil {
			return nil
		}
		options, loaded = &data.options, mln_style.source_data_description(data, mln_style.Tileset)
	case .Dem:
		data := mln_style.source_data_recover(mln_style.Raster_Dem_Source_Type, source)
		if data == nil {
			return nil
		}
		options, loaded = &data.options, mln_style.source_data_description(data, mln_style.Tileset)
	}
	params := network_params_of(&source.common)
	if params != self.params {
		self.params = params
		self.version += 1
	}
	map_ := mln_engine.origin_update_map(update)
	previous_pixel_ratio := self.pixel_ratio
	self.pixel_ratio = map_.pixel_ratio
	// In Continuous mode, keep the existing tiles if the new tileset is
	// not yet available, thus providing smart style transitions without
	// flickering. In other modes, allow clearing the tiles first, before
	// the early return in order to avoid render tests being flaky.
	can_update_tileset := loaded != nil || map_.mode != .Continuous
	tileset, ok := &self.tileset.?
	if can_update_tileset && tileset_source_metadata_changed(tileset, loaded) {
		if ok {
			mln_style.tileset_destroy(tileset)
		}
		self.tileset = nil
		if loaded != nil {
			self.tileset = mln_style.tileset_clone(loaded, self.allocator)
		}
		// TODO: this removes existing buckets, and will cause flickering.
		// Should instead refresh tile data in place.
		mln_engine.origin_update_clear_tiles(update)
		tilesets_clear_data(self)
	}
	// A tileset without tiles makes no tiles, and the source counts as
	// loaded until its tiles are set.
	tileset, ok = &self.tileset.?
	if !ok || len(tileset.tiles) == 0 {
		return nil
	}
	// A tile's `{bbox}` depends on the map's grid, and `{ratio}` switches
	// between 1x and `@2x` at pixel_ratio > 1.0; reload tiles when either changes.
	any_tile_contains :: proc(tileset: ^mln_style.Tileset, token: string) -> bool {
		for url in tileset.tiles {
			if strings.contains(url, token) {
				return true
			}
		}
		return false
	}
	tile_matrix_set := mln_style.world_mapping_tile_matrix_set(&map_.world)
	grid_changed := self.tile_matrix_set != tile_matrix_set && any_tile_contains(tileset, "{bbox}")
	ratio_changed := (previous_pixel_ratio > 1.0) != (self.pixel_ratio > 1.0) && any_tile_contains(tileset, "{ratio}")
	if grid_changed || ratio_changed {
		mln_engine.origin_update_clear_tiles(update)
	}
	self.tile_matrix_set = tile_matrix_set
	vector := self.tiles == .Vector
	mln_engine.origin_update_set_sparse(update, !vector || tileset.sparse)
	// The encoding is decided once, from the first tileset.
	encoding: Vector_Tile_Encoding = .Mlt if vector && tileset.vector_encoding == .Mlt else .Mvt
	file_source := map_.file_source
	promote_id := options.promote_id
	data, has_data := &self.data.?
	if has_data && !same_promote_id(data.promote_id, promote_id) {
		// The tiles' features have other ids.
		mln_engine.origin_update_clear_tiles(update)
	}
	current :=
		has_data &&
		mln_style.tileset_equal(&data.tileset, tileset) &&
		data.encoding == encoding &&
		same_promote_id(data.promote_id, promote_id) &&
		data.file_source == file_source
	if !current {
		made := Tileset_Data {
			tileset     = mln_style.tileset_clone(tileset, self.allocator),
			encoding    = encoding,
			promote_id  = support.arc_clone(promote_id),
			file_source = mln_engine.file_source_retain(file_source),
			ancestors   = ancestors_default(self.allocator),
			allocator   = self.allocator,
		}
		tilesets_clear_data(self)
		self.data = made
	}
	if self.tiles == .Dem {
		raster_encoding := tileset.raster_encoding.? or_else mln_style.Raster_Encoding_Mapbox{}
		mln_engine.origin_update_set_encoding(update, raster_encoding)
	}
	tile_size := mln_style.TILE_SIZE_I if vector else options.tile_size
	zoom_range := tileset.zoom_range
	if vector {
		// Past the tileset's last zoom, tiles are cut from its tiles until
		// the last few zooms the map can reach, which draw them scaled up.
		max_zoom := support.saturating_cast(i32, support.floor(map_.max_zoom)) - i32(OVERSCALED_ZOOMS)
		zoom_range.max = max(zoom_range.max, u8(clamp(max_zoom, 0, i32(max(u8)))))
	}
	return mln_engine.Cover {
		tile_size  = tile_size,
		zoom_range = zoom_range,
		bounds     = tileset.bounds,
		round_zoom = !vector,
		// A DEM tile is the same at every zoom past the maxzoom, so the map draws
		// it larger rather than load it again.
		overscale  = vector,
		prefetch   = true,
	}
}

// Free the tile with `tileset_tile_destroy`.
@(private = "file")
tilesets_start :: proc(self: ^Tilesets, cx: ^mln_engine.Load_Context) -> Tileset_Tile {
	// The source makes no tiles while it has no data, nor of a tileset
	// without tiles: such a tile can't load.
	url := ""
	canonical := mln_engine.load_context_id(cx).canonical
	scheme: mln_style.Scheme
	encoding: Vector_Tile_Encoding = .Mvt
	if data, ok := &self.data.?; ok {
		tileset := &data.tileset
		if len(tileset.tiles) > 0 {
			url = tileset.tiles[0]
		}
		canonical = loaded_tile(tileset, mln_engine.load_context_id(cx))
		scheme, encoding = tileset.scheme, data.encoding
	}
	format: mln_engine.Tile_Format = .Image
	if self.tiles == .Vector {
		format = .Mvt if encoding == .Mvt else .Mlt
	}
	resource := mln_engine.resource_tile(
		url,
		self.pixel_ratio,
		canonical.x,
		canonical.y,
		canonical.z,
		{scheme = scheme, tile_matrix_set = self.tile_matrix_set},
		format,
		.Cache_Only,
		self.allocator,
	)
	mln_engine.request_order_destroy(&resource.order)
	resource.order = mln_engine.load_context_order(cx)
	tile := Tileset_Tile {
		resource = resource,
	}
	tilesets_start_loading(self, &tile, cx)
	return tile
}

// Applies a response to the tile's request: a cache-only request's
// is followed by a network one while the tile is required. A network
// request stays open: the file source answers it again after an error,
// and when the data expires. Takes ownership of `res`.
@(private = "file")
tilesets_receive :: proc(
	self: ^Tilesets,
	tile: ^Tileset_Tile,
	res: mln_engine.Response,
	cx: ^mln_engine.Load_Context,
) {
	res := res
	switch _ in tile.fetch {
	case Fetch_Idle:
		mln_engine.response_destroy(&res)
		return
	case Fetch_Network:
		if error := mln_engine.response_error_ref(&res); error != nil && error.reason != .Not_Found {
			// A streak of errors reports once. The request stays open,
			// for the file source's retry.
			failed := tile.failed
			tile.failed = true
			if !failed {
				tileset_tile_drop_data(tile)
				mln_engine.load_context_fail_retrying(cx, mln_style.error_failed(error.message))
			}
			mln_engine.response_destroy(&res)
			return
		}
		tile.failed = false
		resolved := tileset_tile_resolve_network_response(tile, res)
		defer mln_engine.response_destroy(&resolved)
		tilesets_take_response(self, tile, .Network, &resolved, cx)
		return
	case Fetch_Cache:
	}
	// A cache-only request answers once.
	tileset_tile_stop(tile)
	mln_engine.load_context_tried_optional(cx)
	mln_engine.load_context_changed(cx)
	// A cache-only request that found nothing isn't an error. A copy
	// shows while it revalidates unless its caching rules forbid that;
	// then the tile holds it back for the network request to revalidate.
	// An empty copy has nothing to hold back: the network loads anew.
	decision := mln_engine.evaluate_cached(res, mln_engine.now(), self.allocator)
	switch &d in decision {
	case mln_engine.Cache_Decision_Use_And_Revalidate:
		tileset_tile_set_prior(tile, d.prior)
		tilesets_take_response(self, tile, .Cache, &d.response, cx)
		mln_engine.response_destroy(&d.response)
	case mln_engine.Cache_Decision_Withhold_And_Revalidate:
		tileset_tile_set_prior(tile, d.prior)
	case mln_engine.Cache_Decision_Miss:
	}
	if mln_engine.load_context_necessity(cx) == .Required && tileset_tile_is_idle(tile) {
		tilesets_request(self, tile, .Network, cx)
	}
}

// A required tile asks the network, unless it has data from there that
// never expires; an optional one stops a network request, with the file
// source's retries and revalidations.
@(private = "file")
tilesets_set_necessity :: proc(
	self: ^Tilesets,
	tile: ^Tileset_Tile,
	previous: Maybe(mln_engine.Tile_Necessity),
	cx: ^mln_engine.Load_Context,
) {
	if mln_engine.load_context_necessity(cx) == .Required {
		if tileset_tile_is_idle(tile) && !tileset_tile_has_lasting_data(tile) {
			tilesets_request(self, tile, .Network, cx)
		}
	} else if tileset_tile_is_requesting_network(tile) {
		// Only a network-only request is aborted.
		tileset_tile_stop(tile)
	}
}

// Restarts an open network request whose parameters no longer match the
// source's current `Network_Params`.
@(private = "file")
tilesets_refresh :: proc(self: ^Tilesets, tile: ^Tileset_Tile, cx: ^mln_engine.Load_Context) -> bool {
	if network, ok := &tile.fetch.(Fetch_Network); ok && network.params != self.params {
		tileset_tile_stop(tile)
		tilesets_request(self, tile, .Network, cx)
	}
	return true
}

// Requests a tile whose network request's last answer was an error
// again, now rather than after the file source's backoff.
@(private = "file")
tilesets_retry :: proc(self: ^Tilesets, tile: ^Tileset_Tile, cx: ^mln_engine.Load_Context) {
	if tile.failed {
		tileset_tile_stop(tile)
		tilesets_request(self, tile, .Network, cx)
	}
}

// The tile's data failed to lay out or decode: it isn't fresh, so the
// tile loads it again when required again, and no longer holds it for
// the tiles cut from it.
@(private = "file")
tilesets_failed :: proc(self: ^Tilesets, tile: ^Tileset_Tile, cx: ^mln_engine.Load_Context) {
	tileset_tile_drop_data(tile)
}

// Fails the tile with `error`. Its data isn't fresh: the tile loads it
// again when required again, and no longer holds it for the tiles cut from
// it.
@(private = "file")
fail :: proc(tile: ^Tileset_Tile, error: mln_style.Error, cx: ^mln_engine.Load_Context) {
	tileset_tile_drop_data(tile)
	mln_engine.load_context_fail(cx, error)
}

// Whether `a` and `b` are both nil or equal.
@(private = "file")
same_promote_id :: proc(a, b: ^mln_style.Shared_Promote_Id) -> bool {
	if a == nil || b == nil {
		return a == b
	}
	return a == b || mln_style.promote_id_equal(&a.promote_id, &b.promote_id)
}

// Delivers what response `res` to a request of `url` for one of the
// `tiles` brought, from the network or only the cache. A 404, or a
// tile an archive leaves out, says the tileset has no tile here: for
// raster and raster-dem tilesets, and for a `sparse` vector tileset, the
// tile is then missing, drawn from an ancestor within
// `mln_style.TILESET_SPARSE_REACH`; for a non-sparse vector tileset it is empty.
// A response without content, such as a 204, is an empty tile.
// Returns the data at the tileset's last zoom that the tile holds for
// the tiles cut from it, if it delivered that data: a new strong reference,
// or nil. Borrows `res`.
@(private = "file", require_results)
tileset_data_deliver :: proc(
	self: ^Tileset_Data,
	tiles: Tiles,
	cx: ^mln_engine.Load_Context,
	url: string,
	res: ^mln_engine.Response,
	network: bool,
) -> ^mln_engine.Ancestor {
	error := mln_engine.response_error_ref(res)
	not_found := mln_engine.response_is_absent_tile(res) || (error != nil && error.reason == .Not_Found)
	if not_found && (tiles != .Vector || self.tileset.sparse) {
		// The reach counts from the tile that isn't there, which a tile
		// past the tileset's last zoom is cut from.
		absent := loaded_tile(&self.tileset, mln_engine.load_context_id(cx))
		mln_engine.load_context_missing_down_to(
			cx,
			intrinsics.saturating_sub(absent.z, mln_style.TILESET_SPARSE_REACH),
		)
		return nil
	}
	payload: Maybe(mln_engine.Tile_Payload)
	held: ^mln_engine.Ancestor
	if data := support.arc_clone(mln_engine.response_data(res)); data != nil {
		switch tiles {
		case .Vector:
			fetched: Maybe(Fetched)
			if network {
				fetched = fetched_of(res, self.allocator)
			}
			id := mln_engine.load_context_id(cx)
			if decoded, ancestor, ok := tileset_data_decode(self, id, url, data, fetched); ok {
				payload = mln_engine.Tile_Payload_Geometry{decoded}
				held = ancestor
			}
		case .Raster, .Dem:
			payload = mln_engine.Tile_Payload_Image(data)
		}
	}
	mln_engine.load_context_deliver(cx, payload)
	return held
}

// The data of a tile that is `cut` from `ancestor`, whose reference it takes
// over. Returns memory from `allocator`; free it with
// `mln_engine.tile_tile_data_destroy`.
@(private = "file", require_results)
cut_tile_data :: proc(
	ancestor: ^mln_engine.Ancestor,
	cut: mln_engine.Cut,
	allocator: runtime.Allocator,
) -> mln_engine.Tile_Tile_Data {
	return support.arc_create(
		mln_engine.cut_data_make(ancestor, cut, allocator),
		mln_engine.cut_data_destroy,
		allocator,
	)
}

// Tile `id`'s data, from `data` of `url`, which `fetched` brought from
// the network if it isn't nil: of its ancestor if it is cut from
// one. A tile at the tileset's last zoom shares its data with the tiles
// cut from it, and holds it for them, as the second value: a new strong
// reference, else nil. Not ok if the build leaves out the tile's decoder.
//
// Takes ownership of `data` and of `fetched`, whose etag comes from
// `self.allocator`. Free the tile's data with
// `mln_engine.tile_tile_data_destroy`.
@(private = "file", require_results)
tileset_data_decode :: proc(
	self: ^Tileset_Data,
	id: mln_engine.Data_Tile_ID,
	url: string,
	data: mln_engine.Data,
	fetched: Maybe(Fetched),
) -> (
	tile: mln_engine.Tile_Tile_Data,
	held: ^mln_engine.Ancestor,
	ok: bool,
) {
	loaded := loaded_tile(&self.tileset, id)
	if cut, is_cut := mln_engine.cut_of(id.canonical, self.tileset.zoom_range.max); is_cut {
		ancestor := ancestors_get(
			&self.ancestors,
			loaded,
			url,
			data,
			self.encoding,
			self.promote_id,
			fetched,
		) or_return
		return cut_tile_data(ancestor, cut, self.allocator), nil, true
	}
	if loaded.z == self.tileset.zoom_range.max {
		ancestor := ancestors_get(
			&self.ancestors,
			loaded,
			url,
			data,
			self.encoding,
			self.promote_id,
			fetched,
		) or_return
		return mln_engine.tile_tile_data_clone(&ancestor.data), ancestor, true
	}
	fetched := fetched
	if unused, found := &fetched.?; found {
		fetched_destroy(unused, self.allocator)
	}
	tile = vector_tile_encoding_decode(self.encoding, data, self.promote_id, self.allocator) or_return
	return tile, nil, true
}

// Tile `id`'s data from another tile's, if that load brought it from
// `url` on the network and it hasn't expired at `now`, with what that
// load knew of it: cut from its ancestor at the tileset's last zoom, or
// for a tile at that zoom, its own, which it then holds.
//
// The caller owns the results: `fetched`'s etag comes from `allocator`.
@(private = "file", require_results)
tileset_data_in_memory :: proc(
	self: ^Tileset_Data,
	id: mln_engine.Data_Tile_ID,
	url: string,
	now: mln_engine.Timestamp,
	allocator := context.allocator,
) -> (
	payload: Payload_Held,
	fetched: Fetched,
	ok: bool,
) {
	ancestor: ^mln_engine.Ancestor
	ancestor, fetched = ancestors_fresh(&self.ancestors, loaded_tile(&self.tileset, id), url, now, allocator) or_return
	if cut, is_cut := mln_engine.cut_of(id.canonical, self.tileset.zoom_range.max); is_cut {
		data := cut_tile_data(ancestor, cut, self.allocator)
		return {payload = mln_engine.Tile_Payload_Geometry{data}}, fetched, true
	}
	data := mln_engine.tile_tile_data_clone(&ancestor.data)
	return {payload = mln_engine.Tile_Payload_Geometry{data}, ancestor = ancestor}, fetched, true
}

// What a load from the network knew of the data it brought.
//
// It holds no allocator: `fetched_of`, `fetched_clone` and `fetched_destroy`
// take the etag's.
@(private = "file")
Fetched :: struct {
	modified: Maybe(mln_engine.Timestamp),
	caching:  mln_engine.Caching,
	etag:     Maybe(string), // Owned.
}

// Returns memory from `allocator`; free it with `fetched_destroy`.
@(private = "file", require_results)
fetched_clone :: proc(self: ^Fetched, allocator := context.allocator) -> Fetched {
	copied := self^
	if etag, ok := self.etag.?; ok {
		copied.etag = strings.clone(etag, allocator)
	}
	return copied
}

// `allocator` is the one that made the etag.
@(private = "file")
fetched_destroy :: proc(self: ^Fetched, allocator := context.allocator) {
	if etag, ok := self.etag.?; ok {
		delete(etag, allocator)
	}
	self^ = {}
}

// Copies the etag into memory from `allocator`; free the result with
// `fetched_destroy`.
@(private = "file", require_results)
fetched_of :: proc(res: ^mln_engine.Response, allocator := context.allocator) -> Fetched {
	fetched := Fetched {
		modified = res.modified,
		caching  = res.caching,
	}
	if etag, ok := res.etag.?; ok {
		fetched.etag = strings.clone(etag, allocator)
	}
	return fetched
}

// The tile of `tileset` that tile `id` loads: past the tileset's last zoom,
// its ancestor there, which it is cut from.
@(private = "file")
loaded_tile :: proc(tileset: ^mln_style.Tileset, id: mln_engine.Data_Tile_ID) -> mln_style.Canonical_Tile_ID {
	if id.canonical.z > tileset.zoom_range.max {
		return mln_engine.data_tile_id_scaled_to(id, tileset.zoom_range.max).canonical
	}
	return id.canonical
}

// The ancestors that a tileset's cut tiles share, by their tile id, while
// a tile cut from them, or the tile at the last zoom itself, holds them. A
// tile cut from an ancestor whose data is fresh from the network takes it
// as it is; otherwise it loads the ancestor, and those whose loads bring
// the same data share it, decoded once.
//
// Make it with `ancestors_default`; free it with `ancestors_destroy`.
@(private = "file")
Ancestors :: struct {
	held:      map[mln_style.Canonical_Tile_ID]Held, // Owned, with what each holds.
	// That of the map, of what it holds and of the ancestors it makes, which
	// any thread may free to.
	allocator: runtime.Allocator,
}

// No ancestors. Returns memory from `allocator`; free it with
// `ancestors_destroy`.
@(private = "file", require_results)
ancestors_default :: proc(allocator := context.allocator) -> Ancestors {
	return {held = make(map[mln_style.Canonical_Tile_ID]Held, allocator), allocator = allocator}
}

@(private = "file")
ancestors_destroy :: proc(self: ^Ancestors) {
	for _, &held in self.held {
		held_destroy(&held, self.allocator)
	}
	delete(self.held)
	self^ = {}
}

// It holds no allocator: `held_destroy` takes that of its `Ancestors`.
@(private = "file")
Held :: struct {
	ancestor: support.Weak(mln_engine.Ancestor), // Weak.
	// Where its data came from: the pixel ratio can pick another URL for
	// the same tile.
	url:      string, // Owned.
	// nil if only the cache brought it.
	fetched:  Maybe(Fetched), // Owned.
}

// `allocator` is the one that made the URL and what the load knew.
@(private = "file")
held_destroy :: proc(self: ^Held, allocator := context.allocator) {
	support.weak_release(&self.ancestor)
	delete(self.url, allocator)
	if fetched, ok := &self.fetched.?; ok {
		fetched_destroy(fetched, allocator)
	}
	self^ = {}
}

// Ancestor `id` of `data` from `url`, which `fetched` brought from the
// network if it isn't nil.
//
// Decodes `data` as `encoding` with `promote_id` unless the ancestor held has
// the same bytes; not ok if the build leaves out the decoder.
//
// Copies `url`; takes ownership of `data` and of `fetched`, whose etag comes
// from `self.allocator`. Borrows `promote_id`. The result is a new strong
// reference.
@(private = "file", require_results)
ancestors_get :: proc(
	self: ^Ancestors,
	id: mln_style.Canonical_Tile_ID,
	url: string,
	data: mln_engine.Data,
	encoding: Vector_Tile_Encoding,
	promote_id: ^mln_style.Shared_Promote_Id,
	fetched: Maybe(Fetched),
) -> (
	ancestor: ^mln_engine.Ancestor,
	ok: bool,
) {
	fetched := fetched
	defer if !ok {
		if unused, found := &fetched.?; found {
			fetched_destroy(unused, self.allocator)
		}
	}
	// A map can't lose entries while it is iterated.
	dropped := make([dynamic]mln_style.Canonical_Tile_ID, context.temp_allocator)
	for dropped_id, &held in self.held {
		if support.arc_strong_count(held.ancestor.header) == 0 {
			append(&dropped, dropped_id)
			held_destroy(&held, self.allocator)
		}
	}
	for dropped_id in dropped {
		delete_key(&self.held, dropped_id)
	}
	if held, found := &self.held[id]; found {
		ancestor = support.weak_upgrade(held.ancestor)
	}
	shared := false
	if ancestor != nil {
		encoded, is_encoded := mln_engine.tile_tile_data_encoded_bytes(&ancestor.data)
		shared = is_encoded && bytes.equal(encoded, data.bytes[:])
	}
	if shared {
		support.arc_release(data)
	} else {
		support.arc_release(ancestor)
		ancestor = nil
		decoded := vector_tile_encoding_decode(encoding, data, promote_id, self.allocator) or_return
		ancestor = support.arc_create(
			mln_engine.ancestor_make(decoded, self.allocator),
			mln_engine.ancestor_destroy,
			self.allocator,
		)
	}
	if replaced, found := &self.held[id]; found {
		held_destroy(replaced, self.allocator)
	}
	self.held[id] = {
		ancestor = support.arc_downgrade(ancestor),
		url      = strings.clone(url, self.allocator),
		fetched  = fetched,
	}
	return ancestor, true
}

// Ancestor `id`, if it is held, its data came from `url`, and its data
// from the network hasn't expired at `now`: a new strong reference, and what
// the load knew, whose etag comes from `allocator`.
@(private = "file", require_results)
ancestors_fresh :: proc(
	self: ^Ancestors,
	id: mln_style.Canonical_Tile_ID,
	url: string,
	now: mln_engine.Timestamp,
	allocator := context.allocator,
) -> (
	ancestor: ^mln_engine.Ancestor,
	fetched: Fetched,
	ok: bool,
) {
	held := (&self.held[id]) or_return
	if held.url != url {
		return nil, {}, false
	}
	known := (&held.fetched.?) or_return
	if !mln_engine.caching_is_fresh(&known.caching, now) {
		return nil, {}, false
	}
	ancestor = support.weak_upgrade(held.ancestor)
	if ancestor == nil {
		return nil, {}, false
	}
	return ancestor, fetched_clone(known, allocator), true
}

// A tileset tile's requests: one that only looks in the cache, then, while
// the tile is required, one to the network, which stays open. Dropping it
// (`tileset_tile_destroy`) cancels them.
@(private)
Tileset_Tile :: struct {
	resource:     mln_engine.Resource, // Owned.
	fetch:        Fetch, // Owned.
	// The current request's last answer was an error. Nothing asks again
	// until the tile is required or the engine retries it, unless a network
	// request is open, which the file source answers again.
	failed:       bool,
	// What caching rules allow for the data the tile has.
	caching:      mln_engine.Caching,
	// The tile's data came from the network, rather than only the cache,
	// and didn't fail to lay out or decode.
	from_network: bool,
	// For a tile at its tileset's last zoom, its data, which the tiles cut
	// from it find while it holds it.
	held:         ^mln_engine.Ancestor, // Strong; may be nil.
	// The tile has data of its own, shown or on its way.
	has_data:     bool,
	// A hash of the bytes the tile last took, so that the same bytes again,
	// as a revalidation without validators brings, aren't laid out again.
	data_hash:    Maybe(u64),
}

// Cancels the tile's request.
@(private)
tileset_tile_destroy :: proc(self: ^Tileset_Tile) {
	mln_engine.resource_destroy(&self.resource)
	fetch_destroy(&self.fetch)
	support.arc_release(self.held)
	self^ = {}
}

// The tile's request; dropping it (`fetch_destroy`) cancels it.
@(private)
Fetch :: union #no_nil {
	Fetch_Idle,
	Fetch_Cache,
	Fetch_Network,
}

@(private)
Fetch_Idle :: struct {}

@(private)
Fetch_Cache :: struct {
	// Dropping the request cancels it.
	request: mln_engine.Request, // Owned.
}

@(private)
Fetch_Network :: struct {
	// Dropping the request cancels it.
	request: mln_engine.Request, // Owned.
	// What the request was made with.
	params:  Network_Params,
}

// Cancels the request, and leaves `Fetch_Idle`. Whoever replaces a tile's fetch
// calls it first.
@(private = "file")
fetch_destroy :: proc(self: ^Fetch) {
	switch &fetch in self {
	case Fetch_Idle:
	case Fetch_Cache:
		mln_engine.request_destroy(&fetch.request)
	case Fetch_Network:
		mln_engine.request_destroy(&fetch.request)
	}
	self^ = Fetch_Idle{}
}

@(private)
Method :: enum u8 {
	Cache,
	Network,
}

// Takes ownership of `prior` and destroys the one it replaces.
@(private = "file")
tileset_tile_set_prior :: proc(self: ^Tileset_Tile, prior: mln_engine.Prior) {
	if replaced, ok := &self.resource.prior.?; ok {
		mln_engine.prior_destroy(replaced)
	}
	self.resource.prior = prior
}

// Takes over the reference `held`, which may be nil, and releases the one it
// replaces.
@(private = "file")
tileset_tile_set_held :: proc(self: ^Tileset_Tile, held: ^mln_engine.Ancestor) {
	replaced := self.held
	self.held = held
	support.arc_release(replaced)
}

// The resource to request with `method`, whose network loads follow
// `params`. Instead of one request that loads from both, a cache-only
// request comes first, then a network-only one, which waits behind the
// requests of tiles without data if the tile has some. Borrowed: valid while
// the tile stays where it is.
@(private)
tileset_tile_resource_for :: proc(
	self: ^Tileset_Tile,
	method: Method,
	params: Network_Params,
) -> ^mln_engine.Resource {
	resource := &self.resource
	resource.storage_policy = .Volatile if params.volatile else .Permanent
	switch method {
	case .Cache:
		resource.loading_method = .Cache_Only
	case .Network:
		resource.loading_method = .Network_Only
		resource.priority = .Low if self.has_data else .Regular
		resource.minimum_update_interval = params.minimum_update_interval
	}
	return resource
}

// Resolves a network response against `self.resource.prior`: merges
// missing 304 validators, restores any withheld `must-revalidate` bytes
// when a direct caller-supplied file source returned a raw 304, and
// advances `self.resource.prior` to the resolved response. Takes ownership of
// `res` and returns it; free it with `mln_engine.response_destroy`.
@(private, require_results)
tileset_tile_resolve_network_response :: proc(self: ^Tileset_Tile, res: mln_engine.Response) -> mln_engine.Response {
	return mln_engine.resolve_network_response(&self.resource.prior, res, self.resource.allocator)
}

// Records that the tile took data last modified at `modified`, under
// `caching`, from the network if `from_network`. A copy it held back
// goes.
@(private = "file")
tileset_tile_took :: proc(
	self: ^Tileset_Tile,
	modified: Maybe(mln_engine.Timestamp),
	caching: mln_engine.Caching,
	from_network: bool,
	cx: ^mln_engine.Load_Context,
) {
	caching := caching
	self.caching, self.from_network, self.has_data = caching, from_network, true
	if prior, ok := &self.resource.prior.?; ok {
		support.arc_release(prior.withheld)
		prior.withheld = nil
	}
	mln_engine.load_context_set_times(
		cx,
		{modified = modified, expires = caching.expires, usable_until = mln_engine.caching_usable_until(&caching)},
	)
}

// The tile's data failed: it isn't fresh, and the tile no longer holds
// it for the tiles cut from it or considers its hash unchanged.
@(private = "file")
tileset_tile_drop_data :: proc(self: ^Tileset_Tile) {
	self.from_network = false
	tileset_tile_set_held(self, nil)
	self.data_hash = nil
	self.has_data = false
}

// Whether the tile's data came from the network and hasn't expired at
// `now`. Data without an expiry stays fresh.
@(private)
tileset_tile_is_fresh :: proc(self: ^Tileset_Tile, now: mln_engine.Timestamp) -> bool {
	return self.from_network && mln_engine.caching_is_fresh(&self.caching, now)
}

// Whether a required tile needn't ask the network: its data came from
// there and never expires. Data that expires is asked for again, which
// the file source holds until it does.
@(private = "file")
tileset_tile_has_lasting_data :: proc(self: ^Tileset_Tile) -> bool {
	return self.from_network && self.caching.expires == nil
}

// Whether no request is under way.
@(private)
tileset_tile_is_idle :: proc(self: ^Tileset_Tile) -> bool {
	_, idle := self.fetch.(Fetch_Idle)
	return idle
}

// Whether a network request is open.
@(private)
tileset_tile_is_requesting_network :: proc(self: ^Tileset_Tile) -> bool {
	_, network := self.fetch.(Fetch_Network)
	return network
}

// Drops the request under way. A response it sent before it stopped
// finds the load idle, and `tilesets_receive` ignores it.
@(private)
tileset_tile_stop :: proc(self: ^Tileset_Tile) {
	fetch_destroy(&self.fetch)
}
