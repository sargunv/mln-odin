package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// The source contract: how a source type's sources load, what they supply
// the renderer, and how a tile origin loads their tiles.
//
// A source type has two halves:
// - a `mln_style.Style_Source_Type` in `mln_style` (or a runtime-defined
//   `mln_style.Custom_Style_Source_Type` for `Tile_Source_Type`);
// - an engine half, a `Source_Type_Type` (or a `Tile_Source_Type`), that
//   loads the source's description and supplies either a `Tile_Origin_Type`'s
//   origin or a single `Source_Image`.
//
// A tile origin is not generic over the tile kind: it reports its
// `Tile_Kind` and delivers `Tile_Payload` values through `Load_Context`,
// updates retained tiles via `Tile_Origin_Type.source_version` and
// `Tile_Origin_Type.refresh`, and receives `Tile_Origin_Type.set_necessity`
// when a tile's necessity changes.

// What kind of tile data a tile origin supplies.
// derive(Debug)
Tile_Kind :: enum u8 {
	// Vector or GeoJSON features laid out into layer buckets.
	Geometry,
	// Encoded raster tile images.
	Raster,
	// Encoded elevation (DEM) tile images.
	Dem,
}

// The tile kind of a `mln_style.Source_Kind`; `.None` and `.Any` have none.
@(require_results)
tile_kind_from_source_kind :: proc(kind: mln_style.Source_Kind) -> (tile_kind: Tile_Kind, ok: bool) {
	@(static, rodata)
	tile_kinds := #partial [mln_style.Source_Kind]Maybe(Tile_Kind) {
		.Geometry   = .Geometry,
		.Raster     = .Raster,
		.Raster_Dem = .Dem,
	}
	return tile_kinds[kind].?
}

// Tile data delivered by a tile origin to a tile's `Load_Context`.
//
// A payload owns its reference to the data: copy it with `tile_payload_clone`,
// free it with `tile_payload_destroy`.
Tile_Payload :: union #no_nil {
	// Vector/GeoJSON tile features laid out into layer buckets.
	Tile_Payload_Geometry,
	// Encoded raster or raster-dem tile image bytes.
	Tile_Payload_Image,
}

Tile_Payload_Geometry :: struct {
	tile_data: Tile_Tile_Data, // Owned.
}

// Strong.
Tile_Payload_Image :: distinct Data

// Another reference to the same data.
@(require_results)
tile_payload_clone :: proc(self: ^Tile_Payload) -> Tile_Payload {
	switch &v in self {
	case Tile_Payload_Geometry:
		return Tile_Payload_Geometry{tile_tile_data_clone(&v.tile_data)}
	case Tile_Payload_Image:
		return Tile_Payload_Image(support.arc_clone(Data(v)))
	}
	return {}
}

// Nil is allowed.
tile_payload_destroy :: proc(self: ^Tile_Payload) {
	if self == nil {
		return
	}
	switch &v in self {
	case Tile_Payload_Geometry:
		tile_tile_data_destroy(&v.tile_data)
	case Tile_Payload_Image:
		support.arc_release(Data(v))
	}
	self^ = Tile_Payload_Geometry{}
}

// Human-readable kind label for diagnostic errors.
@(private = "file", require_results)
tile_payload_label :: proc(self: ^Tile_Payload) -> string {
	switch _ in self {
	case Tile_Payload_Geometry:
		return "Geometry"
	case Tile_Payload_Image:
		return "Image"
	}
	return ""
}

