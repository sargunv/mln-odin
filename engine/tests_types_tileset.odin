#+test
package mln_engine

// The tests' engine half of the vector, raster and raster-dem source types: the
// TileJSON at the source's URL or the tileset the style lists, whose tiles each
// make one network request through the map's file source while they are
// required. The request stays open, so the file source can answer it again as
// it retries an error or revalidates data that expired. Unlike the built-in
// type's, its tiles look in no cache first, share no data with the tiles past
// the tileset's last zoom, which draw the last zoom's scaled up, and decode no
// MLT.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// A tileset kind's kind of tiles, and how a view covers them; the group
// `test_tileset_kind_vtable` finds the table by the kind's marker `K`.
@(private)
Test_Tileset_Kind_VTable :: struct($K: typeid) {
	VECTOR: bool,
}

@(private = "file")
VECTOR_KIND_VECTOR :: true

@(private = "file", rodata)
vector_kind_test_tileset_kind := Test_Tileset_Kind_VTable(mln_style.Vector_Kind) {
	VECTOR = VECTOR_KIND_VECTOR,
}

// impl(TestTilesetKind, vtable)
@(private)
vector_kind_test_tileset_kind_vtable :: proc "contextless" (
	$K: typeid,
) -> ^Test_Tileset_Kind_VTable(K) where K ==
	mln_style.Vector_Kind {
	return &vector_kind_test_tileset_kind
}

@(private = "file")
RASTER_KIND_VECTOR :: false

@(private = "file", rodata)
raster_kind_test_tileset_kind := Test_Tileset_Kind_VTable(mln_style.Raster_Kind) {
	VECTOR = RASTER_KIND_VECTOR,
}

// impl(TestTilesetKind, vtable)
@(private)
raster_kind_test_tileset_kind_vtable :: proc "contextless" (
	$K: typeid,
) -> ^Test_Tileset_Kind_VTable(K) where K ==
	mln_style.Raster_Kind {
	return &raster_kind_test_tileset_kind
}

@(private = "file")
RASTER_DEM_KIND_VECTOR :: false

@(private = "file", rodata)
raster_dem_kind_test_tileset_kind := Test_Tileset_Kind_VTable(mln_style.Raster_Dem_Kind) {
	VECTOR = RASTER_DEM_KIND_VECTOR,
}

// impl(TestTilesetKind, vtable)
@(private)
raster_dem_kind_test_tileset_kind_vtable :: proc "contextless" (
	$K: typeid,
) -> ^Test_Tileset_Kind_VTable(K) where K ==
	mln_style.Raster_Dem_Kind {
	return &raster_dem_kind_test_tileset_kind
}

// The tests' engine half of the tileset source types of kind `K`: one table
// per kind.
@(private)
test_tileset_type :: proc "contextless" (
	$K: typeid,
) -> ^Source_Type_Type(mln_style.Tileset_Source_Type(K), mln_style.Tileset) {
	@(static, rodata)
	table := Source_Type_Type(mln_style.Tileset_Source_Type(K), mln_style.Tileset) {
		load = proc(
			source: ^mln_style.Source_Data(mln_style.Tileset_Source_Type(K)),
			allocator: runtime.Allocator,
		) -> Source_Loading_Load(mln_style.Tileset) {
			return test_tileset_load(K, source, allocator)
		},
		describe = proc(
			options: ^mln_style.Tileset_Source_Options,
			world: ^mln_style.World_Mapping,
			data: Data,
			respond: support.Task(Described(mln_style.Tileset)),
		) {
			test_tileset_describe(K, options, world, data, respond)
		},
		metadata_changed = proc(old, new_: ^mln_style.Tileset) -> bool {
			return test_tileset_metadata_changed(K, old, new_)
		},
		attribution = proc(
			source: ^mln_style.Source_Data(mln_style.Tileset_Source_Type(K)),
			allocator: runtime.Allocator,
		) -> (
			text: string,
			ok: bool,
		) {
			return test_tileset_attribution(K, source, allocator)
		},
		offline = proc(
			source: ^mln_style.Source_Data(mln_style.Tileset_Source_Type(K)),
			allocator: runtime.Allocator,
		) -> Offline_Resources {
			return test_tileset_offline(K, source, allocator)
		},
		offline_tileset = proc(
			source: ^mln_style.Source_Data(mln_style.Tileset_Source_Type(K)),
			tilejson: []u8,
			allocator: runtime.Allocator,
		) -> (
			tileset: mln_style.Tileset,
			err: Maybe(string),
		) {
			return test_tileset_offline_tileset(K, source, tilejson, allocator)
		},
		supply = proc(source: ^mln_style.Source, allocator: runtime.Allocator) -> Supply {
			return test_tileset_supply(K, source, allocator)
		},
		destroy_description = proc(description: ^mln_style.Tileset) {mln_style.tileset_destroy(description)},
	}
	return &table
}

