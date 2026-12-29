#+test
#+private file
package mln_ffi_c

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"
@(require) import "core:thread" // feature: layer-background, layer-circle, layer-raster
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

bv :: proc(s: string) -> mln_buffer_view {
	return mln_buffer_view{data = raw_data(s), size = uint(len(s))}
}

// A registry of one source type: a builder with the built-ins or without them,
// `options` and `handler` registered with it, and the registry that it builds,
// which the caller disposes of.
registry_of :: proc(
	include_builtins: bool,
	options: mln_plugin_source_type_options,
	handler: mln_plugin_source_handler,
	loc := #caller_location,
) -> mln_registry {
	options := options
	handler := handler
	builder := mln_registry_builder(NULL)
	reg := mln_registry(NULL)
	status_ := _export_mln_registry_builder_create(include_builtins, &builder, nil)
	fmt.assertf(status_ == .OK, "mln_registry_builder_create(): %v", status_, loc = loc)
	status_ = _export_mln_registry_builder_register_source_type(builder, &options, &handler, nil)
	fmt.assertf(status_ == .OK, "mln_registry_builder_register_source_type(): %v", status_, loc = loc)
	status_ = _export_mln_registry_builder_build(builder, &reg, nil)
	fmt.assertf(status_ == .OK, "mln_registry_builder_build(): %v", status_, loc = loc)
	tests_dispose(builder)
	return reg
}

