#+test
package mln_engine

// The engine's shared test support.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// Checks that a proc with the results `(value, ok)` found `expected`: `expect_present(t, f(x), 3.0)`.
@(private)
expect_present :: proc(t: ^testing.T, value: $T, ok: bool, expected: T, loc := #caller_location) {
	testing.expectf(t, ok && value == expected, "expected %v, got %v, ok: %v", expected, value, ok, loc = loc)
}

// Checks that a proc with the results `(value, ok)` found nothing: `expect_absent(t, f(x))`.
@(private)
expect_absent :: proc(t: ^testing.T, value: $T, ok: bool, loc := #caller_location) {
	testing.expectf(t, !ok, "expected nothing, got %v", value, loc = loc)
}

// The registry of `registry`, made once from `support.process_allocator()`.
@(private = "file")
shared_registry: struct {
	once:     sync.Once,
	registry: ^Registry, // Strong.
}

// The registrations that the tests' maps, renderers and styles use: the
// specification's expression functions, the tests' layer types and source
// types, and the built-in projections. A new strong reference; release it with
// `support.arc_release`.
@(private, require_results)
registry :: proc() -> ^Registry {
	sync.once_do(&shared_registry.once, proc() {
		context.allocator = support.process_allocator()
		builder := registry_builder()
		shared_registry.registry = registry_builder_build(builder)
	})
	return support.arc_clone(shared_registry.registry)
}

// A builder that holds `registry`'s registrations, for a test that adds
// its own. Returns memory from `allocator`; free it with
// `registry_builder_destroy`, or use it up with `registry_builder_build`.
@(private, require_results)
registry_builder :: proc(allocator := context.allocator) -> Registry_Builder {
	register :: proc(builder: ^Registry_Builder) -> mln_style.Register_Error {
		mln_style.register_builtin_functions(&builder.functions) or_return
		register_builtin_projections(builder) or_return
		register_layer_types(builder) or_return
		return register_source_types(builder)
	}
	builder := registry_builder_make(allocator)
	if err := register(&builder); err != nil {
		text := strings.builder_make(context.temp_allocator)
		mln_style.register_error_format(&text, err)
		fmt.panicf("the tests' types register into an empty builder: %s", strings.to_string(text))
	}
	return builder
}

// The bytes of `relative`, a file of the package's testdata/. A file that
// can't be read ends the test with its path. Returns memory from `allocator`.
@(private, require_results)
testdata :: proc(relative: string, allocator := context.allocator) -> [dynamic]u8 {
	path := testkit.crate_file(
		"crates/core/engine",
		strings.concatenate({"testdata/", relative}, context.temp_allocator),
	)
	bytes_, err := os.read_entire_file(path, context.temp_allocator)
	fmt.assertf(err == nil, "%s: %v", path, err)
	return slice.clone_to_dynamic(bytes_, allocator)
}

// An opaque PNG whose pixels differ from their neighbours. A strong
// reference from `allocator`; release it with `support.arc_release`.
@(private, require_results)
png_ :: proc(width, height: u32, allocator := context.allocator) -> Data {
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {width, height}, context.temp_allocator)
	for i in 0 ..< len(image.data) / 4 {
		pixel := image.data[i * 4:][:4]
		pixel[0], pixel[1], pixel[2], pixel[3] = u8(i % 251), u8(i / 7 % 253), u8(i * 3 % 255), 255
	}
	return mln_wire.shared_bytes_create(encode_png(&image, allocator), allocator)
}

// A 16 by 16 DEM image whose pixels differ from their neighbours and from
// those of other `seed`s. A strong reference from `allocator`; release it with
// `support.arc_release`.
@(private, require_results)
dem_png :: proc(seed: u32, allocator := context.allocator) -> Data {
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {16, 16}, context.temp_allocator)
	for n in 0 ..< len(image.data) / 4 {
		i := u32(n)
		pixel := image.data[n * 4:][:4]
		pixel[0], pixel[1], pixel[2], pixel[3] =
			u8((seed * 37 + i) % 256), u8(i * 7 % 256), u8((i * 3 + seed) % 256), 255
	}
	return mln_wire.shared_bytes_create(encode_png(&image, allocator), allocator)
}