// A source type's engine half: how its sources load, what they report and
// what they supply the renderer.
//
// `S` is the style half's marker, such as `mln_style.Geo_Json_Source_Type`: the
// type's name, its kind of data and its options, whose type is `S`'s field
// `options`. `D` is the description: what loading a source finds, a tileset,
// GeoJSON data, an image, which the style holds in
// `mln_style.Source_Data.description`. `S` must be one of `mln_style`'s
// markers: a proc of this package finds its table through
// `mln_style.style_source_type_vtable`.
//
// An implementation is a variable that isn't written after start and lives as
// long as the process. What a nil proc stands for is beside it. The procs that
// return owned memory take the `allocator` it comes from; an error lives in
// temp memory. Crosses threads.
Source_Type_Type :: struct($S, $D: typeid) {
	// Whether `describe` runs on the thread pool rather than on the map's
	// thread, for work such as indexing GeoJSON.
	DESCRIBES_IN_BACKGROUND: bool,
	// Whether a description depends on the map's world square, as GeoJSON
	// tiled there does: the map then describes the source again when the
	// style's projection changes the world.
	DESCRIBES_IN_WORLD:      bool,
	// How `source`'s description loads for its current options. The map
	// asks again whenever `mln_style.Source_Data.load` grows. nil: nothing
	// loads (`Source_Loading_Load_Done`).
	load:                    proc(
		source: ^mln_style.Source_Data(S),
		allocator: runtime.Allocator,
	) -> Source_Loading_Load(D),
	// Turns `data`, the fetched resource of a `Fetch_Source`, into the
	// description of a source of `options` in `world`, answering through
	// `respond`, at once or later. Takes ownership of `data`, a strong
	// reference, and of `respond`, on every path. `data` is nil where nothing
	// was fetched. A nil proc fails with "a <name> source fetches nothing".
	describe:                proc(
		options: ^intrinsics.type_field_type(S, "options"),
		world: ^mln_style.World_Mapping,
		data: Data,
		respond: support.Task(Described(D)),
	),
	// Turns `image`, the decoded image of a `Fetch_Image`, into the
	// description of a source of `options`. Takes ownership of `image`. nil:
	// fails with "a <name> source fetches no image".
	describe_image:          proc(
		options: ^intrinsics.type_field_type(S, "options"),
		image: mln_style.Premultiplied_Image,
		allocator: runtime.Allocator,
	) -> Described(D),
	// Whether `new_`, a loaded description that replaces `old`, changes what
	// the source says about itself, such as a tileset's tiles and attribution,
	// which the map reports as a change of the source. Either is nil for one
	// that hasn't loaded. A nil proc says false.
	metadata_changed:        proc(old, new_: ^D) -> bool,
	// The source's attribution, as its style or its description gives it. A nil
	// proc gives none.
	attribution:             proc(
		source: ^mln_style.Source_Data(S),
		allocator: runtime.Allocator,
	) -> (
		text: string,
		ok: bool,
	),
	// What an offline download fetches for the source. nil: nothing
	// (`Offline_Resources_None`).
	offline:                 proc(
		source: ^mln_style.Source_Data(S),
		allocator: runtime.Allocator,
	) -> Offline_Resources,
	// The tileset that an offline download takes the source's tiles from,
	// once the TileJSON that `Offline_Resources_Tile_Json` named arrived. nil:
	// fails with "a <name> source has no TileJSON".
	offline_tileset:         proc(
		source: ^mln_style.Source_Data(S),
		tilejson: []u8,
		allocator: runtime.Allocator,
	) -> (
		tileset: mln_style.Tileset,
		err: Maybe(string),
	),
	// What `source`, a source of the type, supplies the renderer, which
	// makes it once, as the source joins the renderer's style. Never nil.
	supply:                  proc(source: ^mln_style.Source, allocator: runtime.Allocator) -> Supply,
	// The `field` of the extension `extension` of `feature`, a feature that a
	// query found in a tile of `source`, with `args`, which can be nil. A nil
	// proc gives a null value (`{}`).
	query_feature_extension: proc(
		source: ^mln_style.Source,
		feature: ^Tile_Feature,
		extension: string,
		field: string,
		args: ^mln_style.Property_Map,
		allocator: runtime.Allocator,
	) -> (
		value: Feature_Extension_Value,
		err: mln_style.Error,
	),
	// Frees what the description owns and leaves the zero value. nil when `D`
	// owns nothing.
	destroy_description:     proc(description: ^D),
}