when FEATURE_LAYER_BACKGROUND && FEATURE_LAYER_CIRCLE && FEATURE_LAYER_RASTER {
	bytes_view :: proc(slice_: []u8) -> mln_buffer_view {
		return mln_buffer_view{data = raw_data(slice_), size = uint(len(slice_))}
	}

	// `request` is a live or consumed handle.
	deliver_response :: proc(request: mln_tile_request, response: mln_plugin_tile_response) -> mln_status {
		response := response
		return _export_mln_tile_request_deliver(request, &response, nil)
	}

	// Invalidates `tiles` of the source "qs": the call's status and the
	// command's.
	invalidate :: proc(
		map_: mln_map,
		tiles: mln_source_tile_selection,
	) -> (
		status_: mln_status,
		completed: mln_status,
	) {
		tiles := tiles
		invalidated := waiter_make()
		status_ = _export_mln_map_invalidate_source_tiles(map_, bv("qs"), &tiles, &invalidated.descriptor, nil)
		return status_, waiter_status(invalidated)
	}

	tile_response_geojson :: proc(json_: string, times: mln_plugin_tile_times) -> mln_plugin_tile_response {
		return mln_plugin_tile_response {
			size = size_of(mln_plugin_tile_response),
			kind = .GEOJSON,
			data = {geojson = {json = bv(json_), times = times}},
		}
	}

	tile_response_mvt :: proc(tile: []u8, times: mln_plugin_tile_times) -> mln_plugin_tile_response {
		return mln_plugin_tile_response {
			size = size_of(mln_plugin_tile_response),
			kind = .MVT,
			data = {mvt = {bytes = bytes_view(tile), times = times}},
		}
	}

	tile_response_mlt :: proc(tile: []u8, times: mln_plugin_tile_times) -> mln_plugin_tile_response {
		return mln_plugin_tile_response {
			size = size_of(mln_plugin_tile_response),
			kind = .MLT,
			data = {mlt = {bytes = bytes_view(tile), times = times}},
		}
	}

	tile_response_encoded_image :: proc(tile: []u8, times: mln_plugin_tile_times) -> mln_plugin_tile_response {
		return mln_plugin_tile_response {
			size = size_of(mln_plugin_tile_response),
			kind = .ENCODED_IMAGE,
			data = {encoded_image = {bytes = bytes_view(tile), times = times}},
		}
	}

	tile_response_empty :: proc(times: mln_plugin_tile_times) -> mln_plugin_tile_response {
		return mln_plugin_tile_response {
			size = size_of(mln_plugin_tile_response),
			kind = .EMPTY,
			data = {empty = times},
		}
	}

	TILE_RESPONSE_MISSING :: mln_plugin_tile_response {
		size = size_of(mln_plugin_tile_response),
		kind = .MISSING,
	}

	tile_response_error :: proc(message_: string, retrying: bool) -> mln_plugin_tile_response {
		return mln_plugin_tile_response {
			size = size_of(mln_plugin_tile_response),
			kind = .ERROR,
			data = {error = {message = bv(message_), retrying = retrying}},
		}
	}

	render_until_pixel :: proc(map_: mln_map, token: ^u64, size: u32, color_: [4]u8, loc := #caller_location) {
		for {
			pixel_ := read_pixel(map_)
			read, ok := pixel_.readback.?
			if pixel_.status == .OK && ok && read.width == size && read.height == size && read.color == color_ {
				return
			}
			token^ += 1
			status_ := demand(map_, {.WAIT_FOR_UPDATE}, token^)
			fmt.assertf(status_ == .OK, "mln_map_demand_frame(): %v", status_, loc = loc)
			wait_for_result(map_)
		}
	}

	// It must not move once a thread waits on it.
	Releases :: struct {
		mutex:   sync.Mutex,
		count:   int, // guarded by mutex
		changed: sync.Cond,
	}

	releases_add :: proc(self: ^Releases) {
		sync.mutex_lock(&self.mutex)
		self.count += 1
		sync.mutex_unlock(&self.mutex)
		sync.cond_broadcast(&self.changed)
	}

	releases_wait :: proc(self: ^Releases) -> int {
		sync.mutex_lock(&self.mutex)
		defer sync.mutex_unlock(&self.mutex)
		for self.count == 0 {
			sync.cond_wait(&self.changed, &self.mutex)
		}
		return self.count
	}

	create_runtime_with_registry :: proc(registry_: mln_registry, loc := #caller_location) -> mln_runtime_ {
		opts := mln_runtime_options {
			size     = size_of(mln_runtime_options),
			registry = registry_,
		}
		runtime_ := mln_runtime_(NULL)
		status_ := _export_mln_runtime_create(&opts, &runtime_, nil)
		fmt.assertf(status_ == .OK, "mln_runtime_create(): %v", status_, loc = loc)
		return runtime_
	}

	attach_offscreen :: proc(map_: mln_map, width, height: u32, loc := #caller_location) {
		target_ := offscreen_target(width, height)
		opts := tests_attach_options()
		attached := waiter_make()
		status_ := _export_mln_map_attach_target(map_, &target_, 0, &opts, &attached.descriptor, nil)
		fmt.assertf(status_ == .OK, "mln_map_attach_target(): %v", status_, loc = loc)
		status_ = waiter_status(attached)
		fmt.assertf(status_ == .OK, "the attach: %v", status_, loc = loc)
	}

	// Sets `map_`'s style to `json_`, and waits until it is.
	set_style :: proc(map_: mln_map, json_: string, loc := #caller_location) {
		styled := waiter_make()
		style := style_text(json_)
		status_ := _export_mln_map_set_style(map_, &style, &styled.descriptor, nil)
		fmt.assertf(status_ == .OK, "mln_map_set_style(): %v", status_, loc = loc)
		status_ = waiter_status(styled)
		fmt.assertf(status_ == .OK, "the style: %v", status_, loc = loc)
	}

	@(rodata)
	mvt_point_tile := [28]u8 {
		0x1a,
		0x1a,
		0x78,
		0x02,
		0x0a,
		0x06,
		'p',
		'o',
		'i',
		'n',
		't',
		's',
		0x12,
		0x0b,
		0x08,
		0x01,
		0x18,
		0x01,
		0x22,
		0x05,
		0x09,
		0x80,
		0x20,
		0x80,
		0x20,
		0x28,
		0x80,
		0x20,
	}

	Pending_Fetch :: struct {
		tile_id: mln_canonical_tile_id,
		request: mln_tile_request,
	}

	Queued_Source_State :: struct {
		mutex:    sync.Mutex,
		pending:  [dynamic]Pending_Fetch, // guarded by mutex. Owned.
		cancels:  int, // atomic
		releases: int, // atomic
	}

	queued_fetch :: proc "c" (ud: rawptr, info: ^mln_plugin_tile_fetch_info, request: mln_tile_request) {
		context = library_context()
		// `ud` is a `^Queued_Source_State`, and `info` is valid for this call.
		state := (^Queued_Source_State)(ud)
		sync.mutex_lock(&state.mutex)
		defer sync.mutex_unlock(&state.mutex)
		append(&state.pending, Pending_Fetch{info.tile_id, request})
	}

	queued_cancel :: proc "c" (ud: rawptr, _: ^mln_plugin_tile_cancel_info) {
		sync.atomic_add_explicit(&(^Queued_Source_State)(ud).cancels, 1, .Seq_Cst)
	}

	queued_release :: proc "c" (ud: rawptr) {
		sync.atomic_add_explicit(&(^Queued_Source_State)(ud).releases, 1, .Seq_Cst)
	}

	pending_is_empty :: proc(state: ^Queued_Source_State) -> bool {
		sync.mutex_lock(&state.mutex)
		defer sync.mutex_unlock(&state.mutex)
		return len(state.pending) == 0
	}

	// Dispatches `queue_handle`, a live one, until a fetch is pending, and takes
	// it.
	dispatch_until_pending :: proc(
		state: ^Queued_Source_State,
		queue_handle: mln_delivery_queue,
		loc := #caller_location,
	) -> (
		tile_id: mln_canonical_tile_id,
		request: mln_tile_request,
	) {
		for pending_is_empty(state) {
			status_ := _export_mln_delivery_queue_dispatch(queue_handle, nil)
			fmt.assertf(status_ == .OK, "mln_delivery_queue_dispatch(): %v", status_, loc = loc)
			if pending_is_empty(state) {
				thread.yield()
			}
		}
		sync.mutex_lock(&state.mutex)
		defer sync.mutex_unlock(&state.mutex)
		first := state.pending[0]
		ordered_remove(&state.pending, 0)
		return first.tile_id, first.request
	}

	expect_invalidated :: proc(
		t: ^testing.T,
		map_: mln_map,
		tiles: mln_source_tile_selection,
		loc := #caller_location,
	) {
		status_, completed := invalidate(map_, tiles)
		testing.expect_value(t, status_, mln_status.OK, loc = loc)
		testing.expect_value(t, completed, mln_status.OK, loc = loc)
	}

	@(test)
	plugin_source__tests__render_tests__plugin_source_delivery_queue_formats_and_invalidation :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, has_metal_device()) {
			return
		}
		// Leaked, in the process allocator.
		state := new(Queued_Source_State, support.process_allocator())
		state.pending = make([dynamic]Pending_Fetch, support.process_allocator())

		queue_opts := mln_delivery_queue_options {
			size = size_of(mln_delivery_queue_options),
		}
		queue_handle := mln_delivery_queue(NULL)
		testing.expect_value(t, _export_mln_delivery_queue_create(&queue_opts, &queue_handle, nil), mln_status.OK)
		reg := registry_of(
			true,
			{size = size_of(mln_plugin_source_type_options), name = bv("test.queued-source"), kind = .GEOMETRY},
			{
				size = size_of(mln_plugin_source_handler),
				fetch_tile = queued_fetch,
				cancel_tile = queued_cancel,
				user_data = state,
				release_user_data = queued_release,
				queue = queue_handle,
			},
		)

		runtime_ := create_runtime_with_registry(reg)
		map_options_ := tests_options(1.0)
		map_ := create_map(runtime_, &map_options_)
		set_style(
			map_,
			`{
                "version": 8,
                "sources": { "qs": { "type": "test.queued-source" } },
                "layers": [
                    { "id": "bg", "type": "background", "paint": { "background-color": "black" } },
                    { "id": "dots", "type": "circle", "source": "qs", "source-layer": "points", "paint": { "circle-radius": 32, "circle-color": "rgb(0, 255, 0)" } }
                ]
            }`,
		)

		attach_offscreen(map_, 32, 32)
		token := u64(1)
		testing.expect_value(t, demand(map_, {.FORCE}, token), mln_status.OK)
		testing.expect_value(t, wait_for_result(map_).disposition, mln_render_result.RENDERED)

		testing.expect(t, pending_is_empty(state), "queued fetch must wait for dispatch")
		tile_id, req1 := dispatch_until_pending(state, queue_handle)
		testing.expect_value(t, deliver_response(req1, tile_response_error("temporary", false)), mln_status.OK)
		// A consumed handle.
		testing.expect_value(t, deliver_response(req1, TILE_RESPONSE_MISSING), mln_status.INVALID_STATE)

		tile := mln_source_tile_selection {
			size = size_of(mln_source_tile_selection),
			kind = .TILE,
			data = {tile = tile_id},
		}
		expect_invalidated(t, map_, tile)

		token += 1
		testing.expect_value(t, demand(map_, {.FORCE}, token), mln_status.OK)
		wait_for_result(map_)
		_, req2 := dispatch_until_pending(state, queue_handle)
		testing.expect_value(t, deliver_response(req2, tile_response_empty({})), mln_status.OK)

		region := tile
		region.kind = .REGION
		region.data = {
			region = {
				southwest = {latitude = -10.0, longitude = -10.0},
				northeast = {latitude = 10.0, longitude = 10.0},
			},
		}
		expect_invalidated(t, map_, region)

		token += 1
		testing.expect_value(t, demand(map_, {.FORCE}, token), mln_status.OK)
		wait_for_result(map_)
		_, req3 := dispatch_until_pending(state, queue_handle)
		times := mln_plugin_tile_times {
			fields           = {.MODIFIED, .EXPIRES},
			modified_unix_ms = 1_700_000_000_000,
			expires_unix_ms  = 1_800_000_000_000,
		}
		testing.expect_value(t, deliver_response(req3, tile_response_mvt(mvt_point_tile[:], times)), mln_status.OK)

		render_until_pixel(map_, &token, 32, {0, 255, 0, 255})

		all := tile
		all.kind = .ALL
		expect_invalidated(t, map_, all)

		token += 1
		testing.expect_value(t, demand(map_, {.FORCE}, token), mln_status.OK)
		wait_for_result(map_)
		_, req4 := dispatch_until_pending(state, queue_handle)
		testing.expect_value(t, deliver_response(req4, tile_response_mlt({}, {})), mln_status.OK)

		{
			sync.mutex_lock(&state.mutex)
			defer sync.mutex_unlock(&state.mutex)
			for leftover in state.pending {
				tests_dispose(leftover.request)
			}
			clear(&state.pending)
		}
		release_map(map_)
		release(runtime_)
		tests_dispose(reg)
		for sync.atomic_load_explicit(&state.releases, .Seq_Cst) == 0 {
			testing.expect_value(t, _export_mln_delivery_queue_dispatch(queue_handle, nil), mln_status.OK)
			if sync.atomic_load_explicit(&state.releases, .Seq_Cst) == 0 {
				thread.yield()
			}
		}
		testing.expect_value(t, sync.atomic_load_explicit(&state.releases, .Seq_Cst), 1)
		testing.expect(t, sync.atomic_load_explicit(&state.cancels, .Seq_Cst) >= 1)
		tests_dispose(queue_handle)
	}

	@(rodata)
	green_png_1x1 := [70]u8 {
		137,
		80,
		78,
		71,
		13,
		10,
		26,
		10,
		0,
		0,
		0,
		13,
		73,
		72,
		68,
		82,
		0,
		0,
		0,
		1,
		0,
		0,
		0,
		1,
		8,
		6,
		0,
		0,
		0,
		31,
		21,
		196,
		137,
		0,
		0,
		0,
		13,
		73,
		68,
		65,
		84,
		120,
		156,
		99,
		96,
		248,
		207,
		240,
		31,
		0,
		4,
		1,
		1,
		255,
		113,
		235,
		71,
		229,
		0,
		0,
		0,
		0,
		73,
		69,
		78,
		68,
		174,
		66,
		96,
		130,
	}

	Raster_Source_State :: struct {
		fetches:  int, // atomic
		releases: Releases,
	}

	raster_source_fetch :: proc "c" (ud: rawptr, _: ^mln_plugin_tile_fetch_info, request: mln_tile_request) {
		context = library_context()
		sync.atomic_add_explicit(&(^Raster_Source_State)(ud).fetches, 1, .Seq_Cst)
		deliver_response(request, tile_response_encoded_image(green_png_1x1[:], {}))
	}

	raster_source_release :: proc "c" (ud: rawptr) {
		context = library_context()
		releases_add(&(^Raster_Source_State)(ud).releases)
	}

	@(test)
	plugin_source__tests__render_tests__plugin_source_raster_delivers_encoded_image :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, has_metal_device()) {
			return
		}
		// Leaked, in the process allocator.
		state := new(Raster_Source_State, support.process_allocator())

		reg := registry_of(
			true,
			{
				size = size_of(mln_plugin_source_type_options),
				fields = {.TILE_SIZE},
				name = bv("test.raster-plugin"),
				kind = .RASTER,
				tile_size = 256,
			},
			{
				size = size_of(mln_plugin_source_handler),
				fetch_tile = raster_source_fetch,
				cancel_tile = nil,
				user_data = state,
				release_user_data = raster_source_release,
				queue = NULL,
			},
		)

		runtime_ := create_runtime_with_registry(reg)
		map_options_ := tests_options(1.0)
		map_ := create_map(runtime_, &map_options_)
		set_style(
			map_,
			`{
                "version": 8,
                "sources": { "rs": { "type": "test.raster-plugin" } },
                "layers": [
                    { "id": "bg", "type": "background", "paint": { "background-color": "red" } },
                    { "id": "ras", "type": "raster", "source": "rs" }
                ]
            }`,
		)

		attach_offscreen(map_, 16, 16)
		token := u64(1)
		testing.expect_value(t, demand(map_, {.FORCE}, token), mln_status.OK)
		testing.expect_value(t, wait_for_result(map_).disposition, mln_render_result.RENDERED)

		render_until_pixel(map_, &token, 16, {0, 255, 0, 255})
		testing.expect(t, sync.atomic_load_explicit(&state.fetches, .Seq_Cst) >= 1)

		release_map(map_)
		release(runtime_)
		tests_dispose(reg)
		testing.expect_value(t, releases_wait(&state.releases), 1)
	}

	custom_json_fetch :: proc "c" (_: rawptr, info: ^mln_plugin_tile_fetch_info, request: mln_tile_request) {
		context = library_context()
		// `info` is valid for this call.
		opts := ""
		if info.options_json.data != nil && info.options_json.size > 0 {
			opts = strings.string_from_ptr((^u8)(info.options_json.data), int(info.options_json.size))
			if _, valid := support.utf8_validate(transmute([]u8)opts); !valid {
				opts = ""
			}
		}
		color_ := "green" if strings.contains(opts, `"green"`) else "blue"
		geojson := strings.concatenate(
			{
				`{"type":"FeatureCollection","features":[{"type":"Feature","geometry":{"type":"Point","coordinates":[0,0]},"properties":{"color":"`,
				color_,
				`"}}]}`,
			},
		)
		defer delete(geojson)
		deliver_response(request, tile_response_geojson(geojson, {}))
	}

	@(test)
	plugin_source__tests__render_tests__plugin_source_restyle_with_changed_custom_json_clears_tiles_and_updates_options :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		if !testkit.require_metal(t, has_metal_device()) {
			return
		}
		reg := registry_of(
			true,
			{size = size_of(mln_plugin_source_type_options), name = bv("test.custom-json-source"), kind = .GEOMETRY},
			{size = size_of(mln_plugin_source_handler), fetch_tile = custom_json_fetch},
		)

		runtime_ := create_runtime_with_registry(reg)
		map_options_ := tests_options(1.0)
		map_ := create_map(runtime_, &map_options_)
		// In temp memory.
		style_for :: proc(tag: string) -> string {
			return strings.concatenate(
				{
					`{
                        "version": 8,
                        "sources": { "s": { "type": "test.custom-json-source", "color_tag": "`,
					tag,
					`" } },
                        "layers": [
                            { "id": "bg", "type": "background", "paint": { "background-color": "black" } },
                            {
                                "id": "dots",
                                "type": "circle",
                                "source": "s",
                                "paint": {
                                    "circle-radius": 32,
                                    "circle-color": ["match", ["get", "color"], "green", "rgb(0, 255, 0)", "rgb(0, 0, 255)"]
                                }
                            }
                        ]
                    }`,
				},
				context.temp_allocator,
			)
		}

		set_style(map_, style_for("blue"))

		attach_offscreen(map_, 16, 16)
		token := u64(1)
		testing.expect_value(t, demand(map_, {.FORCE}, token), mln_status.OK)
		testing.expect_value(t, wait_for_result(map_).disposition, mln_render_result.RENDERED)
		render_until_pixel(map_, &token, 16, {0, 0, 255, 255})

		set_style(map_, style_for("green"))

		token += 1
		testing.expect_value(t, demand(map_, {.FORCE}, token), mln_status.OK)
		wait_for_result(map_)
		render_until_pixel(map_, &token, 16, {0, 255, 0, 255})

		release_map(map_)
		release(runtime_)
		tests_dispose(reg)
	}

	// What the first fetch and the first cancellation of a source said, copied into
	// the process allocator. It must not move once a thread waits on it.
	Info_State :: struct {
		mutex:     sync.Mutex,
		changed:   sync.Cond,
		request:   mln_tile_request, // guarded by mutex. Owned: never answered.
		fetched:   mln_plugin_tile_fetch_info, // guarded by mutex. Its views are owned.
		cancelled: mln_plugin_tile_cancel_info, // guarded by mutex. Its views are owned.
	}

	info_text :: proc(view_: mln_buffer_view) -> string {
		return strings.string_from_ptr((^u8)(view_.data), int(view_.size))
	}

	info_copy :: proc(view_: mln_buffer_view) -> mln_buffer_view {
		return bv(strings.clone(info_text(view_), support.process_allocator()))
	}

	info_fetch :: proc "c" (ud: rawptr, info: ^mln_plugin_tile_fetch_info, request: mln_tile_request) {
		context = library_context()
		state := (^Info_State)(ud)
		sync.guard(&state.mutex)
		if state.request != NULL {
			tests_dispose(request)
			return
		}
		state.request = request
		state.fetched = info^
		state.fetched.source_id = info_copy(info.source_id)
		state.fetched.options_json = info_copy(info.options_json)
		state.fetched.projection_name = info_copy(info.projection_name)
		sync.cond_broadcast(&state.changed)
	}

	info_cancel :: proc "c" (ud: rawptr, info: ^mln_plugin_tile_cancel_info) {
		context = library_context()
		state := (^Info_State)(ud)
		sync.guard(&state.mutex)
		if state.cancelled.size != 0 {
			return
		}
		state.cancelled = info^
		state.cancelled.source_id = info_copy(info.source_id)
		state.cancelled.options_json = info_copy(info.options_json)
		sync.cond_broadcast(&state.changed)
	}

	// A fetch and its cancellation name the source and its JSON, and the tile
	// in the source's scheme, here north-east of the null island, while the
	// fetch's bounds are the north-origin tile's.
	@(test)
	port__plugin_source__a_fetch_and_its_cancellation_describe_their_tile :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, has_metal_device()) {
			return
		}
		state := new(Info_State, support.process_allocator())
		defer {
			for text in ([?]mln_buffer_view{state.fetched.source_id, state.fetched.options_json, state.fetched.projection_name, state.cancelled.source_id, state.cancelled.options_json}) {
				delete(info_text(text), support.process_allocator())
			}
			free(state, support.process_allocator())
		}
		reg := registry_of(
			true,
			{size = size_of(mln_plugin_source_type_options), name = bv("test.info"), kind = .RASTER},
			{
				size = size_of(mln_plugin_source_handler),
				fetch_tile = info_fetch,
				cancel_tile = info_cancel,
				user_data = state,
			},
		)
		runtime_ := create_runtime_with_registry(reg)
		map_options_ := tests_options(1.0)
		map_ := create_map(runtime_, &map_options_)
		OPTIONS_JSON :: `{"scheme":"tms","type":"test.info"}`
		set_style(
			map_,
			`{"version":8,"center":[90,45],"zoom":1,"sources":{"info-source":` +
			OPTIONS_JSON +
			`},"layers":[{"id":"ras","type":"raster","source":"info-source"}]}`,
		)
		attach_offscreen(map_, 16, 16)
		testing.expect_value(t, demand(map_, {.FORCE}, 1), mln_status.OK)
		testing.expect_value(t, wait_for_result(map_).disposition, mln_render_result.RENDERED)
		{
			sync.guard(&state.mutex)
			for state.request == NULL {
				sync.cond_wait(&state.changed, &state.mutex)
			}
			testing.expect_value(t, state.cancelled.size, 0)
		}
		release_map(map_)
		{
			sync.guard(&state.mutex)
			for state.cancelled.size == 0 {
				sync.cond_wait(&state.changed, &state.mutex)
			}
		}
		release(runtime_)
		tests_dispose(reg)
		tests_dispose(state.request)

		TILE :: mln_canonical_tile_id {
			z = 1,
			x = 1,
			y = 1,
		}
		HALF_WORLD :: 20037508.342789244
		fetched := &state.fetched
		testing.expect_value(t, fetched.size, size_of(mln_plugin_tile_fetch_info))
		testing.expect_value(t, info_text(fetched.source_id), "info-source")
		testing.expect_value(t, info_text(fetched.options_json), OPTIONS_JSON)
		testing.expect_value(t, fetched.tile_id, TILE)
		testing.expect_value(t, fetched.necessity, mln_plugin_tile_necessity.REQUIRED)
		testing.expect_value(t, info_text(fetched.projection_name), "mercator")
		testkit.expect_abs_diff_eq(t, fetched.tile_bounds.min.x, 0.0, epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, fetched.tile_bounds.min.y, 0.0, epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, fetched.tile_bounds.max.x, HALF_WORLD, epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, fetched.tile_bounds.max.y, HALF_WORLD, epsilon = 1e-6)

		cancelled := &state.cancelled
		testing.expect_value(t, cancelled.size, size_of(mln_plugin_tile_cancel_info))
		testing.expect_value(t, info_text(cancelled.source_id), "info-source")
		testing.expect_value(t, info_text(cancelled.options_json), OPTIONS_JSON)
		testing.expect_value(t, cancelled.tile_id, TILE)
	}
}