// Tile workers in `count` worker instances on threads, reached only
// through the worker codec. Returns memory from `allocator`; free it with
// `remote_workers_destroy`.
@(private, require_results)
remote_workers :: proc(count: int, allocator := context.allocator) -> Remote_Workers {
	Captures :: struct {
		registry:  ^Registry, // Strong.
		count:     int,
		allocator: runtime.Allocator,
	}
	registry_ := registry()
	captures := Captures{support.arc_clone(registry_), count, allocator}
	return remote_workers_make(registry_, support.task_make(captures, proc(c_: ^Captures, call: ^Start_Call) {
				instances := thread_worker_instances_make(c_.count, c_.registry, &call.replies, c_.allocator)
				c_.registry = nil
				call.instances = thread_worker_instances_create(instances)
			}, proc(c_: ^Captures) {support.arc_release(c_.registry)}, allocator), allocator)
}

// A pool for a test's background work. Returns memory from `allocator`; free
// it with `pool_destroy`.
@(private, require_results)
pool :: proc(allocator := context.allocator) -> Pool {
	return pool_make(4, allocator)
}

// The time a test's clock starts at, from which the test moves it. Any
// time does, so it's the system's, read once: what the test checks then
// happens at the times it gives, however slowly it runs.
@(private, require_results)
start_time :: proc() -> time.Tick {
	return mln_style.clock_now(nil)
}

// Holds `clock` at `start_time`, which it returns: the animations,
// fades and scheduled changes on it move only as the test moves it.
@(private)
hold_clock :: proc(clock: ^Transform_Frame_Clock) -> time.Tick {
	start := start_time()
	transform_frame_clock_hold(clock, start)
	return start
}

// A tile store whose jobs run on `workers` and which frees and parses glyphs on
// `pool_`, with no images and no sprite loaded. Takes ownership of `workers`.
// Returns memory from `allocator`; free it with `tile_store_destroy`.
@(private, require_results)
tile_store :: proc(pool_: ^Task_Group, workers: ^Tile_Workers, allocator := context.allocator) -> Tile_Store {
	wake := support.arc_closure_from_proc(proc(env: rawptr) {}, allocator)
	return waking_store(pool_, workers, wake, allocator)
}

// A `tile_store` that calls `wake` whenever a reply or glyphs arrive for
// it, for a test that waits for them. Takes ownership of `workers` and of a strong
// reference to `wake`.
@(private, require_results)
waking_store :: proc(
	pool_: ^Task_Group,
	workers: ^Tile_Workers,
	wake: ^Inbox_Waker,
	allocator := context.allocator,
) -> Tile_Store {
	glyphs := glyph_store_make(
		{},
		support.arc_create(glyph_cache_default(allocator), glyph_cache_destroy, allocator),
		task_group_clone(pool_),
		default_engine(allocator),
		support.arc_clone(wake),
		allocator,
	)
	return tile_store_make(
		workers,
		glyphs,
		image_store_default(allocator),
		8192,
		registry(),
		task_group_clone(pool_),
		wake,
		allocator,
	)
}

// A `waking_store` whose jobs run on `pool_`, which wakes `run_loop`: a
// test that runs the loop parks it until a task or a reply arrives.
@(private, require_results)
pool_store_waking :: proc(
	pool_: ^Task_Group,
	run_loop: ^Queue(struct {}),
	allocator := context.allocator,
) -> Tile_Store {
	run_loop_ := queue_downgrade(run_loop)
	return waking_store(
		pool_,
		pool_workers_create(pool_workers_make(task_group_clone(pool_), 8, allocator)),
		support.arc_closure_create(run_loop_, proc(env: rawptr) {
				if strong, ok := weak_queue_upgrade((^Weak_Queue(struct {}))(env)); ok {
					defer queue_destroy(&strong)
					queue_wake(&strong)
				}
			}, weak_queue_destroy, allocator),
		allocator,
	)
}

// A tile store whose jobs run on `pool_`. Returns memory from `allocator`;
// free it with `tile_store_destroy`.
@(private, require_results)
pool_store :: proc(pool_: ^Task_Group, allocator := context.allocator) -> Tile_Store {
	workers := pool_workers_create(pool_workers_make(task_group_clone(pool_), 8, allocator))
	return tile_store(pool_, workers, allocator)
}

// One update of `store`'s tiles, as the renderer's: gives the
// images asked for their update, takes in what arrived and starts the next
// jobs. Returns whether a tile of a source with synchronous updates laid
// out.
@(private)
update :: proc(store: ^Tile_Store) -> bool {
	image_store_begin_update(&store.ctx.images)
	tile_store_receive(store)
	return tile_store_drive(store)
}