// What a source supplies the renderer: tiles loaded by a tile origin, or
// one image at four coordinates. Make it with `supply_tiles` or
// `supply_image`; free it with `supply_destroy`.
Supply :: union #no_nil {
	^Erased_Origin, // Owned.
	Image_Of,
}

// Destroys the origin, if it holds one.
supply_destroy :: proc(self: ^Supply) {
	switch v in self {
	case ^Erased_Origin:
		erased_origin_destroy(v)
	case Image_Of:
	}
	self^ = (^Erased_Origin)(nil)
}

// The image of a source, if it is one of the type's: the caller frees it with
// `source_image_destroy`.
@(private)
Image_Of :: proc(source: ^mln_style.Source) -> Maybe(Source_Image)

// Tiles whose data comes from `origin`, an implementation of `type`, which
// must live as long as the origin. Takes ownership of `origin`, which moves
// into a box from `allocator`.
@(require_results)
supply_tiles :: proc(origin: $O, type: ^Tile_Origin_Type(O, $T, $R), allocator := context.allocator) -> Supply {
	return erased_origin_create(origin, type, allocator)
}

// One image, which `image_of` reads from each version of the source.
@(require_results)
supply_image :: proc(image_of: Image_Of) -> Supply {
	return image_of
}

// Content of an image quad. A stream keeps its identity across frame changes.
//
// Copy one with `source_pixels_clone`; free one with `source_pixels_destroy`.
Source_Pixels :: union #no_nil {
	^mln_style.Shared_Premultiplied_Image, // Strong.
	^Frame_Slot, // Strong.
}

// Another strong reference to the image or the slot.
@(require_results)
source_pixels_clone :: proc(self: ^Source_Pixels) -> Source_Pixels {
	switch v in self {
	case ^mln_style.Shared_Premultiplied_Image:
		return support.arc_clone(v)
	case ^Frame_Slot:
		return support.arc_clone(v)
	}
	return {}
}

source_pixels_destroy :: proc(self: ^Source_Pixels) {
	switch v in self {
	case ^mln_style.Shared_Premultiplied_Image:
		support.arc_release(v)
	case ^Frame_Slot:
		support.arc_release(v)
	}
	self^ = (^mln_style.Shared_Premultiplied_Image)(nil)
}

// An image at coordinates: what an image source shows.
//
// Copy one with `source_image_clone`; free one with `source_image_destroy`.
Source_Image :: struct {
	// The image, nil until it arrives or for a source without one. The
	// renderer uploads it again when it's another allocation.
	image:       Maybe(Source_Pixels), // Owned.
	// The image's corners: top left, top right, bottom right, bottom left.
	coordinates: [4]mln_style.Lat_Lng,
}

// The copy shares the image.
@(require_results)
source_image_clone :: proc(self: ^Source_Image) -> Source_Image {
	result := Source_Image {
		coordinates = self.coordinates,
	}
	if pixels, ok := &self.image.?; ok {
		result.image = source_pixels_clone(pixels)
	}
	return result
}

source_image_destroy :: proc(self: ^Source_Image) {
	if pixels, ok := &self.image.?; ok {
		source_pixels_destroy(pixels)
	}
	self^ = {}
}

// What a source's tiles cover, and how the views they draw choose them.
Cover :: struct {
	// The size of the tiles, in pixels.
	tile_size:   u16,
	// The zoom levels that have tiles of their own.
	zoom_range:  mln_style.Range(u8),
	// The bounds outside which there are no tiles.
	bounds:      Maybe(mln_style.Lat_Lng_Bounds),
	// Whether the tiles that cover a view are of the zoom level nearest the
	// view's, as for raster tiles, rather than the level below it.
	round_zoom:  bool,
	// Whether a view past the highest zoom level that has tiles asks for
	// overscaled tiles of its own zoom, rather than drawing that level's
	// tiles larger.
	overscale:   bool,
	// Whether, in continuous mode, the map first loads tiles a few zoom
	// levels below the view's, and keeps the globe's lowest level loaded.
	prefetch:    bool,
	// Whether the tiles' geometry lays out in the update that delivers it,
	// on the renderer's thread, rather than on the tile workers.
	synchronous: bool,
}