dummy_source_fetch :: proc "c" (_: rawptr, _: ^mln_plugin_tile_fetch_info, request: mln_tile_request) {
	context = library_context()
	tests_dispose(request)
}

count_release_user_data :: proc "c" (ud: rawptr) {
	// `ud` points to the test's counter.
	sync.atomic_add_explicit((^int)(ud), 1, .Seq_Cst)
}

@(test)
plugin_source__tests__extract_registry_retains_source_callbacks_after_handle_disposal :: proc(t: ^testing.T) {
	testkit.begin(t)
	releases := 0 // atomic
	reg := registry_of(
		false,
		{size = size_of(mln_plugin_source_type_options), name = bv("test.extracted-source"), kind = .GEOMETRY},
		{
			size = size_of(mln_plugin_source_handler),
			fetch_tile = dummy_source_fetch,
			cancel_tile = nil,
			user_data = &releases,
			release_user_data = count_release_user_data,
			queue = NULL,
		},
	)

	extracted, live := extract_registry(u64(reg))
	if !testing.expect(t, live, "extract live registry") {
		return
	}
	tests_dispose(reg)
	testing.expect(
		t,
		sync.atomic_load_explicit(&releases, .Seq_Cst) == 0,
		"source callbacks must remain alive while Extracted_Registry is held",
	)
	arc := extracted_registry_registry(&extracted)
	defer support.arc_release(arc)
	extracted_registry_destroy(&extracted)
	testing.expect_value(t, sync.atomic_load_explicit(&releases, .Seq_Cst), 1)
}

