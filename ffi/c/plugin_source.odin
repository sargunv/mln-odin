package mln_ffi_c

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"

// C registration, callback delivery and owned tile request handles.

@(private = "file")
to_plugin_source_kind :: proc(kind: mln_plugin_source_kind) -> (value: mln_style.Source_Kind, err: Error) {
	#partial switch kind {
	case .GEOMETRY:
		return .Geometry, nil
	case .RASTER:
		return .Raster, nil
	case .RASTER_DEM:
		return .Raster_Dem, nil
	}
	return {}, error_invalid_argumentf("unknown mln_plugin_source_kind %d", u32(kind))
}

// Never nil in a `Source_Callbacks`.
@(private = "file")
Fetch_Tile_Callback :: mln_plugin_source_fetch_tile_callback

@(private = "file")
Cancel_Tile_Callback :: mln_plugin_source_cancel_tile_callback

// Always behind a reference, which the registry keeps alive and the source
// type's factory holds weakly. Crosses threads.
@(private = "file")
Source_Callbacks :: struct {
	using arc:    support.Arc,
	defaults:     mln_builtins.Custom_Options, // Owned: from the block's allocator.
	registration: Registration, // Owned.
	fetch_tile:   Fetch_Tile_Callback,
	cancel_tile:  Cancel_Tile_Callback, // nil: none
}

// `defaults`' memory is from `allocator`.
@(private = "file")
source_callbacks_destroy :: proc(self: ^Source_Callbacks, allocator: runtime.Allocator) {
	mln_builtins.custom_options_destroy(&self.defaults, allocator)
	registration_destroy(&self.registration)
}

@(private = "file", require_results)
to_c_tile_id :: proc(tile: mln_style.Canonical_Tile_ID) -> mln_canonical_tile_id {
	return {z = u32(tile.z), x = tile.x, y = tile.y}
}

@(private = "file", require_results)
necessity_to_c :: proc(necessity: mln_engine.Tile_Necessity) -> mln_plugin_tile_necessity {
	return .OPTIONAL if necessity == .Optional else .REQUIRED
}

// Always behind a reference, which its requests, queued calls and provider
// share. Crosses threads.
@(private = "file")
Source :: struct {
	using arc: support.Arc,
	callbacks: ^Source_Callbacks, // Strong.
	id:        Lent_Text, // Owned.
	json:      Lent_Text, // Owned.
	kind:      mln_style.Source_Kind,
	options:   mln_builtins.Custom_Options, // Owned: from the block's allocator.
}

// `options`' memory is from `allocator`.
@(private = "file")
source_destroy :: proc(self: ^Source, allocator: runtime.Allocator) {
	support.arc_release(self.callbacks)
	lent_text_destroy(&self.id)
	lent_text_destroy(&self.json)
	mln_builtins.custom_options_destroy(&self.options, allocator)
}

// Always behind a reference. Crosses threads.
@(private = "file")
Request :: struct {
	using arc: support.Arc,
	source:    ^Source, // Strong.
	tile:      mln_engine.Tile_Request, // Owned.
}

// Destroying the tile's request fails it unless it was answered.
@(private = "file")
request_destroy :: proc(self: ^Request) {
	support.arc_release(self.source)
	mln_engine.tile_request_destroy(&self.tile)
}

@(private = "file")
tile_requests := Handle_Table(Request) {
	kind = .Tile_Request,
}

@(private, require_results)
dispose_request :: proc(request: mln_tile_request) -> Error {
	object := handle_table_retire(&tile_requests, u64(request)) or_return
	support.arc_release(object)
	return nil
}

// Carries an `mln_tile_request` handle across a delivery queue. Destroying it
// before the queued callback ran, as when the queue is released, disposes of
// the handle, so that the tile fails.
@(private = "file")
Pending_Tile_Handle :: distinct mln_tile_request // Owned. `NULL`: handed over.

// The handle, which the host owns from here on. Leaves the zero value, whose
// destroy releases nothing.
@(private = "file", require_results)
pending_tile_handle_hand_over :: proc(self: ^Pending_Tile_Handle) -> mln_tile_request {
	handle := mln_tile_request(self^)
	self^ = {}
	return handle
}