// An origin whose tiles load nothing themselves: the test gives
// them their data, at once or as a reply to a load it began, which
// delivers the payload it holds. Its tiles cover 512-pixel tiles of every
// zoom.
@(private)
Given :: distinct mln_style.Source_Kind

// The replies of `Given` are `Maybe(Tile_Payload)`s.
@(private = "file", rodata)
given_type := Tile_Origin_Type(Given, struct {}, Maybe(Tile_Payload)) {
	kind          = given_kind,
	update        = given_update,
	start         = given_start,
	receive       = given_receive,
	destroy_reply = given_destroy_reply,
}

@(private = "file")
given_kind :: proc(self: ^Given) -> Tile_Kind {
	kind, ok := tile_kind_from_source_kind(mln_style.Source_Kind(self^))
	fmt.assertf(ok, "Given uses a tile source kind")
	return kind
}

@(private = "file")
given_update :: proc(self: ^Given, update: ^Origin_Update) -> Maybe(Cover) {
	return given_cover(mln_style.Source_Kind(self^))
}

@(private = "file")
given_start :: proc(self: ^Given, cx: ^Load_Context) -> struct{} {
	return {}
}

// Takes ownership of `payload`.
@(private = "file")
given_receive :: proc(self: ^Given, tile: ^struct{}, payload: Maybe(Tile_Payload), cx: ^Load_Context) {
	load_context_deliver(cx, payload)
}

// Destroys the payload, if the reply holds one.
@(private = "file")
given_destroy_reply :: proc(reply: ^Maybe(Tile_Payload)) {
	if payload, ok := &reply.?; ok {
		tile_payload_destroy(payload)
	}
	reply^ = nil
}

// What a `Given` origin's tiles of `kind` cover, chosen as a tileset's
// of the kind.
@(private = "file")
given_cover :: proc(kind: mln_style.Source_Kind) -> Cover {
	raster := kind != .Geometry
	return Cover {
		tile_size = mln_style.TILE_SIZE_I,
		zoom_range = mln_style.Range(u8){min = 0, max = 22},
		bounds = nil,
		round_zoom = raster,
		overscale = !raster,
		prefetch = true,
		synchronous = false,
	}
}

// A `Given` origin of tiles of `kind`: a box from `allocator` that the caller
// owns.
@(private, require_results)
given :: proc(kind: mln_style.Source_Kind, allocator := context.allocator) -> ^Erased_Origin {
	tiles: mln_style.Source_Kind
	switch kind {
	case .Geometry, .None, .Any:
		tiles = .Geometry
	case .Raster:
		tiles = .Raster
	case .Raster_Dem:
		tiles = .Raster_Dem
	}
	return erased_origin_create(Given(tiles), &given_type, allocator)
}

// The origin that the tests' type of `source` supplies: a box from `allocator`
// that the caller owns.
@(private, require_results)
origin_of :: proc(source: ^mln_style.Source, allocator := context.allocator) -> ^Erased_Origin {
	registry_ := registry()
	defer support.arc_release(registry_)
	info := mln_style.source_info(source)
	source_type := registry_source_type(registry_, info.name)
	fmt.assertf(source_type != nil, "a source type of the tests")
	origin, ok := erased_source_type_supply(source_type, source, allocator).(^Erased_Origin)
	fmt.assertf(ok, "a source with tiles")
	return origin
}

// How the tests' type of `source`, an image source, reads its
// image.
@(private, require_results)
image_of :: proc(source: ^mln_style.Source) -> Image_Of {
	registry_ := registry()
	defer support.arc_release(registry_)
	info := mln_style.source_info(source)
	source_type := registry_source_type(registry_, info.name)
	fmt.assertf(source_type != nil, "a source type of the tests")
	image, ok := erased_source_type_supply(source_type, source).(Image_Of)
	fmt.assertf(ok, "an image source")
	return image
}

// The tileset origin's state of `tile`, a tile of a tileset
// source. Borrowed: valid while the tile keeps its state.
@(private, require_results)
tileset_tile :: proc(tile: ^Tile) -> ^Test_Tileset_Tile {
	state := tile.load.state
	fmt.assertf(state.ptr != nil, "the origin's state of the tile")
	tileset, ok := support.erased_get(state, Test_Tileset_Tile)
	fmt.assertf(ok, "a tileset tile")
	return tileset
}