// `mln_tile_request_deliver` ends the request whenever the export fails, here
// because a callback that forbids reentry made the call.
@(test)
port__plugin_source__a_delivery_refused_for_reentry_ends_the_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	releases := 0 // atomic
	request := plugin_source_test_request(&releases, count_release_user_data)
	response := mln_plugin_tile_response {
		size = size_of(mln_plugin_tile_response),
		kind = .MISSING,
	}
	diagnostic_ := mln_diagnostic {
		size = size_of(mln_diagnostic),
	}
	{
		forbid_reentry_enter("the callback must not call the library")
		testing.expect_value(
			t,
			_export_mln_tile_request_deliver(request, &response, &diagnostic_),
			mln_status.INVALID_STATE,
		)
		testing.expect_value(
			t,
			string(cstring(raw_data(diagnostic_.message[:]))),
			"the callback must not call the library",
		)
	}
	testing.expect_value(t, sync.atomic_load_explicit(&releases, .Seq_Cst), 1)
	testing.expect_value(
		t,
		_export_mln_tile_request_deliver(request, &response, &diagnostic_),
		mln_status.INVALID_STATE,
	)
	stale := string(cstring(raw_data(diagnostic_.message[:])))
	testing.expect(t, strings.contains(stale, "is stale"), stale)
	testing.expect_value(t, sync.atomic_load_explicit(&releases, .Seq_Cst), 1)
}