// Disposes of the request unless the host has it.
@(private = "file")
pending_tile_handle_destroy :: proc(self: ^Pending_Tile_Handle) {
	if self^ == NULL {
		return
	}
	_ = dispose_request(pending_tile_handle_hand_over(self))
}

@(private)
read_tile_times :: proc(times: mln_plugin_tile_times) -> (value: mln_engine.Tile_Times, err: Error) {
	fields := check_fields(times.fields, KNOWN_PLUGIN_TILE_TIMES_FIELDS, "mln_plugin_tile_times.fields") or_return
	if .MODIFIED in fields {
		value.modified = mln_engine.Timestamp(times.modified_unix_ms / 1000)
	}
	if .EXPIRES in fields {
		value.expires = mln_engine.Timestamp(times.expires_unix_ms / 1000)
	}
	return value, nil
}

// Takes ownership of `tile`.
@(private = "file")
source_fetch :: proc(self: ^Source, tile: mln_engine.Tile_Request) {
	// Shared with the release callback: whether the host may learn that the
	// tile went, or whether it already went.
	Delivered :: struct {
		using arc: support.Arc,
		value:     bool, // atomic
	}
	Release_Captures :: struct {
		delivered: ^Delivered, // Strong.
		cancel:    ^Source, // Strong.
		id:        mln_style.Canonical_Tile_ID,
	}
	Fetch_Captures :: struct {
		pending_handle:  Pending_Tile_Handle, // Owned.
		source:          ^Source, // Strong.
		tile_id:         mln_canonical_tile_id,
		necessity:       mln_plugin_tile_necessity,
		projection_name: Lent_Text, // Owned.
		tile_bounds:     mln_crs_bounds,
		fetch_fn:        Fetch_Tile_Callback,
	}
	tile := tile
	// A no-op once the tile has moved into its `Request`.
	defer mln_engine.tile_request_destroy(&tile)
	if mln_engine.tile_request_is_cancelled(&tile) {
		return
	}
	// The process's own, or one that any thread may free to, as the source is.
	allocator := self.arc.allocator
	id := tile.id
	tile_id := tile.canonical
	projection_name := lent_text_make(mln_style.world_mapping_name(&tile.world), allocator)
	// A no-op once the text has moved into the call.
	defer lent_text_destroy(&projection_name)
	tile_matrix_set := mln_style.world_mapping_tile_matrix_set(&tile.world)
	tile_bounds := mln_style.tile_matrix_set_tile_bounds(&tile_matrix_set, tile_id.z, tile_id.x, tile_id.y)
	c_tile_id := to_c_tile_id(id)
	c_necessity := necessity_to_c(tile.necessity)
	cancel_arm: ^Delivered // Strong. nil: the host hears of no cancellation.
	defer support.arc_release(cancel_arm)
	if self.callbacks.cancel_tile != nil {
		cancel_arm = support.arc_create(Delivered{}, allocator)
		mln_engine.tile_request_on_release(
			&tile,
			support.job_make(
				Release_Captures{support.arc_clone(cancel_arm), support.arc_clone(self), id},
				proc(captured: ^Release_Captures) {
					if sync.atomic_exchange_explicit(&captured.delivered.value, true, .Acq_Rel) {
						source_dispatch_cancel(captured.cancel, captured.id)
					}
				},
				proc(captured: ^Release_Captures) {
					support.arc_release(captured.delivered)
					support.arc_release(captured.cancel)
				},
				allocator,
			),
		)
		// If the release callback ran immediately, the tile was invalidated
		// before registration; suppress `fetch_tile` instead of cancelling
		// before it.
		if sync.atomic_load_explicit(&cancel_arm.value, .Acquire) {
			return
		}
	}
	request := support.arc_create(Request{source = support.arc_clone(self), tile = tile}, request_destroy, allocator)
	tile = {}
	handle, insert_err := handle_table_insert(&tile_requests, request)
	if insert_err != nil {
		return
	}
	captures := Fetch_Captures {
		pending_handle = Pending_Tile_Handle(handle),
		source = support.arc_clone(self),
		tile_id = c_tile_id,
		necessity = c_necessity,
		projection_name = projection_name,
		tile_bounds = {
			min = {x = tile_bounds.min.x, y = tile_bounds.min.y},
			max = {x = tile_bounds.max.x, y = tile_bounds.max.y},
		},
		fetch_fn = self.callbacks.fetch_tile,
	}
	projection_name = {}
	delivered := registration_deliver(
		&self.callbacks.registration,
		support.task_make(
			captures,
			proc(captured: ^Fetch_Captures, user_data: User_Data) {
				request := pending_tile_handle_hand_over(&captured.pending_handle)
				info := mln_plugin_tile_fetch_info {
					size            = size_of(mln_plugin_tile_fetch_info),
					source_id       = lent_text_view(&captured.source.id),
					options_json    = lent_text_view(&captured.source.json),
					tile_id         = captured.tile_id,
					necessity       = captured.necessity,
					projection_name = lent_text_view(&captured.projection_name),
					tile_bounds     = captured.tile_bounds,
				}
				// `info` and its borrowed views live across the call, and
				// ownership of `request` transfers to the callback.
				captured.fetch_fn(rawptr(user_data), &info, request)
			},
			proc(captured: ^Fetch_Captures) {
				pending_tile_handle_destroy(&captured.pending_handle)
				support.arc_release(captured.source)
				lent_text_destroy(&captured.projection_name)
			},
			allocator,
		),
	)
	if delivered && cancel_arm != nil && sync.atomic_exchange_explicit(&cancel_arm.value, true, .Acq_Rel) {
		source_dispatch_cancel(self, id)
	}
}