// Where a source's tiles get their data: what each tile has of the
// source's data, and how it loads.
//
// `O` is the origin. `T` is what the origin keeps of each tile: the engine
// destroys it (`destroy_tile`) as the tile goes, which lets go of what it
// holds, such as a request or a subscription. `R` is the reply: what a tile's
// load gets back, which `receive` takes in; replies cross threads.
//
// An implementation is a variable that isn't written after start, passed beside
// its origin to `supply_tiles`. What a nil proc stands for is beside it.
Tile_Origin_Type :: struct($O, $T, $R: typeid) {
	// The kind of tiles this origin supplies.
	kind:           proc(self: ^O) -> Tile_Kind,
	// Monotonic version counter of source-wide data or parameters. Whenever this
	// advances past a retained tile's recorded version, the engine calls
	// `refresh` on that tile. nil: 0.
	source_version: proc(self: ^O) -> u64,
	// Takes in the source as the style has it now, before the cover's
	// update, in each of the renderer's updates. Returns what the tiles
	// cover, or nil while the source has nothing to make tiles from.
	update:         proc(self: ^O, update: ^Origin_Update) -> Maybe(Cover),
	// Starts a new tile and returns the origin's state of it.
	start:          proc(self: ^O, cx: ^Load_Context) -> T,
	// Takes in `reply`, which came for the tile's latest load. Takes ownership
	// of `reply`.
	receive:        proc(self: ^O, tile: ^T, reply: R, cx: ^Load_Context),
	// Called on first assignment (`previous` is nil) and whenever a tile's
	// necessity changes (`previous != load_context_necessity(cx)`). nil: does
	// nothing.
	set_necessity:  proc(self: ^O, tile: ^T, previous: Maybe(Tile_Necessity), cx: ^Load_Context),
	// Called when a retained tile's recorded `source_version` lags behind
	// `source_version`. Returns `true` if the tile has caught up to
	// the current version (updating its recorded version), or `false` to be
	// called again once pending work completes / on the next update. nil: true.
	refresh:        proc(self: ^O, tile: ^T, cx: ^Load_Context) -> bool,
	// The engine retries the required tile's failed loads before each still
	// image. nil: does nothing.
	retry:          proc(self: ^O, tile: ^T, cx: ^Load_Context),
	// The engine couldn't lay out or decode what the tile last took in. nil:
	// does nothing.
	failed:         proc(self: ^O, tile: ^T, cx: ^Load_Context),
	// These destroy an origin, its state of a tile and a reply that no tile
	// takes in: each frees what the value owns and leaves the zero value. nil
	// when the type owns nothing.
	destroy:        proc(self: ^O),
	destroy_tile:   proc(tile: ^T),
	destroy_reply:  proc(reply: ^R),
}

// What the map says of its tiles, which an origin reads as it updates
// (`origin_update_map`).
//
// Copy one with `source_map_settings_clone`; free one with
// `source_map_settings_destroy`.
Source_Map_Settings :: struct {
	mode:        Map_Mode,
	pixel_ratio: f32,
	world:       mln_style.World_Mapping, // Owned.
	max_zoom:    f64,
	file_source: ^File_Source, // Strong; may be nil.
}

// The copy shares the world mapping and the file source.
@(require_results)
source_map_settings_clone :: proc(self: ^Source_Map_Settings) -> Source_Map_Settings {
	return {
		mode = self.mode,
		pixel_ratio = self.pixel_ratio,
		world = mln_style.world_mapping_clone(&self.world),
		max_zoom = self.max_zoom,
		file_source = file_source_retain(self.file_source),
	}
}