// What a test's map says of its tiles: drawn for `mode`, loaded through
// `file_source`, which may be nil, a strong reference it takes ownership of.
// Free it with `source_map_settings_destroy`.
@(private, require_results)
map_settings :: proc(mode: Map_Mode, file_source: ^File_Source) -> Source_Map_Settings {
	return Source_Map_Settings{mode = mode, pixel_ratio = 1.0, world = {}, max_zoom = 22.0, file_source = file_source}
}

// One tile of a source of its own in a store, driven as the
// renderer drives it, whose data the test gives it. Made by `one_tile_make` or
// `one_tile_with_origin`; free it with `one_tile_destroy`.
@(private)
One_Tile :: struct {
	store: Tile_Store, // Owned.
	key:   Source_Key,
	id:    Data_Tile_ID,
	mode:  Map_Mode,
}

@(private)
one_tile_destroy :: proc(self: ^One_Tile) {
	tile_store_destroy(&self.store)
	self^ = {}
}

// Tile `id` of kind `kind` in `store`, laid out for `mode`. Takes ownership of
// `store`.
@(private, require_results)
one_tile_make :: proc(
	store: Tile_Store,
	kind: mln_style.Source_Kind,
	id: Data_Tile_ID,
	mode: Map_Mode,
	allocator := context.allocator,
) -> One_Tile {
	store := store
	key := tile_store_add_source(&store, strings.clone("s", store.ctx.allocator), given(kind, allocator))
	source, ok := &store.sources[key]
	fmt.assertf(ok, "the source")
	source.info.cover = given_cover(kind)
	tiles := One_Tile {
		store = store,
		key   = key,
		id    = id,
		mode  = mode,
	}
	one_tile_add(&tiles, id)
	return tiles
}

@(private = "file")
one_tile_params :: proc(self: ^One_Tile) -> Layout_Params {
	return Layout_Params {
		mode = self.mode,
		pixel_ratio = 1.0,
		subdivision_granularity = mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
		first_load = true,
	}
}

// Tiles `ids` of `source`, in `store`, whose data comes from the origin its
// type supplies, loaded through `file_source`, which may be nil, and laid out
// for `mode`. The origin takes in `source`, then the tiles' loads start as a
// cover starts them. Takes ownership of `store` and of a strong reference to
// `file_source`.
@(private, require_results)
one_tile_with_origin :: proc(
	store: Tile_Store,
	source: ^mln_style.Source,
	file_source: ^File_Source,
	ids: []Data_Tile_ID,
	mode: Map_Mode,
	allocator := context.allocator,
) -> One_Tile {
	store := store
	key := tile_store_add_source(&store, strings.clone("source", store.ctx.allocator), origin_of(source, allocator))
	tiles := One_Tile {
		store = store,
		key   = key,
		id    = ids[0],
		mode  = mode,
	}
	params := one_tile_params(&tiles)
	tiles_of_source, ok := &tiles.store.sources[key]
	ctx := &tiles.store.ctx
	fmt.assertf(ok, "the source")
	settings := map_settings(mode, file_source)
	cover := source_tiles_update_origin(tiles_of_source, source, ctx, &settings, false)
	source_map_settings_destroy(&settings)
	fmt.assertf(cover != nil, "the source has tiles")
	for id in ids {
		added := source_tiles_add_tile(tiles_of_source, id, params, ctx)
		fmt.assertf(added, "a tile")
	}
	return tiles
}

// Sets how much tile `id` is needed.
@(private)
one_tile_set_necessity :: proc(self: ^One_Tile, id: Data_Tile_ID, necessity: Tile_Necessity) {
	tile, source := one_tile_begin_at(self, id)
	tile_update_set_necessity(&tile, necessity)
	source_tiles_end_update(source, &tile)
}

// Adds another tile, `id`, to the source, which loads nothing itself.
@(private)
one_tile_add :: proc(self: ^One_Tile, id: Data_Tile_ID) {
	params := one_tile_params(self)
	source, ok := &self.store.sources[self.key]
	fmt.assertf(ok, "the source")
	tile, made := source_info_make_tile(&source.info, id, params)
	fmt.assertf(made, "a tile")
	state: struct{}
	tile.load.state = support.erased_make(state, nil, source.info.allocator)
	source_tiles_insert(source, tile)
}