@(private = "file")
source_dispatch_cancel :: proc(self: ^Source, tile_id: mln_style.Canonical_Tile_ID) {
	Captures :: struct {
		source:    ^Source, // Strong.
		tile_id:   mln_canonical_tile_id,
		cancel_fn: Cancel_Tile_Callback,
	}
	cancel_fn := self.callbacks.cancel_tile
	if cancel_fn == nil {
		return
	}
	captures := Captures{support.arc_clone(self), to_c_tile_id(tile_id), cancel_fn}
	registration_deliver(
		&self.callbacks.registration,
		support.task_make(
			captures,
			proc(captured: ^Captures, user_data: User_Data) {
				info := mln_plugin_tile_cancel_info {
					size         = size_of(mln_plugin_tile_cancel_info),
					source_id    = lent_text_view(&captured.source.id),
					options_json = lent_text_view(&captured.source.json),
					tile_id      = captured.tile_id,
				}
				// `info` and its borrowed views live across the call.
				captured.cancel_fn(rawptr(user_data), &info)
			},
			proc(captured: ^Captures) {
				support.arc_release(captured.source)
			},
			self.arc.allocator,
		),
	)
}

// `options` points to a readable sized `mln_plugin_source_type_options`.
//
// Returns memory from `allocator`: free `name` with `delete`, and `defaults` with
// `mln_builtins.custom_options_destroy`.
@(private)
validate_options :: proc(
	options: ^mln_plugin_source_type_options,
	allocator := context.allocator,
) -> (
	name: string,
	kind: mln_style.Source_Kind,
	defaults: mln_builtins.Custom_Options,
	err: Error,
) {
	raw := read_sized(options) or_return
	fields := check_fields(
		raw.fields,
		KNOWN_PLUGIN_SOURCE_TYPE_OPTION_FIELDS,
		"mln_plugin_source_type_options.fields",
	) or_return
	// Borrowed until every check has passed, as `attribution` is.
	name_ := buffer_text(raw.name, "options.name") or_return
	if name_ == "" {
		return "", .None, {}, error_invalid_argument("options.name must not be empty")
	}
	layer_kind := to_plugin_source_kind(raw.kind) or_return

	grid := mln_engine.TILE_SOURCE_OPTIONS_DEFAULT
	if .MIN_ZOOM in fields {
		level, zoom_err := mln_builtins.zoom(raw.min_zoom, "min_zoom")
		error_from_error(zoom_err) or_return
		grid.zoom_range.min = level
	}
	if .MAX_ZOOM in fields {
		level, zoom_err := mln_builtins.zoom(raw.max_zoom, "max_zoom")
		error_from_error(zoom_err) or_return
		grid.zoom_range.max = level
	}
	if .TILE_SIZE in fields {
		tile_size, size_err := mln_engine.tile_source_options_tile_size(raw.tile_size)
		error_from_error(size_err) or_return
		grid.tile_size = tile_size
	}

	grid.scheme = .Xyz
	if .SCHEME in fields {
		#partial switch raw.scheme {
		case .XYZ:
			grid.scheme = .Xyz
		case .TMS:
			grid.scheme = .Tms
		case:
			return "", .None, {}, error_invalid_argumentf("unknown mln_style_tile_scheme %d", u32(raw.scheme))
		}
	}

	if .BOUNDS in fields {
		grid.bounds = style_bounds(raw.bounds) or_return
	}

	if .ATTRIBUTION in fields {
		if text := buffer_text(raw.attribution, "options.attribution") or_return; text != "" {
			grid.attribution = text
		}
	}

	grid.fetches_optional = .FETCHES_OPTIONAL in fields && raw.fetches_optional

	grid.dem_encoding = mln_style.Raster_Encoding_Mapbox{}
	geometry := mln_builtins.GEOMETRY_OPTIONS_DEFAULT
	switch layer_kind {
	case .Geometry:
		// `raw.kind` is `MLN_PLUGIN_SOURCE_KIND_GEOMETRY`.
		geo := raw.kind_options.geometry
		geo_fields := check_fields(
			geo.fields,
			KNOWN_PLUGIN_GEOMETRY_SOURCE_OPTION_FIELDS,
			"mln_plugin_geometry_source_options.fields",
		) or_return
		if .BUFFER in geo_fields {
			geometry.buffer = geo.buffer
		}
		if .TOLERANCE in geo_fields {
			geometry.tolerance = geo.tolerance
		}
		if .CLIP in geo_fields {
			geometry.clip = geo.clip
		}
		if .WRAP in geo_fields {
			geometry.wrap = geo.wrap
		}
	case .Raster_Dem:
		// `raw.kind` is `MLN_PLUGIN_SOURCE_KIND_RASTER_DEM`.
		dem := raw.kind_options.raster_dem
		dem_fields := check_fields(
			dem.fields,
			KNOWN_PLUGIN_RASTER_DEM_SOURCE_OPTION_FIELDS,
			"mln_plugin_raster_dem_source_options.fields",
		) or_return
		if .ENCODING in dem_fields {
			#partial switch dem.encoding {
			case .MAPBOX:
				grid.dem_encoding = mln_style.Raster_Encoding_Mapbox{}
			case .TERRARIUM:
				grid.dem_encoding = mln_style.Raster_Encoding_Terrarium{}
			case:
				return "", .None, {}, error_invalid_argumentf("unknown mln_style_raster_dem_encoding %d", u32(dem.encoding))
			}
		}
	case .Raster, .None, .Any:
	}

	checked := mln_builtins.Custom_Options {
		grid     = grid,
		geometry = geometry,
	}
	error_from_error(mln_builtins.custom_options_validate(&checked, layer_kind)) or_return
	return strings.clone(name_, allocator), layer_kind, mln_builtins.custom_options_clone(&checked, allocator), nil
}