@(private = "file")
test_tileset_load :: proc(
	$K: typeid,
	source: ^mln_style.Source_Data(mln_style.Tileset_Source_Type(K)),
	allocator: runtime.Allocator,
) -> Source_Loading_Load(mln_style.Tileset) {
	if url, ok := source.options.url.?; ok {
		return Fetch(Fetch_Source(strings.clone(url, allocator)))
	}
	return mln_style.tileset_from_partial_tileset(mln_style.partial_tileset_clone(&source.options.tileset, allocator))
}

// Takes ownership of `data`, which may be nil, and of `respond`.
@(private = "file")
test_tileset_describe :: proc(
	$K: typeid,
	options: ^mln_style.Tileset_Source_Options,
	world: ^mln_style.World_Mapping,
	data: Data,
	respond: support.Task(Described(mln_style.Tileset)),
) {
	defer support.arc_release(data)
	respond := respond
	described: Described(mln_style.Tileset)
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

// `old` and `new_` are nil for a source without a description.
@(private = "file")
test_tileset_metadata_changed :: proc($K: typeid, old, new_: ^mln_style.Tileset) -> bool {
	if old == nil || new_ == nil {
		return old != new_
	}
	return !mln_style.tileset_equal(old, new_)
}

@(private = "file")
test_tileset_attribution :: proc(
	$K: typeid,
	source: ^mln_style.Source_Data(mln_style.Tileset_Source_Type(K)),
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

@(private = "file")
test_tileset_offline :: proc(
	$K: typeid,
	source: ^mln_style.Source_Data(mln_style.Tileset_Source_Type(K)),
	allocator: runtime.Allocator,
) -> Offline_Resources {
	options := &source.options
	tile_size, round_zoom := options.tile_size, !test_tileset_kind_vtable(K).VECTOR
	if url, ok := options.url.?; ok {
		return Offline_Resources_Tile_Json{strings.clone(url, allocator), tile_size, round_zoom}
	}
	if tileset, ok := mln_style.tileset_source_options_inline_tileset(options, allocator); ok {
		return Offline_Resources_Tiles{tileset, tile_size, round_zoom}
	}
	return Offline_Resources_None{}
}

// The error lives in temp memory.
@(private = "file")
test_tileset_offline_tileset :: proc(
	$K: typeid,
	source: ^mln_style.Source_Data(mln_style.Tileset_Source_Type(K)),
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

@(private = "file")
test_tileset_supply :: proc($K: typeid, source: ^mln_style.Source, allocator: runtime.Allocator) -> Supply {
	origin := Test_Tileset_Origin(K) {
		tileset     = nil,
		pixel_ratio = 1.0,
		file_source = nil,
		allocator   = allocator,
	}
	return supply_tiles(origin, test_tileset_origin_type(K), allocator)
}

// A test tileset source's tiles: the tileset of the source's last version.
@(private = "file")
Test_Tileset_Origin :: struct($K: typeid) {
	// The tileset, while it has tiles.
	tileset:     Maybe(mln_style.Tileset), // Owned.
	// The map's pixel ratio, which the tiles' resources ask for.
	pixel_ratio: f32,
	// What the tiles load through.
	file_source: ^File_Source, // Strong; nil for none.
	allocator:   runtime.Allocator,
}

@(private = "file")
test_tileset_origin_destroy :: proc(self: ^Test_Tileset_Origin($K)) {
	if tileset, ok := &self.tileset.?; ok {
		mln_style.tileset_destroy(tileset)
	}
	file_source_release(self.file_source)
	self^ = {}
}

// A test tileset tile's request, while it makes one.
@(private)
Test_Tileset_Tile :: struct {
	resource: Resource, // Owned.
	// The open request; dropping it cancels it.
	request:  Maybe(Request), // Owned.
	// The request's last answer was an error.
	failed:   bool,
	// The tile has data, which never expires if `caching` says so.
	has_data: bool,
	caching:  Caching,
}

@(private = "file")
test_tileset_tile_destroy :: proc(self: ^Test_Tileset_Tile) {
	resource_destroy(&self.resource)
	if request, ok := &self.request.?; ok {
		request_destroy(request)
	}
	self^ = {}
}

// Cancels the open request, if there is one.
@(private = "file")
test_tileset_tile_end_request :: proc(self: ^Test_Tileset_Tile) {
	if request, ok := &self.request.?; ok {
		request_destroy(request)
	}
	self.request = nil
}

// Whether a network request is open.
@(private, require_results)
test_tileset_tile_is_requesting :: proc(self: ^Test_Tileset_Tile) -> bool {
	return self.request != nil
}

// Requests the tile's data, or fails it without a file source.
@(private = "file")
test_tileset_origin_request :: proc(self: ^Test_Tileset_Origin($K), tile: ^Test_Tileset_Tile, cx: ^Load_Context) {
	file_source := self.file_source
	if file_source == nil {
		load_context_fail(cx, mln_style.error_failed("Can't load tile."))
		return
	}
	load_context_report(cx, .Requested_From_Network)
	replier := load_context_begin_load(cx)
	request, responder := request_make(support.closure_create(replier, proc(env: rawptr, response: Response) {
				replier_send((^Replier)(env), response, proc(reply: ^Response) {response_destroy(reply)})
			}, replier_destroy, self.allocator), self.allocator)
	file_source_load(file_source, &tile.resource, responder)
	tile.failed = false
	test_tileset_tile_end_request(tile)
	tile.request = request
}

// Delivers what `res` brought: a 404 is a missing tile for raster and
// raster-dem tilesets or a sparse vector tileset, drawn from an ancestor
// within `mln_style.TILESET_SPARSE_REACH`, and any other tile's 404 or response
// without content is an empty tile.
@(private = "file")
test_tileset_origin_deliver :: proc(self: ^Test_Tileset_Origin($K), res: ^Response, cx: ^Load_Context) {
	info := mln_style.tileset_kind_info(K)
	tileset, ok := &self.tileset.?
	fallback := !test_tileset_kind_vtable(K).VECTOR || (ok && tileset.sparse)
	error := response_error_ref(res)
	not_found := response_is_absent_tile(res) || (error != nil && error.reason == .Not_Found)
	if not_found && fallback {
		load_context_missing_down_to(
			cx,
			intrinsics.saturating_sub(load_context_id(cx).canonical.z, mln_style.TILESET_SPARSE_REACH),
		)
		return
	}
	empty := response_is_no_content(res) || not_found
	data := support.arc_clone(response_data(res)) if !empty else nil
	payload: Maybe(Tile_Payload)
	if data != nil {
		switch info.layer_kind {
		case .Geometry:
			payload = Tile_Payload_Geometry{Tile_Tile_Data(mvt_tile_create(data, self.allocator))}
		case .Raster, .Raster_Dem, .None, .Any:
			payload = Tile_Payload_Image(data)
		}
	}
	load_context_deliver(cx, payload)
}

// One table for each kind of tileset.
@(private = "file")
test_tileset_origin_type :: proc "contextless" (
	$K: typeid,
) -> ^Tile_Origin_Type(Test_Tileset_Origin(K), Test_Tileset_Tile, Response) {
	@(static, rodata)
	table := Tile_Origin_Type(Test_Tileset_Origin(K), Test_Tileset_Tile, Response) {
		kind = proc(self: ^Test_Tileset_Origin(K)) -> Tile_Kind {
			return test_tileset_origin_kind(self)
		},
		update = proc(self: ^Test_Tileset_Origin(K), update: ^Origin_Update) -> Maybe(Cover) {
			return test_tileset_origin_update(self, update)
		},
		start = proc(self: ^Test_Tileset_Origin(K), cx: ^Load_Context) -> Test_Tileset_Tile {
			return test_tileset_origin_start(self, cx)
		},
		receive = proc(self: ^Test_Tileset_Origin(K), tile: ^Test_Tileset_Tile, res: Response, cx: ^Load_Context) {
			test_tileset_origin_receive(self, tile, res, cx)
		},
		set_necessity = proc(
			self: ^Test_Tileset_Origin(K),
			tile: ^Test_Tileset_Tile,
			previous: Maybe(Tile_Necessity),
			cx: ^Load_Context,
		) {
			test_tileset_origin_set_necessity(self, tile, previous, cx)
		},
		retry = proc(self: ^Test_Tileset_Origin(K), tile: ^Test_Tileset_Tile, cx: ^Load_Context) {
			test_tileset_origin_retry(self, tile, cx)
		},
		failed = proc(self: ^Test_Tileset_Origin(K), tile: ^Test_Tileset_Tile, cx: ^Load_Context) {
			test_tileset_origin_failed(self, tile, cx)
		},
		destroy = proc(self: ^Test_Tileset_Origin(K)) {test_tileset_origin_destroy(self)},
		destroy_tile = proc(tile: ^Test_Tileset_Tile) {test_tileset_tile_destroy(tile)},
		destroy_reply = proc(reply: ^Response) {response_destroy(reply)},
	}
	return &table
}

@(private = "file")
test_tileset_origin_kind :: proc(self: ^Test_Tileset_Origin($K)) -> Tile_Kind {
	kind, ok := tile_kind_from_source_kind(mln_style.tileset_kind_info(K).layer_kind)
	fmt.assertf(ok, "tileset source kind")
	return kind
}

// Takes in the source's tileset once it has loaded, clearing the
// tiles of another; on a static map, also before it has.
@(private = "file")
test_tileset_origin_update :: proc(self: ^Test_Tileset_Origin($K), update: ^Origin_Update) -> Maybe(Cover) {
	source := mln_style.source_data_recover(mln_style.Tileset_Source_Type(K), origin_update_source(update))
	if source == nil {
		return nil
	}
	loaded := mln_style.source_data_description(source, mln_style.Tileset)
	map_ := origin_update_map(update)
	self.pixel_ratio = map_.pixel_ratio
	old_file_source := self.file_source
	self.file_source = file_source_retain(map_.file_source)
	file_source_release(old_file_source)
	can_update := loaded != nil || map_.mode != .Continuous
	tileset, ok := &self.tileset.?
	if can_update && test_tileset_metadata_changed(K, tileset if ok else nil, loaded) {
		if ok {
			mln_style.tileset_destroy(tileset)
		}
		self.tileset = nil
		if loaded != nil {
			self.tileset = mln_style.tileset_clone(loaded, self.allocator)
		}
		origin_update_clear_tiles(update)
	}
	tileset, ok = &self.tileset.?
	if !ok || len(tileset.tiles) == 0 {
		return nil
	}
	vector := test_tileset_kind_vtable(K).VECTOR
	cover := Cover {
		tile_size   = mln_style.TILE_SIZE_I if vector else source.options.tile_size,
		zoom_range  = tileset.zoom_range,
		bounds      = tileset.bounds,
		round_zoom  = !vector,
		overscale   = vector,
		prefetch    = true,
		synchronous = false,
	}
	if mln_style.tileset_kind_info(K).layer_kind == .Raster_Dem {
		origin_update_set_encoding(update, tileset.raster_encoding.? or_else mln_style.Raster_Encoding_Mapbox{})
	}
	return cover
}

// A tile starts idle.
@(private = "file")
test_tileset_origin_start :: proc(self: ^Test_Tileset_Origin($K), cx: ^Load_Context) -> Test_Tileset_Tile {
	url: string
	scheme: mln_style.Scheme
	tileset, ok := &self.tileset.?
	if ok {
		url, scheme = tileset.tiles[0] if len(tileset.tiles) > 0 else "", tileset.scheme
	}
	canonical := load_context_id(cx).canonical
	format: Tile_Format = .Mvt if test_tileset_kind_vtable(K).VECTOR else .Image
	resource := resource_tile(
		url,
		self.pixel_ratio,
		canonical.x,
		canonical.y,
		canonical.z,
		tile_addressing_from_scheme(scheme),
		format,
		.Network_Only,
		self.allocator,
	)
	request_order_destroy(&resource.order)
	resource.order = load_context_order(cx)
	tile := Test_Tileset_Tile {
		resource = resource,
		request  = nil,
		failed   = false,
		has_data = false,
		caching  = {},
	}
	if ok && self.file_source == nil {
		load_context_fail(cx, mln_style.error_failed("Can't load tile."))
	}
	return tile
}

// Takes in an answer to the tile's open request. A streak of errors
// fails the tile once; the request stays open for the file source's
// retry. Takes ownership of `res`.
@(private = "file")
test_tileset_origin_receive :: proc(
	self: ^Test_Tileset_Origin($K),
	tile: ^Test_Tileset_Tile,
	res: Response,
	cx: ^Load_Context,
) {
	res := res
	defer response_destroy(&res)
	if tile.request == nil {
		return
	}
	if error := response_error_ref(&res); error != nil && error.reason != .Not_Found {
		failed := tile.failed
		tile.failed = true
		if !failed {
			tile.has_data = false
			load_context_fail_retrying(cx, mln_style.error_failed(error.message))
		}
		return
	}
	tile.failed = false
	if response_is_not_modified(&res) {
		if prior, ok := &tile.resource.prior.?; ok {
			prior.caching = res.caching
		}
	} else {
		resource_set_prior(&tile.resource, &res)
	}
	tile.caching, tile.has_data = res.caching, true
	load_context_set_times(
		cx,
		Tile_Times {
			modified = res.modified,
			expires = res.caching.expires,
			usable_until = caching_usable_until(&res.caching),
		},
	)
	load_context_report(cx, .Load_From_Network)
	if response_is_not_modified(&res) {
		load_context_keep_data(cx)
	} else {
		test_tileset_origin_deliver(self, &res, cx)
	}
}

// A required tile requests its data, unless it has data that never
// expires; an optional one stops its request.
@(private = "file")
test_tileset_origin_set_necessity :: proc(
	self: ^Test_Tileset_Origin($K),
	tile: ^Test_Tileset_Tile,
	previous: Maybe(Tile_Necessity),
	cx: ^Load_Context,
) {
	if load_context_necessity(cx) == .Required {
		lasting := tile.has_data && tile.caching.expires == nil
		if tile.request == nil && !lasting {
			test_tileset_origin_request(self, tile, cx)
		}
	} else {
		test_tileset_tile_end_request(tile)
	}
}

// Requests a tile whose request's last answer was an error again.
@(private = "file")
test_tileset_origin_retry :: proc(self: ^Test_Tileset_Origin($K), tile: ^Test_Tileset_Tile, cx: ^Load_Context) {
	if tile.failed {
		test_tileset_tile_end_request(tile)
		test_tileset_origin_request(self, tile, cx)
	}
}

// The tile's data failed to lay out or decode: the tile loads it again
// when required again.
@(private = "file")
test_tileset_origin_failed :: proc(self: ^Test_Tileset_Origin($K), tile: ^Test_Tileset_Tile, cx: ^Load_Context) {
	tile.has_data = false
}