// Borrowed: valid until the store changes.
@(private, require_results)
one_tile_tile :: proc(self: ^One_Tile) -> ^Tile {
	return one_tile_tile_at(self, self.id)
}

// The layout parameters of the tile.
@(private, require_results)
one_tile_tile_params :: proc(self: ^One_Tile) -> Layout_Params {
	return one_tile_layout(self).params
}

// The layout of the tile, a geometry tile. Borrowed: valid until the store
// changes.
@(private, require_results)
one_tile_layout :: proc(self: ^One_Tile) -> ^Layout {
	layout := pipeline_layout(&one_tile_tile(self).pipeline)
	fmt.assertf(layout != nil, "a geometry tile")
	return layout
}

// Borrowed: valid until the store changes.
@(private, require_results)
one_tile_tile_at :: proc(self: ^One_Tile, id: Data_Tile_ID) -> ^Tile {
	source := &self.store.sources[self.key]
	tile := source_tiles_tile(source, id) if source != nil else nil
	fmt.assertf(tile != nil, "the tile")
	return tile
}

// Runs the jobs, which this takes ownership of, and clears the list.
@(private)
run_compile_jobs :: proc(jobs: ^[dynamic]mln_gfx.Compile_Job) {
	for &job in jobs {
		support.job_run(&job)
	}
	clear(jobs)
}

// Begins an update of the tile: the caller changes `tile`, and ends the
// update with `source_tiles_end_update(source, &tile)`.
@(private, require_results)
one_tile_begin :: proc(self: ^One_Tile) -> (tile: Tile_Update, source: ^Source_Tiles) {
	return one_tile_begin_at(self, self.id)
}

// Begins an update of tile `id`, as `one_tile_begin`.
@(private, require_results)
one_tile_begin_at :: proc(self: ^One_Tile, id: Data_Tile_ID) -> (tile: Tile_Update, source: ^Source_Tiles) {
	ok: bool
	source, ok = &self.store.sources[self.key]
	fmt.assertf(ok, "the source")
	tile, ok = source_tiles_begin_update(source, id, &self.store.ctx)
	fmt.assertf(ok, "the tile")
	return
}

// Borrows `style_`: the tile keeps a reference of its own.
@(private)
one_tile_set_style :: proc(self: ^One_Tile, style_: ^Source_Style) {
	params := one_tile_params(self)
	tile, source := one_tile_begin(self)
	tile_update_set_style(&tile, style_, params.pixel_ratio, params.subdivision_granularity)
	source_tiles_end_update(source, &tile)
}

// Gives a geometry tile `data`, as a load of its own. Takes ownership of `data`.
@(private)
one_tile_set_data :: proc(self: ^One_Tile, data: Maybe(Tile_Tile_Data)) {
	tile, source := one_tile_begin(self)
	tile_update_take_data(&tile, data)
	source_tiles_end_update(source, &tile)
}

// Gives raster tile `id` the image `data`, nil for none, as a load of its own.
// Takes ownership of a strong reference to `data`.
@(private)
one_tile_set_image :: proc(self: ^One_Tile, id: Data_Tile_ID, data: Data) {
	tile, source := one_tile_begin_at(self, id)
	tile_update_take_image(&tile, data)
	source_tiles_end_update(source, &tile)
}

// Gives tile `id` no data, as a load that finds the tileset has no
// tile there.
@(private)
one_tile_set_missing :: proc(self: ^One_Tile, id: Data_Tile_ID) {
	tile, source := one_tile_begin_at(self, id)
	tile_update_take_missing(&tile)
	source_tiles_end_update(source, &tile)
}

// What the store reported its tiles went through since the last call. Returns
// memory from `allocator`.
@(private)
one_tile_actions :: proc(self: ^One_Tile, allocator := context.allocator) -> []Tile_Operation {
	actions := make([dynamic]Tile_Operation, allocator)
	events := tile_store_take_events(&self.store)
	defer delete(events)
	for &event in events {
		switch e in event {
		case Store_Event_Action:
			append(&actions, e.op)
		case Store_Event_Changed, Store_Event_Error:
		}
		store_event_destroy(&event, self.store.ctx.allocator)
	}
	return actions[:]
}