// `handler` points to a readable sized `mln_plugin_source_handler`.
//
// Takes ownership of `defaults`, whose memory is from `allocator`, on every path.
// Free the callbacks with `source_callbacks_destroy`.
@(private = "file")
validate_handler :: proc(
	handler: ^mln_plugin_source_handler,
	defaults: mln_builtins.Custom_Options,
	allocator := context.allocator,
) -> (
	callbacks: Source_Callbacks,
	err: Error,
) {
	defaults := defaults
	// A no-op once the defaults have moved into the callbacks.
	defer mln_builtins.custom_options_destroy(&defaults, allocator)
	raw := read_sized(handler) or_return
	if raw.fetch_tile == nil {
		return {}, error_invalid_argument("plugin source handler requires a fetch_tile callback")
	}
	fetch_tile, registration := registration_make(
		"plugin source handler",
		raw.fetch_tile,
		raw.user_data,
		raw.release_user_data,
		raw.queue,
		allocator,
	) or_return
	callbacks = Source_Callbacks {
		defaults     = defaults,
		registration = registration,
		fetch_tile   = fetch_tile,
		cancel_tile  = raw.cancel_tile,
	}
	defaults = {}
	return callbacks, nil
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_registry_builder_register_source_type :: proc(
	builder: mln_registry_builder,
	options: ^mln_plugin_source_type_options,
	handler: ^mln_plugin_source_handler,
) -> Error {
	// What the source type's factory captures. Crosses threads.
	Factory :: struct {
		callbacks: support.Weak(Source_Callbacks), // Weak.
		kind:      mln_style.Source_Kind,
	}
	create :: proc(
		env: rawptr,
		id: string,
		json_: string,
		allocator: runtime.Allocator,
	) -> (
		options: mln_engine.Tile_Source_Options,
		provider: support.Closure(proc(env: rawptr, request: mln_engine.Tile_Request)),
		err: Maybe(string),
	) {
		captured := (^Factory)(env)
		callbacks := support.weak_upgrade(captured.callbacks)
		if callbacks == nil {
			return {}, {}, "the source registration expired"
		}
		resolved, resolve_err := mln_builtins.custom_options_resolve(
			&callbacks.defaults,
			captured.kind,
			json_,
			allocator,
		)
		if resolve_err != nil {
			support.arc_release(callbacks)
			return {}, {}, resolve_err
		}
		grid := mln_engine.tile_source_options_clone(&resolved.grid, allocator)
		source := support.arc_create(
			Source {
				callbacks = callbacks,
				id = lent_text_make(id, allocator),
				json = lent_text_make(json_, allocator),
				kind = captured.kind,
				options = resolved,
			},
			source_destroy,
			allocator,
		)
		provider = support.closure_create(source, proc(env: rawptr, request: mln_engine.Tile_Request) {
				source_fetch((^^Source)(env)^, request)
			}, proc(self: ^^Source) {
				support.arc_release(self^)
			}, allocator)
		return grid, provider, nil
	}

	// Validate completely before acquiring the builder or leaking anything.
	name, kind, defaults := validate_options(options) or_return
	defer delete(name)
	callbacks := support.arc_create(validate_handler(handler, defaults) or_return, source_callbacks_destroy)
	// A no-op once the builder keeps the callbacks.
	defer support.arc_release(callbacks)
	state, builder_ := builder_lock(builder) or_return
	defer builder_unlock(state)
	type, register_err := mln_engine.tile_source_type_register_json(
		builder_,
		name,
		kind,
		support.closure_create(Factory{support.arc_downgrade(callbacks), kind}, create, proc(self: ^Factory) {
				support.weak_release(&self.callbacks)
			}, builder_.allocator),
	)
	error_from_error(register_err) or_return
	mln_engine.tile_source_type_destroy(&type)
	// Accept ownership of `user_data` only once registration has succeeded.
	registration_accept(&callbacks.registration)
	allocator := callbacks.arc.allocator
	append(
		&state.keep_alive,
		support.arc_erased_create(support.erased_make(callbacks, proc(value: ^^Source_Callbacks) {
					support.arc_release(value^)
				}, allocator), allocator),
	)
	callbacks = nil
	return nil
}

// Async tile request answers (`consumes=always`)

// A failure ends `request` too.
//
// Each pointer is null or valid for the header's use of it.
@(private)
mln_tile_request_deliver :: proc(request: mln_tile_request, response: ^mln_plugin_tile_response) -> (err: Error) {
	// When the export boundary rejects the call before this runs, the shim ends
	// the request.
	defer if err != nil {
		_ = dispose_request(request)
	}
	// Removing the sole reference consumes the request even on invalid input.
	object := handle_table_remove(&tile_requests, u64(request)) or_return
	answered, sole := support.arc_try_take(object)
	if !sole {
		support.arc_release(object)
		return error_invalid_state("tile request is in use")
	}
	source := answered.source
	defer support.arc_release(source)
	tile := answered.tile
	// Fails the tile on an error; a no-op once the tile has moved into its
	// answer.
	defer mln_engine.tile_request_destroy(&tile)
	raw := read_sized(response) or_return
	// The caller initializes the union member named by the kind and lends its
	// buffers for the duration of this call.
	data: mln_builtins.Response
	times: mln_plugin_tile_times
	#partial switch raw.kind {
	case .GEOJSON:
		payload := raw.data.geojson
		data = buffer_text(payload.json, "response.data.geojson.json") or_return
		times = payload.times
	case .MVT:
		payload := raw.data.mvt
		data = mln_builtins.Response_Mvt(bytes_(payload.bytes, "response.data.mvt.bytes") or_return)
		times = payload.times
	case .MLT:
		payload := raw.data.mlt
		data = mln_builtins.Response_Mlt(bytes_(payload.bytes, "response.data.mlt.bytes") or_return)
		times = payload.times
	case .ENCODED_IMAGE:
		payload := raw.data.encoded_image
		data = mln_builtins.Response_Image(bytes_(payload.bytes, "response.data.encoded_image.bytes") or_return)
		times = payload.times
	case .EMPTY:
		data = mln_builtins.Response_Empty{}
		times = raw.data.empty
	case .MISSING:
		tile_ := tile
		tile = {}
		mln_engine.tile_request_respond(tile_, mln_engine.Tile_Reply_Missing{})
		return nil
	case .ERROR:
		payload := raw.data.error
		error := mln_style.error_failed(buffer_text(payload.message, "response.data.error.message") or_return)
		tile_ := tile
		tile = {}
		if payload.retrying {
			mln_engine.tile_request_fail_retrying(tile_, error)
		} else {
			mln_engine.tile_request_respond(tile_, {}, error)
		}
		return nil
	case:
		return error_invalid_argumentf("unknown mln_plugin_tile_response_kind %d", u32(raw.kind))
	}
	tile_times := read_tile_times(times) or_return
	tile_ := tile
	tile = {}
	return error_from_error(mln_builtins.deliver(tile_, source.kind, &source.options, data, tile_times))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_invalidate_source_tiles :: proc(
	map_: mln_map,
	source_id: mln_buffer_view,
	tiles: ^mln_source_tile_selection,
	completion: ^mln_completion,
) -> Error {
	id := required_text(source_id, "source_id", context.temp_allocator) or_return
	raw := read_sized(tiles) or_return
	// Each case reads the member that the kind names, which the caller's contract
	// initializes.
	selection: mln_engine.Tile_Selection
	selection_err: Error
	#partial switch raw.kind {
	case .ALL:
		selection = mln_engine.Tile_Selection_All{}
	case .TILE:
		selection, selection_err = canonical_tile_id(raw.data.tile, "tile_id")
	case .REGION:
		selection, selection_err = style_bounds(raw.data.region)
	case:
		return error_invalid_argumentf("source tile selection kind %d is invalid", u32(raw.kind))
	}
	if selection_err != nil {
		return fail_in_order(map_, completion, selection_err)
	}
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_invalidate_source_tiles(&object.map_, id, selection, reply))
}