// A delivery ends its request, whether it succeeds or its response is invalid.
@(test)
port__plugin_source__every_delivery_ends_the_request_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		response: mln_plugin_tile_response,
		status:   mln_status,
		message:  string,
	}
	SIZE :: size_of(mln_plugin_tile_response)
	diagnostic_ := mln_diagnostic {
		size = size_of(mln_diagnostic),
	}
	for expected in ([?]Case{{{size = SIZE, kind = .MISSING}, .OK, ""}, {{size = SIZE, kind = .ERROR, data = {error = {message = bv("lost")}}}, .OK, ""}, {{size = SIZE, kind = .ERROR, data = {error = {message = bv("lost"), retrying = true}}}, .OK, ""}, {{size = SIZE, kind = .ERROR, data = {error = {message = {size = 1}}}}, .INVALID_ARGUMENT, "response.data.error.message is null with a nonzero size"}, {{size = SIZE, kind = .GEOJSON, data = {geojson = {json = bv("\x00")}}}, .INVALID_ARGUMENT, "response.data.geojson.json must not contain embedded NUL"}, {{size = SIZE, kind = .EMPTY, data = {empty = {fields = transmute(mln_plugin_tile_times_fields)u32(4)}}}, .INVALID_ARGUMENT, "mln_plugin_tile_times.fields has unknown bits 0x4"}, {{size = SIZE}, .INVALID_ARGUMENT, "unknown mln_plugin_tile_response_kind 0"}, {{size = 4, kind = .MISSING}, .INVALID_ARGUMENT, "mln_plugin_tile_response.size is too small"}}) {
		releases := 0 // atomic
		request := plugin_source_test_request(&releases, count_release_user_data)
		response := expected.response
		testing.expect_value(t, _export_mln_tile_request_deliver(request, &response, &diagnostic_), expected.status)
		testing.expect_value(t, string(cstring(raw_data(diagnostic_.message[:]))), expected.message)
		testing.expect_value(t, sync.atomic_load_explicit(&releases, .Seq_Cst), 1)
		testing.expect_value(
			t,
			_export_mln_tile_request_deliver(request, &response, &diagnostic_),
			mln_status.INVALID_STATE,
		)
	}
}