// The errors the store reported since the last call. Returns memory from
// `allocator`, the texts included.
@(private)
one_tile_errors :: proc(self: ^One_Tile, allocator := context.allocator) -> []string {
	errors := make([dynamic]string, allocator)
	events := tile_store_take_events(&self.store)
	defer delete(events)
	for &event in events {
		switch e in event {
		case Store_Event_Error:
			append(&errors, strings.clone(e.error.message, allocator))
		case Store_Event_Changed, Store_Event_Action:
		}
		store_event_destroy(&event, self.store.ctx.allocator)
	}
	return errors[:]
}

// One update of the store.
@(private)
one_tile_update :: proc(self: ^One_Tile) -> bool {
	return update(&self.store)
}

// Updates the store until the tiles `ids` are all complete, updating at
// least once.
@(private)
one_tile_settle :: proc(self: ^One_Tile, ids: []Data_Tile_ID) {
	for {
		one_tile_update(self)
		complete := true
		for id in ids {
			if !tile_is_complete(one_tile_tile_at(self, id)) {
				complete = false
				break
			}
		}
		if complete {
			return
		}
		thread.yield()
	}
}

// Whether the tile shows a layout.
@(private, require_results)
one_tile_shows_layout :: proc(self: ^One_Tile) -> bool {
	contents := tile_contents(one_tile_tile(self))
	return contents != nil && contents_geometry(contents) != nil
}

// Lets go of the tile, as its source does when it leaves the cache.
@(private)
one_tile_drop_tile :: proc(self: ^One_Tile) {
	one_tile_drop_tile_at(self, self.id)
}

// Lets go of tile `id`.
@(private)
one_tile_drop_tile_at :: proc(self: ^One_Tile, id: Data_Tile_ID) {
	source, ok := &self.store.sources[self.key]
	ctx := &self.store.ctx
	fmt.assertf(ok, "the source")
	source_tiles_release(source, id, ctx)
}

// A source's style of `layers`, without global state or font
// faces. Borrows `layers`: the style keeps a reference of its own to each. A strong
// reference from `allocator`; release it with `support.arc_release`.
@(private, require_results)
style :: proc(layers: []^Erased_Evaluated_Layer, allocator := context.allocator) -> ^Source_Style {
	kept := make([dynamic]^Erased_Evaluated_Layer, 0, len(layers), allocator)
	for item in layers {
		append(&kept, erased_evaluated_layer_retain(item))
	}
	return support.arc_create(
		Source_Style {
			version = 0,
			layers = kept,
			transforms = support.arc_create(
				source_transforms_default(allocator),
				source_transforms_destroy,
				allocator,
			),
			global_state = nil,
			font_faces = nil,
			glyph_url = strings.clone("glyphs/{fontstack}/{range}.pbf", allocator),
			world = {},
			contents_allocator = allocator,
		},
		source_style_destroy,
		allocator,
	)
}

// A layer from its style JSON on source `s`, evaluated at zoom 0 as the
// `Render_Orchestrator` evaluates it. Takes ownership of `json_`, which must come
// from `allocator`. A new strong reference; release it with
// `erased_evaluated_layer_release`.
@(private, require_results)
layer :: proc(json_: serde_json.Value, allocator := context.allocator) -> ^Erased_Evaluated_Layer {
	json_ := json_
	defer serde_json.value_destroy(&json_, allocator)
	object, is_object := &json_.(serde_json.Object)
	fmt.assertf(is_object, "a layer's style JSON is an object")
	old, _ := serde_json.object_insert(
		object,
		strings.clone("source", allocator),
		serde_json.value_from_str("s", allocator),
	)
	serde_json.value_destroy(&old, allocator)
	error: mln_style.Convertible_Error
	defer mln_style.convertible_error_destroy(&error)
	registry_ := registry()
	defer support.arc_release(registry_)
	value := mln_style.convertible_from_t(&json_)
	style_layer, ok := mln_style.convert_layer(registry_.style, &value, &error, allocator)
	fmt.assertf(ok, "%s", error.message)
	defer mln_style.layer_destroy(&style_layer)
	layer_ := render_layer(style_layer.style, allocator)
	defer render_layer_destroy(layer_)
	parameters := mln_style.property_evaluation_parameters_make(0.0)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	render_layer_evaluate(layer_, &parameters)
	return erased_evaluated_layer_retain(render_layer_base(layer_).evaluated_properties)
}