source_map_settings_destroy :: proc(self: ^Source_Map_Settings) {
	mln_style.world_mapping_destroy(&self.world)
	file_source_release(self.file_source)
	self^ = {}
}

// Writes `MapSettings { mode: .., pixel_ratio: .., world: .., max_zoom: ..,
// file_source: Some(..) }`, or `None` for its last field.
source_map_settings_debug_format :: proc(b: ^strings.Builder, self: ^Source_Map_Settings) {
	strings.write_string(b, "MapSettings { mode: ")
	strings.write_string(b, map_mode_debug_names[self.mode])
	strings.write_string(b, ", pixel_ratio: ")
	support.write_rust_debug_f32(b, self.pixel_ratio)
	strings.write_string(b, ", world: ")
	mln_style.world_mapping_debug_format(b, &self.world)
	strings.write_string(b, ", max_zoom: ")
	support.write_rust_debug_f64(b, self.max_zoom)
	strings.write_string(b, ", file_source: ")
	strings.write_string(b, "Some(..)" if self.file_source != nil else "None")
	strings.write_string(b, " }")
}

// A tile origin's update: the source as the style has it, what the map
// says of its tiles, and the tiles, which the origin can clear or load again.
// Stack-built; never stored.
Origin_Update :: struct {
	parts: Update_Parts,
}

// The source as the style has it now. Borrowed: valid for the update.
@(require_results)
origin_update_source :: proc(self: ^Origin_Update) -> ^mln_style.Source {
	return self.parts.source
}

// What the map says of its tiles. Borrowed: valid for the update.
@(require_results)
origin_update_map :: proc(self: ^Origin_Update) -> ^Source_Map_Settings {
	return self.parts.map_
}

// The renderer's thread pool. Borrowed: valid for the update.
@(require_results)
origin_update_pool :: proc(self: ^Origin_Update) -> ^Pool {
	return &self.parts.ctx.pool.pool
}

// Whether the source's tiles lay out again.
@(require_results)
origin_update_needs_relayout :: proc(self: ^Origin_Update) -> bool {
	return self.parts.needs_relayout
}

// Lets go of every tile.
origin_update_clear_tiles :: proc(self: ^Origin_Update) {
	source_tiles_clear_all(self.parts.tiles, self.parts.ctx)
}

// Lets go of the cached tiles, those the view no longer needs.
origin_update_clear_cache :: proc(self: ^Origin_Update) {
	source_tiles_cache_clear(self.parts.tiles, self.parts.ctx)
}

// Replaces the bounds of the source layer's vertex heights in meters. Use the
// empty name for a source without named layers. Pass nil when new data has no
// Z. Clearing all tiles forgets the bounds.
origin_update_set_height_range :: proc(self: ^Origin_Update, layer: string, range: Maybe(mln_style.Range(f32))) {
	info := &self.parts.tiles.info
	if bounds, ok := range.?; ok {
		source_info_height_range(info, layer)^ = bounds
	} else if name, _ := delete_key(&info.height_ranges, layer); name != "" {
		delete(name, info.allocator)
	}
}

// Sets how a raster-dem source's pixels encode elevations.
origin_update_set_encoding :: proc(self: ^Origin_Update, encoding: mln_style.Raster_Encoding) {
	self.parts.tiles.info.dem_encoding = encoding
}

// Whether this origin can report missing tiles that need an ancestor
// in their place (`load_context_missing`). Defaults to true. An origin
// that never does can let the renderer release data used to cut those
// ancestors to their uncovered parts.
origin_update_set_sparse :: proc(self: ^Origin_Update, sparse: bool) {
	self.parts.tiles.info.sparse = sparse
}