// A queued fetch that is discarded before it runs ends its request, and one
// that ran leaves it to the host.
@(test)
port__plugin_source__a_pending_handle_ends_its_request_unless_handed_over :: proc(t: ^testing.T) {
	testkit.begin(t)
	response := mln_plugin_tile_response {
		size = size_of(mln_plugin_tile_response),
		kind = .MISSING,
	}
	releases := 0 // atomic
	dropped := plugin_source_test_request(&releases, count_release_user_data)
	plugin_source_test_destroy_pending(dropped, false)
	testing.expect_value(t, sync.atomic_load_explicit(&releases, .Seq_Cst), 1)
	testing.expect_value(t, _export_mln_tile_request_deliver(dropped, &response, nil), mln_status.INVALID_STATE)

	handed_over := plugin_source_test_request(&releases, count_release_user_data)
	plugin_source_test_destroy_pending(handed_over, true)
	testing.expect_value(t, sync.atomic_load_explicit(&releases, .Seq_Cst), 1)
	testing.expect_value(t, _export_mln_tile_request_deliver(handed_over, &response, nil), mln_status.OK)
	testing.expect_value(t, sync.atomic_load_explicit(&releases, .Seq_Cst), 2)
}

// A registration that is refused leaves the user data to the caller. The
// builder is checked last, so none of these reach it.
@(test)
port__plugin_source__a_refused_registration_releases_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		options: mln_plugin_source_type_options,
		message: string,
	}
	SIZE :: size_of(mln_plugin_source_type_options)
	name := bv("test.refused")
	text := bv("text")
	releases := 0 // atomic
	diagnostic_ := mln_diagnostic {
		size = size_of(mln_diagnostic),
	}
	handler := mln_plugin_source_handler {
		size              = size_of(mln_plugin_source_handler),
		fetch_tile        = dummy_source_fetch,
		user_data         = &releases,
		release_user_data = count_release_user_data,
	}
	for expected in ([?]Case{{{size = SIZE, fields = transmute(mln_plugin_source_type_option_fields)u32(1 << 31), name = name}, "mln_plugin_source_type_options.fields has unknown bits 0x80000000"}, {{size = SIZE, kind = .RASTER}, "options.name must not be empty"}, {{size = SIZE, name = name}, "unknown mln_plugin_source_kind 0"}, {{size = SIZE, fields = {.MIN_ZOOM}, name = name, kind = .RASTER, min_zoom = 0.5}, "min_zoom must be an integer within [0, 32]"}, {{size = SIZE, fields = {.MIN_ZOOM, .MAX_ZOOM}, name = name, kind = .RASTER, min_zoom = 3, max_zoom = 2}, "min_zoom must be less than or equal to max_zoom"}, {{size = SIZE, fields = {.TILE_SIZE}, name = name, kind = .RASTER, tile_size = 100}, "tile_size must be a power of two within [1, 8192]"}, {{size = SIZE, fields = {.SCHEME}, name = name, kind = .RASTER, scheme = mln_style_tile_scheme(2)}, "unknown mln_style_tile_scheme 2"}, {{size = SIZE, fields = {.ATTRIBUTION}, name = name, kind = .RASTER_DEM, attribution = text, kind_options = {raster_dem = {fields = {.ENCODING}, encoding = mln_style_raster_dem_encoding(2)}}}, "unknown mln_style_raster_dem_encoding 2"}, {{size = SIZE, fields = {.ATTRIBUTION}, name = name, kind = .GEOMETRY, attribution = text, kind_options = {geometry = {fields = {.TOLERANCE}, tolerance = -1}}}, "tolerance must be finite and non-negative"}, {{size = SIZE, name = name, kind = .GEOMETRY, kind_options = {geometry = {fields = {.BUFFER}, buffer = 5000}}}, "buffer must be at most 4095 for a tile_size of 512"}}) {
		options := expected.options
		testing.expect_value(
			t,
			_export_mln_registry_builder_register_source_type(NULL, &options, &handler, &diagnostic_),
			mln_status.INVALID_ARGUMENT,
		)
		testing.expect_value(t, string(cstring(raw_data(diagnostic_.message[:]))), expected.message)
	}
	options := mln_plugin_source_type_options {
		size        = SIZE,
		fields      = {.ATTRIBUTION},
		name        = name,
		kind        = .GEOMETRY,
		attribution = text,
	}
	handler.fetch_tile = nil
	testing.expect_value(
		t,
		_export_mln_registry_builder_register_source_type(NULL, &options, &handler, &diagnostic_),
		mln_status.INVALID_ARGUMENT,
	)
	testing.expect_value(
		t,
		string(cstring(raw_data(diagnostic_.message[:]))),
		"plugin source handler requires a fetch_tile callback",
	)
	testing.expect_value(t, sync.atomic_load_explicit(&releases, .Seq_Cst), 0)
}