when ODIN_TEST {
	// What plugin_source_test.odin needs of this file's private names.

	// A request that no map waits for, of a source whose accepted registration calls
	// `release` with `user_data`, at once, when its last reference goes: the
	// request's.
	@(private, require_results)
	plugin_source_test_request :: proc(user_data: rawptr, release: mln_user_data_release) -> mln_tile_request {
		context.allocator = support.process_allocator()
		callbacks := support.arc_create(
			Source_Callbacks {
				defaults = mln_builtins.CUSTOM_OPTIONS_DEFAULT,
				registration = Callback_Data{user_data = User_Data(user_data), release = release},
			},
			source_callbacks_destroy,
		)
		registration_accept(&callbacks.registration)
		source := support.arc_create(
			Source{callbacks = callbacks, kind = .Geometry, options = mln_builtins.CUSTOM_OPTIONS_DEFAULT},
			source_destroy,
		)
		request := support.arc_create(Request{source = source}, request_destroy)
		handle, err := handle_table_insert(&tile_requests, request)
		fmt.assertf(err == nil, "handle_table_insert(): %s", err.message if err != nil else "")
		return mln_tile_request(handle)
	}

	// Destroys a `Pending_Tile_Handle` of `request`, twice, after the host took the
	// handle if `handed_over`.
	@(private)
	plugin_source_test_destroy_pending :: proc(request: mln_tile_request, handed_over: bool) {
		pending := Pending_Tile_Handle(request)
		if handed_over {
			handle := pending_tile_handle_hand_over(&pending)
			fmt.assertf(handle == request, "%v", handle)
		}
		pending_tile_handle_destroy(&pending)
		pending_tile_handle_destroy(&pending)
	}
}