// Changes each tile of the cover (not the cache) that `filter` picks, through
// `f`, which gets the origin's tile state: `T` is the origin's tile type, and a
// tile whose state is another type is left alone.
origin_update_update_tiles :: proc(
	self: ^Origin_Update,
	filter: proc(id: Data_Tile_ID, data: $D) -> bool,
	f: proc(tile: ^$T, cx: ^Load_Context, data: D),
	data: D,
) {
	it := source_tiles_updates(self.parts.tiles, self.parts.ctx)
	for tile, slot in source_tiles_updates_next(&it) {
		if place_is_cached(slot.place) || !filter(slot.tile.id, data) {
			continue
		}
		state := tile_update_take_state(tile) or_continue
		if typed_state := typed(T, support.erased_lend(state)); typed_state != nil {
			cx := Load_Context {
				tile = tile,
			}
			f(typed_state, &cx, data)
		}
		tile.tile.load.state = state
	}
}

// A tile, as a tile origin's hook sees it: what the engine knows of it,
// and what the origin can do to it. Stack-built; never stored.
//
// It carries no reply type: the origin's `replier_send` calls must send the `R`
// of its `Tile_Origin_Type`.
Load_Context :: struct {
	tile: ^Tile_Update, // Borrowed: valid for the hook's call.
}

// The tile's canonical id and overscaled layout zoom.
@(require_results)
load_context_id :: proc(self: ^Load_Context) -> Data_Tile_ID {
	return self.tile.tile.id
}

// How much the view needs the tile now.
@(require_results)
load_context_necessity :: proc(self: ^Load_Context) -> Tile_Necessity {
	return tile_store_loading_load_necessity(&self.tile.tile.load)
}

// When the tile's requests start among those that wait for a connection:
// a new handle to the tile's order, which the caller frees with
// `request_order_destroy`.
@(require_results)
load_context_order :: proc(self: ^Load_Context) -> Request_Order {
	return request_order_clone(&self.tile.tile.load.order)
}

// Sets when the tile's data was modified, when it expires, and until
// when it may be shown, which the engine's cache keeps to.
load_context_set_times :: proc(self: ^Load_Context, times: Tile_Times) {
	self.tile.tile.load.times = times
}

// Whether the tile can draw, if only some of its layers.
@(require_results)
load_context_is_renderable :: proc(self: ^Load_Context) -> bool {
	return tile_is_renderable(self.tile.tile)
}

// Whether the tile's layout/decode pipeline is currently active.
@(require_results)
load_context_is_pipeline_active :: proc(self: ^Load_Context) -> bool {
	return pipeline_is_active(&self.tile.tile.pipeline)
}

// Starts a load, the tile's latest from now on, whose replies the
// returned replier sends. Free it with `replier_destroy`.
load_context_begin_load :: proc(self: ^Load_Context) -> Replier {
	load := tile_update_begin_load(self.tile)
	tile := tile_update_key(self.tile)
	return {inbox = inbox_sender_clone(&self.tile.store.inbox), tile = tile, load = load}
}

// Marks the tile as reloading while keeping its currently shown contents
// visible until the replacement answer arrives.
load_context_reload :: proc(self: ^Load_Context) {
	tile_update_reload(self.tile)
}

// Gives the tile what a load brought, which it lays out or decodes;
// nil settles an empty tile inline without hitting a worker. Takes ownership
// of `payload` on every path.
//
// Delivering a payload whose variant does not match the origin's
// `Tile_Kind` fails the tile instead of settling it.
load_context_deliver :: proc(self: ^Load_Context, payload: Maybe(Tile_Payload)) {
	payload := payload
	kind := self.tile.source.kind
	given, has_payload := &payload.?
	switch kind {
	case .Geometry:
		if !has_payload {
			tile_update_take_data(self.tile, nil)
			return
		}
		if geometry, ok := given.(Tile_Payload_Geometry); ok {
			tile_update_take_data(self.tile, geometry.tile_data)
			return
		}
	case .Raster, .Dem:
		if !has_payload {
			tile_update_take_image(self.tile, nil)
			return
		}
		if image, ok := given.(Tile_Payload_Image); ok {
			tile_update_take_image(self.tile, Data(image))
			return
		}
	}
	tile_update_fail(
		self.tile,
		mln_style.error_failedf(
			"tile payload (%s) does not match tile kind (%s)",
			tile_payload_label(given),
			tile_kind_debug_names[kind],
		),
	)
	tile_payload_destroy(given)
}