// The options of a source type become the defaults of its sources, and what
// `fields` leaves out keeps its default, whatever the member holds.
@(test)
port__plugin_source__options_become_the_defaults_of_their_sources :: proc(t: ^testing.T) {
	testkit.begin(t)
	SIZE :: size_of(mln_plugin_source_type_options)
	ALL :: KNOWN_PLUGIN_SOURCE_TYPE_OPTION_FIELDS
	options := mln_plugin_source_type_options {
		size = SIZE,
		fields = ALL,
		name = bv("test.options"),
		kind = .GEOMETRY,
		kind_options = {
			geometry = {
				fields = KNOWN_PLUGIN_GEOMETRY_SOURCE_OPTION_FIELDS,
				buffer = 7,
				tolerance = 1.5,
				clip = true,
				wrap = false,
			},
		},
		min_zoom = 3,
		max_zoom = 14,
		tile_size = 256,
		scheme = .TMS,
		bounds = {southwest = {latitude = -10.0, longitude = -20.0}, northeast = {latitude = 30.0, longitude = 40.0}},
		attribution = bv("text"),
		fetches_optional = true,
	}
	name, kind, defaults, err := validate_options(&options)
	if !testing.expect(t, err == nil, err.message if err != nil else "") {
		return
	}
	defer delete(name)
	defer mln_builtins.custom_options_destroy(&defaults)
	testing.expect_value(t, name, "test.options")
	testing.expect_value(t, kind, mln_style.Source_Kind.Geometry)
	testing.expect_value(t, defaults.grid.zoom_range, mln_style.Range(u8){3, 14})
	testing.expect_value(t, defaults.grid.tile_size, 256)
	testing.expect_value(t, defaults.grid.scheme, mln_style.Scheme.Tms)
	bounds, bounded := defaults.grid.bounds.?
	testing.expect(t, bounded)
	testing.expect_value(t, bounds.sw.lat, -10.0)
	testing.expect_value(t, bounds.sw.lon, -20.0)
	testing.expect_value(t, bounds.ne.lat, 30.0)
	testing.expect_value(t, bounds.ne.lon, 40.0)
	testing.expect_value(t, defaults.grid.attribution.? or_else "", "text")
	testing.expect(t, defaults.grid.fetches_optional)
	testing.expect_value(
		t,
		defaults.geometry,
		mln_builtins.Geometry_Options{tolerance = 1.5, buffer = 7, clip = true, wrap = false},
	)

	options.fields = {.ATTRIBUTION}
	options.attribution = {}
	options.min_zoom = 0.5
	options.max_zoom = -1
	options.tile_size = 100
	options.scheme = mln_style_tile_scheme(9)
	options.kind_options.geometry.fields = {.WRAP}
	options.kind_options.geometry.tolerance = -1
	options.kind_options.geometry.wrap = true
	plain_name, plain_kind, plain, plain_err := validate_options(&options)
	if !testing.expect(t, plain_err == nil, plain_err.message if plain_err != nil else "") {
		return
	}
	defer delete(plain_name)
	defer mln_builtins.custom_options_destroy(&plain)
	testing.expect_value(t, plain_kind, mln_style.Source_Kind.Geometry)
	testing.expect_value(t, plain.grid.zoom_range, mln_style.Range(u8){0, 22})
	testing.expect_value(t, plain.grid.tile_size, 512)
	testing.expect_value(t, plain.grid.scheme, mln_style.Scheme.Xyz)
	testing.expect(t, plain.grid.bounds == nil)
	testing.expect(t, plain.grid.attribution == nil, "an empty attribution is none")
	testing.expect(t, !plain.grid.fetches_optional)
	testing.expect_value(
		t,
		plain.geometry,
		mln_builtins.Geometry_Options{tolerance = 0.375, buffer = 128, clip = false, wrap = true},
	)

	for terrarium in ([2]bool{false, true}) {
		dem := mln_plugin_source_type_options {
			size = SIZE,
			name = bv("test.dem"),
			kind = .RASTER_DEM,
			kind_options = {raster_dem = {fields = {.ENCODING}, encoding = .TERRARIUM if terrarium else .MAPBOX}},
		}
		dem_name, dem_kind, dem_defaults, dem_err := validate_options(&dem)
		if !testing.expect(t, dem_err == nil, dem_err.message if dem_err != nil else "") {
			return
		}
		defer delete(dem_name)
		defer mln_builtins.custom_options_destroy(&dem_defaults)
		testing.expect_value(t, dem_kind, mln_style.Source_Kind.Raster_Dem)
		_, is_terrarium := dem_defaults.grid.dem_encoding.(mln_style.Raster_Encoding_Terrarium)
		_, is_mapbox := dem_defaults.grid.dem_encoding.(mln_style.Raster_Encoding_Mapbox)
		testing.expect_value(t, is_terrarium, terrarium)
		testing.expect_value(t, is_mapbox, !terrarium)
	}
}

// A tile's times are whole seconds, toward zero, and one that its field doesn't
// set is none.
@(test)
port__plugin_source__tile_times_are_read_in_seconds :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		fields:            mln_plugin_tile_times_fields,
		modified, expires: Maybe(mln_engine.Timestamp),
	}
	for expected in ([?]Case{{{}, nil, nil}, {{.MODIFIED}, mln_engine.Timestamp(-1), nil}, {{.EXPIRES}, nil, mln_engine.Timestamp(1_800_000_000)}, {{.MODIFIED, .EXPIRES}, mln_engine.Timestamp(-1), mln_engine.Timestamp(1_800_000_000)}}) {
		times, err := read_tile_times(
			{fields = expected.fields, modified_unix_ms = -1_999, expires_unix_ms = 1_800_000_000_999},
		)
		testing.expect(t, err == nil)
		testing.expect_value(t, times.modified, expected.modified)
		testing.expect_value(t, times.expires, expected.expires)
		testing.expect(t, times.usable_until == nil)
	}
}