// The render layer of the layer `style_`, of a type of the registry. The caller
// owns the box; free it with `render_layer_destroy`.
@(private, require_results)
render_layer :: proc(style_: ^mln_style.Erased_Layer_Style, allocator := context.allocator) -> ^Render_Layer {
	registry_ := registry()
	defer support.arc_release(registry_)
	layer_type := registry_layer_type(registry_, mln_style.erased_layer_style_type_name(style_))
	fmt.assertf(layer_type != nil, "a layer type of the registry")
	defer erased_layer_type_release(layer_type)
	layer_ := erased_layer_type_create_render_layer(layer_type, style_, allocator)
	fmt.assertf(layer_ != nil, "a layer of its type")
	return layer_
}

// The render source of `source`, through the tests' registry. Free it with
// `render_source_destroy`.
@(private, require_results)
create_render_source :: proc(
	source: ^mln_style.Source,
	store: ^Tile_Store,
	allocator := context.allocator,
) -> Render_Source {
	registry_ := registry()
	defer support.arc_release(registry_)
	render_source, ok := create(registry_, source, store, allocator)
	fmt.assertf(ok, "a source type of the tests")
	return render_source
}

// `source` with the description that its type knows without a fetch, such
// as the tileset or the GeoJSON a style lists, as the map's loader gives it
// on a Mercator map. Takes ownership of `source`; free the result with
// `mln_style.source_destroy`.
@(private, require_results)
ready :: proc(source: mln_style.Source, allocator := context.allocator) -> mln_style.Source {
	source := source
	registry_ := registry()
	defer support.arc_release(registry_)
	info := mln_style.source_info(&source)
	source_type := registry_source_type(registry_, info.name)
	fmt.assertf(source_type != nil, "a source type of the tests")
	plan := erased_source_type_plan_load(source_type, &source, allocator)
	switch load in plan {
	case mln_style.Erased_Description:
		defer mln_style.source_destroy(&source)
		return mln_style.source_with_description(&source, load, allocator)
	case Source_Loading_Load_Describe:
		defer mln_style.source_destroy(&source)
		Answer :: Described(mln_style.Erased_Description)
		// The answer's error crosses with it, a clone from the process allocator.
		sender, receiver := support.channel_make(Answer, proc(item: ^Answer) {
				if description, ok := item.value.?; ok {
					support.arc_release(description)
				}
				mln_style.error_destroy(&item.err, support.process_allocator())
			}, support.process_allocator())
		defer support.receiver_destroy(&receiver)
		world: mln_style.World_Mapping
		job := erased_source_type_describe_job(source_type, &source, &world, nil, allocator)
		support.task_run(&job, support.task_make(sender, proc(c_: ^support.Sender(Answer), described: Answer) {
					support.sender_send(
						c_^,
						Answer{described.value, mln_style.error_clone(described.err, support.process_allocator())},
					)
				}, proc(c_: ^support.Sender(Answer)) {support.sender_destroy(c_)}, allocator))
		described, ok := support.receiver_recv(receiver)
		fmt.assertf(ok, "an answer")
		if described.err != nil {
			fmt.panicf("a description: %s", described.err.message)
		}
		return mln_style.source_with_description(&source, described.value.? or_else nil, allocator)
	case Source_Loading_Load_Done, Fetch:
	}
	source_loading_load_destroy(&plan, proc(description: ^mln_style.Erased_Description) {
			support.arc_release(description^)
			description^ = nil
		}, allocator)
	return source
}

// Runs `f` with a `Fake_Gpu` and a context over it,
// which it then tears down, checking that the teardown destroyed everything
// that wasn't destroyed before. `f` is called once, with `t` handed on, as
// nearly every caller needs nothing else.
@(private)
with_context :: proc {
	with_context_plain,
	with_context_data,
}

@(private)
with_context_plain :: proc(t: ^testing.T, f: proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context)) {
	with_context_data(
		t,
		proc(
			t: ^testing.T,
			gpu: ^mln_gfx.Gpu,
			context_: ^Draw_Context,
			f: proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context),
		) {f(t, gpu, context_)},
		f,
	)
}

@(private)
with_context_data :: proc(
	t: ^testing.T,
	f: proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context, data: $D),
	data: D,
) {
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer draw_context_destroy(&context_)
	f(t, &gpu.gpu, &context_, data)
	draw_context_tear_down(&context_, &gpu.gpu)
	testing.expectf(t, fake_gpu_live(&gpu) == 0, "the context's teardown left resources live: %d", fake_gpu_live(&gpu))
}