// A load found that the source has no tile here: a tile of another
// zoom level draws in its place.
load_context_missing :: proc(self: ^Load_Context) {
	tile_update_take_missing(self.tile)
}

// As `load_context_missing`, but only a parent from zoom level
// `zoom` up stands in for the tile.
load_context_missing_down_to :: proc(self: ^Load_Context, zoom: u8) {
	tile_update_take_missing_down_to(self.tile, zoom)
}

// The tile couldn't load: it keeps what it shows, and the engine
// reports `error`, which it copies.
load_context_fail :: proc(self: ^Load_Context, error: mln_style.Error) {
	tile_update_fail(self.tile, error)
}

// The tile's load failed and waits to be tried again. Copies `error`.
load_context_fail_retrying :: proc(self: ^Load_Context, error: mln_style.Error) {
	tile_update_fail_retrying(self.tile, error)
}

// A load found the tile's data unchanged.
load_context_keep_data :: proc(self: ^Load_Context) {
	tile_update_keep_data(self.tile)
}

// The tile has done what it can while optional, such as looking in a cache.
load_context_tried_optional :: proc(self: ^Load_Context) {
	self.tile.tile.load.tried_optional = true
}

// Drops a geometry tile's data and style so it lays out anew once it has both.
load_context_reset :: proc(self: ^Load_Context) {
	tile_update_reset(self.tile)
}

// Reports what the tile's load did: requested from the cache or network,
// or loaded from either. Asserts that `op` is one of those four.
load_context_report :: proc(self: ^Load_Context, op: Tile_Operation) {
	#partial switch op {
	case .Requested_From_Cache, .Requested_From_Network, .Load_From_Cache, .Load_From_Network:
	case:
		// A fault in the origin's code, which gives `op`.
		fmt.assertf(false, "an origin reports its loads' requests and answers, not %s", tile_operation_debug_names[op])
	}
	tile_update_action(self.tile, op)
}

// The tile changed: the renderer needs a frame.
load_context_changed :: proc(self: ^Load_Context) {
	store_context_changed(self.tile.store)
}

// Sends the replies of one of a tile's loads to the tile, from any thread.
// Free it with `replier_destroy`. Crosses threads.
Replier :: struct {
	inbox: Inbox_Sender, // Owned.
	tile:  Job_Tile_Key,
	load:  u64,
}

// Another replier of the same load.
@(require_results)
replier_clone :: proc(self: ^Replier) -> Replier {
	return {inbox = inbox_sender_clone(&self.inbox), tile = self.tile, load = self.load}
}

replier_destroy :: proc(self: ^Replier) {
	inbox_sender_destroy(&self.inbox)
	self^ = {}
}

// Sends `reply`, which the tile takes in at the renderer's next update
// if the load is still its latest.
//
// Takes ownership of `reply`, which moves into a box from
// `support.process_allocator()`, as any thread sends it. `R` is the reply type
// of the origin's `Tile_Origin_Type`, exactly: a reply of another type is
// destroyed unread. `destroy_reply` destroys one that the tile doesn't take in:
// the table's `destroy_reply`, nil when `R` owns nothing. An origin whose reply
// type is `struct {}` sends `replier_send(&replier)`.
replier_send :: proc {
	replier_send_reply,
	replier_send_signal,
}

@(private)
replier_send_reply :: proc(self: ^Replier, reply: $R, destroy_reply: proc(reply: ^R)) {
	inbox_sender_send(
		&self.inbox,
		Tile_Event_Load {
			tile = self.tile,
			load = self.load,
			reply = support.erased_make(reply, destroy_reply, support.process_allocator()),
		},
	)
}

@(private)
replier_send_signal :: proc(self: ^Replier) {
	reply: struct{}
	replier_send_reply(self, reply, nil)
}
