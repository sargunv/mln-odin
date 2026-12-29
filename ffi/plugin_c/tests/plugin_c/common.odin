#+test
package mln_ffi_plugin_c_tests_plugin_c

// Shared host-side C API harness for end-to-end Plugin ABI validation tests.
//
// Talks to `libmaplibre_native_c` strictly through its public C API headers
// (`registry.h`, `plugin_source.h`, `map.h`, `runtime.h`, `render_target.h`)
// and loads Odin plugins via `mln_registry_builder_load_plugin` using
// `mln_plugin_module_kind.ENTRY_POINT` and
// `mln_plugin_module_kind.LIBRARY_PATH`.
//
// The harness calls the exported C function `mln_x` as
// `maplibre_native_c._export_mln_x`.
//
// The harness asserts: the runner fails the test with the message and ends it
// there.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import maplibre_native_c "mln:ffi/c"
import mln_plugin_abi "mln:ffi/plugin_abi"
import mln_plugin_c "mln:ffi/plugin_c"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

@(private = "file")
DIAG_EMPTY :: maplibre_native_c.mln_diagnostic {
	size = u32(size_of(maplibre_native_c.mln_diagnostic)),
}

// The message of `diag`. Returns memory from `allocator`, temp memory by
// default.
@(private = "file", require_results)
diag_str :: proc(diag: ^maplibre_native_c.mln_diagnostic, allocator := context.temp_allocator) -> string {
	message := string(cstring(raw_data(diag.message[:])))
	return strings.clone(support.string_from_utf8_lossy(transmute([]u8)message), allocator)
}

// A view of `s`, null when it is empty. Borrows `s`.
@(private = "file", require_results)
view_from_str :: proc(s: string) -> maplibre_native_c.mln_buffer_view {
	view := mln_plugin_abi.buffer_view_from_slice(transmute([]u8)s)
	return {data = view.data, size = view.size}
}

// nil when `raw` is `.OK`, else its error, in temp memory, with the message of
// `diag`.
@(private = "file", require_results)
check_status :: proc(
	raw: maplibre_native_c.mln_status,
	diag: ^maplibre_native_c.mln_diagnostic,
) -> (
	err: mln_plugin.Error,
) {
	if raw == .OK {
		return nil
	}
	return mln_plugin.error_make(mln_plugin.Status(raw), diag_str(diag))
}

// Whether this machine has a Metal device, for the second line of every test
// that renders: `if !testkit.require_metal(t, has_metal_device()) do return`.
// Only a machine without one skips the test: a device that fails otherwise
// fails it in `c_map_host_make`.
@(private, require_results)
has_metal_device :: proc() -> bool {
	// The text of the error with which the Metal backend's device fails on a
	// machine that has none (backends/metal/device_darwin.odin).
	NO_METAL_DEVICE :: "No Metal device"
	device, err := mln_engine.target_device_with_backend(.Metal, mln_engine.DEVICE_OPTIONS_DEFAULT)
	if err != nil {
		return err.message != NO_METAL_DEVICE
	}
	mln_engine.target_device_destroy(&device)
	return true
}

// Ends the test with `what` and `err`'s text unless `err` is nil. Not for a
// plugin's callbacks, whose assertions end the process.
@(private)
expect_ok :: proc(err: mln_plugin.Error, what: string, loc := #caller_location) {
	if err == nil {
		return
	}
	b := strings.builder_make(context.temp_allocator)
	mln_plugin.error_format(&b, err)
	fmt.panicf("%s: %s", what, strings.to_string(b), loc = loc)
}

// The text of `view`, empty when it is no UTF-8. Borrowed: valid as long as
// the bytes of `view`.
@(private = "file", require_results)
view_to_str :: proc(view: maplibre_native_c.mln_buffer_view) -> string {
	if view.data == nil || view.size == 0 {
		return ""
	}
	bytes_ := slice.from_ptr((^u8)(view.data), int(view.size))
	if _, ok := support.utf8_validate(bytes_); !ok {
		return ""
	}
	return string(bytes_)
}

// Host-side Registry_Builder and Registry wrappers

// Wrapper around `mln_registry_builder` for integration tests, which owns the
// handle: free it with `registry_builder_destroy`.
@(private)
Registry_Builder :: struct {
	raw: maplibre_native_c.mln_registry_builder,
}

// Wrapper around `mln_registry` for integration tests, which owns the handle:
// free it with `registry_destroy`.
@(private)
Registry :: struct {
	raw: maplibre_native_c.mln_registry,
}

@(private)
registry_destroy :: proc(self: ^Registry) {
	raw := self.raw
	self.raw = 0
	if u64(raw) != maplibre_native_c.MLN_HANDLE_NULL {
		maplibre_native_c._export_mln_handle_dispose(u64(raw), nil)
	}
}

// A builder that starts with the style spec's built-ins.
@(private)
registry_builder_with_builtins :: proc() -> (builder: Registry_Builder, err: mln_plugin.Error) {
	return registry_builder_create(true)
}

// A builder that starts empty.
@(private)
registry_builder_make :: proc() -> (builder: Registry_Builder, err: mln_plugin.Error) {
	return registry_builder_create(false)
}

@(private = "file")
registry_builder_create :: proc(include_builtins: bool) -> (builder: Registry_Builder, err: mln_plugin.Error) {
	raw: maplibre_native_c.mln_registry_builder
	diag := DIAG_EMPTY
	st := maplibre_native_c._export_mln_registry_builder_create(include_builtins, &raw, &diag)
	check_status(st, &diag) or_return
	return {raw = raw}, nil
}

@(private)
registry_builder_enable_experimental_style :: proc(self: ^Registry_Builder) -> (err: mln_plugin.Error) {
	diag := DIAG_EMPTY
	st := maplibre_native_c._export_mln_registry_builder_enable_experimental_style(self.raw, &diag)
	return check_status(st, &diag)
}

// Loads an in-process plugin via `mln_plugin_module_kind.ENTRY_POINT`.
// `register` runs at most once, with `data` if it takes one, before this
// returns; it doesn't run when the library refuses the call.
@(private)
registry_builder_load_plugin :: proc {
	registry_builder_load_plugin_plain,
	registry_builder_load_plugin_data,
}

@(private)
registry_builder_load_plugin_plain :: proc(
	self: ^Registry_Builder,
	register: proc(registrar: ^mln_plugin_c.Plugin_Registrar) -> mln_plugin.Error,
) -> mln_plugin.Error {
	return registry_builder_load_plugin_data(
		self,
		proc(
			registrar: ^mln_plugin_c.Plugin_Registrar,
			register: proc(registrar: ^mln_plugin_c.Plugin_Registrar) -> mln_plugin.Error,
		) -> mln_plugin.Error {
			return register(registrar)
		},
		register,
	)
}

@(private)
registry_builder_load_plugin_data :: proc(
	self: ^Registry_Builder,
	register: proc(registrar: ^mln_plugin_c.Plugin_Registrar, data: $D) -> mln_plugin.Error,
	data: D,
) -> mln_plugin.Error {
	Load :: struct {
		register: proc(registrar: ^mln_plugin_c.Plugin_Registrar, data: D) -> mln_plugin.Error,
		data:     D,
	}
	load := Load{register, data}
	// What the entry point takes from its user data.
	Entry :: support.Closure(proc(env: rawptr, registrar: ^mln_plugin_c.Plugin_Registrar) -> mln_plugin.Error)
	slot: Maybe(Entry) = Entry {
		call = proc(env: rawptr, registrar: ^mln_plugin_c.Plugin_Registrar) -> mln_plugin.Error {
			load := (^Load)(env)
			return load.register(registrar, load.data)
		},
		env = &load,
	}
	module := maplibre_native_c.mln_plugin_module {
		size = u32(size_of(maplibre_native_c.mln_plugin_module)),
		kind = .ENTRY_POINT,
		data = {
			entry_point = {
				entry = maplibre_native_c.mln_plugin_entry_fn(mln_plugin_c.entry_point_closure_trampoline),
				user_data = &slot,
			},
		},
	}
	diag := DIAG_EMPTY
	st := maplibre_native_c._export_mln_registry_builder_load_plugin(self.raw, &module, &diag)
	return check_status(st, &diag)
}

// Loads a native shared-library plugin from disk via
// `mln_plugin_module_kind.LIBRARY_PATH`. Without `symbol`, the entry point is
// the library's default one.
@(private)
registry_builder_load_library_path :: proc(
	self: ^Registry_Builder,
	path: string,
	symbol: Maybe(string),
	config: []u8,
) -> (
	err: mln_plugin.Error,
) {
	symbol_view: maplibre_native_c.mln_buffer_view
	if name, ok := symbol.?; ok {
		symbol_view = view_from_str(name)
	}
	module := maplibre_native_c.mln_plugin_module {
		size = u32(size_of(maplibre_native_c.mln_plugin_module)),
		kind = .LIBRARY_PATH,
		data = {
			library_path = {path = view_from_str(path), symbol = symbol_view, config = view_from_str(string(config))},
		},
	}
	diag := DIAG_EMPTY
	st := maplibre_native_c._export_mln_registry_builder_load_plugin(self.raw, &module, &diag)
	return check_status(st, &diag)
}

// Registers the layer plugin `plugin`, described by `table`, through
// `registry_builder_load_plugin`. Takes ownership of `plugin` on every path;
// `table` must outlive the registry.
@(private)
registry_builder_register_layer :: proc(
	self: ^Registry_Builder,
	plugin: $P,
	table: ^mln_plugin.Layer_Plugin_Type(P, $I, $R),
) -> (
	err: mln_plugin.Error,
) {
	Env :: struct {
		plugin: Maybe(P), // Owned until the entry point takes it.
		table:  ^mln_plugin.Layer_Plugin_Type(P, I, R),
	}
	env := Env{plugin, table}
	err = registry_builder_load_plugin(
		self,
		proc(registrar: ^mln_plugin_c.Plugin_Registrar, env: ^Env) -> mln_plugin.Error {
			plugin := env.plugin.? or_else P{}
			env.plugin = nil
			return mln_plugin_c.plugin_registrar_register_layer(registrar, plugin, env.table)
		},
		&env,
	)
	if unused, ok := &env.plugin.?; ok && table.destroy != nil {
		table.destroy(unused)
	}
	return err
}

// Registers the expression plugin `plugin`, described by `table`, through
// `registry_builder_load_plugin`. Takes ownership of `plugin` on every path;
// `table` must outlive the registry.
@(private)
registry_builder_register_expression :: proc(
	self: ^Registry_Builder,
	plugin: $P,
	table: ^mln_plugin.Expression_Plugin_Type(P),
) -> (
	err: mln_plugin.Error,
) {
	Env :: struct {
		plugin: Maybe(P), // Owned until the entry point takes it.
		table:  ^mln_plugin.Expression_Plugin_Type(P),
	}
	env := Env{plugin, table}
	err = registry_builder_load_plugin(
		self,
		proc(registrar: ^mln_plugin_c.Plugin_Registrar, env: ^Env) -> mln_plugin.Error {
			plugin := env.plugin.? or_else P{}
			env.plugin = nil
			return mln_plugin_c.plugin_registrar_register_expression(registrar, plugin, env.table)
		},
		&env,
	)
	if unused, ok := &env.plugin.?; ok && table.destroy != nil {
		table.destroy(unused)
	}
	return err
}

// Registers the projection plugin `plugin`, described by `table`, through
// `registry_builder_load_plugin`. Takes ownership of `plugin` on every path;
// `table` must outlive the registry.
@(private)
registry_builder_register_projection :: proc(
	self: ^Registry_Builder,
	plugin: $P,
	table: ^mln_plugin.Projection_Plugin_Type(P),
) -> (
	err: mln_plugin.Error,
) {
	Env :: struct {
		plugin: Maybe(P), // Owned until the entry point takes it.
		table:  ^mln_plugin.Projection_Plugin_Type(P),
	}
	env := Env{plugin, table}
	err = registry_builder_load_plugin(
		self,
		proc(registrar: ^mln_plugin_c.Plugin_Registrar, env: ^Env) -> mln_plugin.Error {
			plugin := env.plugin.? or_else P{}
			env.plugin = nil
			return mln_plugin_c.plugin_registrar_register_projection(registrar, plugin, env.table)
		},
		&env,
	)
	if unused, ok := &env.plugin.?; ok && table.destroy != nil {
		table.destroy(unused)
	}
	return err
}

// Registers the style extension member `member`, described by `table`, through
// `registry_builder_load_plugin`. Takes ownership of `member` on every path;
// `table` must outlive the registry.
@(private)
registry_builder_register_member :: proc(
	self: ^Registry_Builder,
	member: $M,
	table: ^mln_plugin.Style_Member_Type(M),
) -> (
	err: mln_plugin.Error,
) {
	Env :: struct {
		member: Maybe(M), // Owned until the entry point takes it.
		table:  ^mln_plugin.Style_Member_Type(M),
	}
	env := Env{member, table}
	err = registry_builder_load_plugin(
		self,
		proc(registrar: ^mln_plugin_c.Plugin_Registrar, env: ^Env) -> mln_plugin.Error {
			member := env.member.? or_else M{}
			env.member = nil
			return mln_plugin_c.plugin_registrar_register_member(registrar, member, env.table)
		},
		&env,
	)
	if unused, ok := &env.member.?; ok && table.destroy != nil {
		table.destroy(unused)
	}
	return err
}

// `registry_builder_register_source_with_queue` without a queue: the library
// calls the plugin on its own threads.
@(private)
registry_builder_register_source :: proc(
	self: ^Registry_Builder,
	plugin: ^mln_plugin.Source_Plugin,
) -> (
	err: mln_plugin.Error,
) {
	return registry_builder_register_source_with_queue(self, plugin, 0)
}

// Registers the source plugin `plugin` through
// `mln_registry_builder_register_source_type`, whose callbacks run on `queue_`,
// or on the library's threads for the null handle.
//
// Takes ownership of `plugin`: its `destroy` slot runs once, here when the
// library refuses the plugin, else when the library releases it, which can be
// on another thread.
@(private)
registry_builder_register_source_with_queue :: proc(
	self: ^Registry_Builder,
	plugin: ^mln_plugin.Source_Plugin,
	queue_: maplibre_native_c.mln_delivery_queue,
) -> (
	err: mln_plugin.Error,
) {
	opts := mln_plugin.source_plugin_options(plugin)
	fields: maplibre_native_c.mln_plugin_source_type_option_fields
	if opts.min_zoom != nil {
		fields += {.MIN_ZOOM}
	}
	if opts.max_zoom != nil {
		fields += {.MAX_ZOOM}
	}
	if opts.tile_size != nil {
		fields += {.TILE_SIZE}
	}
	if opts.scheme != nil {
		fields += {.SCHEME}
	}
	if opts.bounds != nil {
		fields += {.BOUNDS}
	}
	if opts.attribution != nil {
		fields += {.ATTRIBUTION}
	}
	if opts.fetches_optional != nil {
		fields += {.FETCHES_OPTIONAL}
	}

	kind: maplibre_native_c.mln_plugin_source_kind
	kind_options: maplibre_native_c.mln_plugin_source_kind_options
	switch g in opts.kind {
	case mln_plugin.Geometry_Source_Options:
		g_fields: maplibre_native_c.mln_plugin_geometry_source_option_fields
		if g.buffer != nil {
			g_fields += {.BUFFER}
		}
		if g.tolerance != nil {
			g_fields += {.TOLERANCE}
		}
		if g.clip != nil {
			g_fields += {.CLIP}
		}
		if g.wrap != nil {
			g_fields += {.WRAP}
		}
		kind = .GEOMETRY
		kind_options.geometry = {
			fields    = g_fields,
			buffer    = g.buffer.? or_else 0,
			tolerance = g.tolerance.? or_else 0,
			clip      = g.clip.? or_else false,
			wrap      = g.wrap.? or_else false,
		}
	case mln_plugin.Source_Kind_Options_Raster:
		kind = .RASTER
	case mln_plugin.Raster_Dem_Source_Options:
		d_fields: maplibre_native_c.mln_plugin_raster_dem_source_option_fields
		if g.encoding != nil {
			d_fields += {.ENCODING}
		}
		kind = .RASTER_DEM
		kind_options.raster_dem = {
			fields   = d_fields,
			encoding = .TERRARIUM if g.encoding == .Terrarium else .MAPBOX,
		}
	}

	bounds: maplibre_native_c.mln_lat_lng_bounds
	if b, ok := opts.bounds.?; ok {
		bounds = {
			southwest = {latitude = b.southwest.latitude, longitude = b.southwest.longitude},
			northeast = {latitude = b.northeast.latitude, longitude = b.northeast.longitude},
		}
	}

	attribution: maplibre_native_c.mln_buffer_view
	if text, ok := opts.attribution.?; ok {
		attribution = view_from_str(text)
	}
	raw_opts := maplibre_native_c.mln_plugin_source_type_options {
		size             = u32(size_of(maplibre_native_c.mln_plugin_source_type_options)),
		fields           = fields,
		name             = view_from_str(opts.name),
		kind             = kind,
		kind_options     = kind_options,
		min_zoom         = opts.min_zoom.? or_else 0,
		max_zoom         = opts.max_zoom.? or_else 22,
		tile_size        = opts.tile_size.? or_else 512,
		scheme           = .TMS if opts.scheme == .Tms else .XYZ,
		bounds           = bounds,
		attribution      = attribution,
		fetches_optional = opts.fetches_optional.? or_else false,
	}

	handler := maplibre_native_c.mln_plugin_source_handler {
		size              = u32(size_of(maplibre_native_c.mln_plugin_source_handler)),
		fetch_tile        = source_fetch_trampoline,
		cancel_tile       = source_cancel_trampoline,
		user_data         = plugin,
		release_user_data = source_release_trampoline,
		queue             = queue_,
	}
	diag := DIAG_EMPTY
	st := maplibre_native_c._export_mln_registry_builder_register_source_type(self.raw, &raw_opts, &handler, &diag)
	if st != .OK {
		if plugin.vtable.destroy != nil {
			plugin.vtable.destroy(plugin)
		}
		return mln_plugin.error_make(mln_plugin.Status(st), diag_str(&diag))
	}
	return nil
}

// Takes ownership of `builder`, which it disposes of on every path: the caller
// zeroes its copy.
@(private)
registry_builder_build :: proc(builder: Registry_Builder) -> (registry: Registry, err: mln_plugin.Error) {
	builder := builder
	defer registry_builder_destroy(&builder)
	raw_reg: maplibre_native_c.mln_registry
	diag := DIAG_EMPTY
	st := maplibre_native_c._export_mln_registry_builder_build(builder.raw, &raw_reg, &diag)
	check_status(st, &diag) or_return
	return {raw = raw_reg}, nil
}

@(private)
registry_builder_destroy :: proc(self: ^Registry_Builder) {
	raw := self.raw
	self.raw = 0
	if u64(raw) != maplibre_native_c.MLN_HANDLE_NULL {
		maplibre_native_c._export_mln_handle_dispose(u64(raw), nil)
	}
}

// Source_Plugin C API trampolines (host-side `plugin_source.h`)

// The `Tile_Request` of a request that the C API made. Crosses
// threads.
@(private = "file")
C_Tile_Request_Backend :: struct {
	using tile_request_backend: mln_plugin.Tile_Request,
	allocator:                  runtime.Allocator, // the box's allocator
	raw:                        maplibre_native_c.mln_tile_request,
}

@(private = "file", rodata)
c_tile_request_backend_vtable := mln_plugin.Tile_Request_VTable {
	deliver = c_tile_request_backend_deliver,
	destroy = c_tile_request_backend_destroy,
}

@(private = "file", require_results)
c_tile_request_backend_to_raw_times :: proc(times: mln_plugin.Tile_Times) -> maplibre_native_c.mln_plugin_tile_times {
	fields: maplibre_native_c.mln_plugin_tile_times_fields
	if times.modified_unix_ms != nil {
		fields += {.MODIFIED}
	}
	if times.expires_unix_ms != nil {
		fields += {.EXPIRES}
	}
	return {
		fields = fields,
		modified_unix_ms = times.modified_unix_ms.? or_else 0,
		expires_unix_ms = times.expires_unix_ms.? or_else 0,
	}
}

// Answers the request with `response` and frees `backend`.
@(private = "file")
c_tile_request_backend_deliver :: proc(
	backend: ^mln_plugin.Tile_Request,
	response: mln_plugin.Tile_Response,
) -> (
	err: mln_plugin.Error,
) {
	self := container_of(backend, C_Tile_Request_Backend, "tile_request_backend")
	raw_req := self.raw
	self.raw = 0
	defer c_tile_request_backend_destroy(backend)
	kind: maplibre_native_c.mln_plugin_tile_response_kind
	data: maplibre_native_c.mln_plugin_tile_response_data
	switch r in response {
	case mln_plugin.Tile_Response_Geo_Json:
		kind = .GEOJSON
		data.geojson = {
			json  = view_from_str(r.json),
			times = c_tile_request_backend_to_raw_times(r.times),
		}
	case mln_plugin.Tile_Response_Mvt:
		kind = .MVT
		data.mvt = {
			bytes = view_from_str(string(r.bytes)),
			times = c_tile_request_backend_to_raw_times(r.times),
		}
	case mln_plugin.Tile_Response_Mlt:
		kind = .MLT
		data.mlt = {
			bytes = view_from_str(string(r.bytes)),
			times = c_tile_request_backend_to_raw_times(r.times),
		}
	case mln_plugin.Tile_Response_Encoded_Image:
		kind = .ENCODED_IMAGE
		data.encoded_image = {
			bytes = view_from_str(string(r.bytes)),
			times = c_tile_request_backend_to_raw_times(r.times),
		}
	case mln_plugin.Tile_Response_Empty:
		kind = .EMPTY
		data.empty = c_tile_request_backend_to_raw_times(r.times)
	case mln_plugin.Tile_Response_Missing:
		kind = .MISSING
	case mln_plugin.Tile_Response_Error:
		kind = .ERROR
		data.error = {
			message  = view_from_str(r.message),
			retrying = r.retrying,
		}
	}
	raw_resp := maplibre_native_c.mln_plugin_tile_response {
		size = u32(size_of(maplibre_native_c.mln_plugin_tile_response)),
		kind = kind,
		data = data,
	}
	diag := DIAG_EMPTY
	st := maplibre_native_c._export_mln_tile_request_deliver(raw_req, &raw_resp, &diag)
	return check_status(st, &diag)
}

// Disposes of a request that has no answer, which fails its tile, and frees
// `backend`.
@(private = "file")
c_tile_request_backend_destroy :: proc(backend: ^mln_plugin.Tile_Request) {
	self := container_of(backend, C_Tile_Request_Backend, "tile_request_backend")
	if u64(self.raw) != maplibre_native_c.MLN_HANDLE_NULL {
		maplibre_native_c._export_mln_handle_dispose(u64(self.raw), nil)
	}
	free(self, self.allocator)
}

// `user_data` is the `^mln_plugin.Source_Plugin` that
// `registry_builder_register_source_with_queue` passed.
@(private = "file")
source_fetch_trampoline :: proc "c" (
	user_data: rawptr,
	info: ^maplibre_native_c.mln_plugin_tile_fetch_info,
	request: maplibre_native_c.mln_tile_request,
) {
	context = support.thread_context(support.process_allocator())
	backend := new_clone(
		C_Tile_Request_Backend {
			tile_request_backend = {vtable = &c_tile_request_backend_vtable},
			allocator = context.allocator,
			raw = request,
		},
	)
	req: ^mln_plugin.Tile_Request = backend
	if user_data == nil || info == nil {
		mln_plugin.tile_request_destroy(req)
		return
	}
	plugin := (^mln_plugin.Source_Plugin)(user_data)
	fetch_info := mln_plugin.Tile_Fetch_Info {
		source_id       = view_to_str(info.source_id),
		options_json    = view_to_str(info.options_json),
		tile_id         = mln_plugin.Canonical_Tile_Id{info.tile_id.z, info.tile_id.x, info.tile_id.y},
		necessity       = .Required if info.necessity == .REQUIRED else .Optional,
		projection_name = view_to_str(info.projection_name),
		tile_bounds     = mln_plugin.Crs_Bounds {
			{info.tile_bounds.min.x, info.tile_bounds.min.y},
			{info.tile_bounds.max.x, info.tile_bounds.max.y},
		},
	}
	mln_plugin.source_plugin_fetch_tile(plugin, fetch_info, req)
}

@(private = "file")
source_cancel_trampoline :: proc "c" (user_data: rawptr, info: ^maplibre_native_c.mln_plugin_tile_cancel_info) {
	context = support.thread_context(support.process_allocator())
	if user_data == nil || info == nil {
		return
	}
	plugin := (^mln_plugin.Source_Plugin)(user_data)
	cancel_info := mln_plugin.Tile_Cancel_Info {
		source_id    = view_to_str(info.source_id),
		options_json = view_to_str(info.options_json),
		tile_id      = mln_plugin.Canonical_Tile_Id{info.tile_id.z, info.tile_id.x, info.tile_id.y},
	}
	mln_plugin.source_plugin_cancel_tile(plugin, cancel_info)
}

@(private = "file")
source_release_trampoline :: proc "c" (user_data: rawptr) {
	context = support.thread_context(support.process_allocator())
	if user_data == nil {
		return
	}
	plugin := (^mln_plugin.Source_Plugin)(user_data)
	if plugin.vtable.destroy != nil {
		plugin.vtable.destroy(plugin)
	}
}

// Completion helpers, delivery queue, and offscreen C_Map_Host
//
// The library can release a completion's user data after the receiver has its
// result, on a thread of its own, so the channels, their boxed senders and what
// the callbacks send are `support.process_allocator()` memory, not a test's. The
// receiving proc copies what it returns into its caller's allocator.

// The `release_user_data` of a boxed `support.Sender(T)`.
@(private = "file", require_results)
release_sender :: proc($T: typeid) -> maplibre_native_c.mln_user_data_release {
	return proc "c" (ptr: rawptr) {
			context = support.thread_context(support.process_allocator())
			if ptr != nil {
				sender := (^support.Sender(T))(ptr)
				support.sender_destroy(sender)
				free(sender)
			}
		}
}

// A completion whose callback `cb` sends one `T` to `rx`; `destroy_item` (nil when
// `T` owns nothing) drops one that is never received. The library releases the
// sender once it accepts the completion; destroy `rx`.
@(private = "file", require_results)
completion_channel :: proc(
	$T: typeid,
	cb: maplibre_native_c.mln_completion_callback,
	destroy_item: proc(item: ^T),
) -> (
	comp: maplibre_native_c.mln_completion,
	rx: support.Receiver(T),
) {
	allocator := support.process_allocator()
	tx: support.Sender(T)
	tx, rx = support.channel_make(T, destroy_item, allocator)
	comp = {
		size              = u32(size_of(maplibre_native_c.mln_completion)),
		callback          = cb,
		user_data         = new_clone(tx, allocator),
		release_user_data = release_sender(T),
	}
	return comp, rx
}

// What `on_status_done` sends.
@(private = "file")
On_Status_Done_Result :: struct {
	status:  maplibre_native_c.mln_status,
	message: string, // Owned.
}

// Frees `result`'s text, which comes from the process allocator.
@(private = "file")
on_status_done_result_destroy :: proc(result: ^On_Status_Done_Result) {
	delete(result.message, support.process_allocator())
	result^ = {}
}

@(private = "file")
on_status_done :: proc "c" (user_data: rawptr, result: ^maplibre_native_c.mln_completion_result) {
	context = support.thread_context(support.process_allocator())
	tx := (^support.Sender(On_Status_Done_Result))(user_data)
	msg: string
	if result.diagnostic.data != nil && result.diagnostic.size > 0 {
		bytes_ := slice.from_ptr((^u8)(result.diagnostic.data), int(result.diagnostic.size))
		msg = strings.clone(support.string_from_utf8_lossy(bytes_))
	}
	support.sender_send(tx^, On_Status_Done_Result{result.status, msg})
}

// A feature that `c_map_host_query_point` found. Its strings come from the
// allocator that proc was given: free them with `queried_feature_destroy`.
@(private)
Queried_Feature :: struct {
	layer_id:     string, // Owned.
	source_id:    string, // Owned.
	feature_json: string, // Owned.
}

// Frees the strings, which came from `allocator`.
@(private)
queried_feature_destroy :: proc(self: ^Queried_Feature, allocator := context.allocator) {
	delete(self.layer_id, allocator)
	delete(self.source_id, allocator)
	delete(self.feature_json, allocator)
	self^ = {}
}

// What `on_query_done` sends.
@(private = "file")
On_Query_Done_Result :: struct {
	status:   maplibre_native_c.mln_status,
	features: [dynamic]Queried_Feature, // Owned.
}

// Frees `result`'s features, which come from the process allocator.
@(private = "file")
on_query_done_result_destroy :: proc(result: ^On_Query_Done_Result) {
	for &feature in result.features {
		queried_feature_destroy(&feature, support.process_allocator())
	}
	delete(result.features)
	result^ = {}
}

@(private = "file")
on_query_done :: proc "c" (user_data: rawptr, result: ^maplibre_native_c.mln_completion_result) {
	context = support.thread_context(support.process_allocator())
	tx := (^support.Sender(On_Query_Done_Result))(user_data)
	out := make([dynamic]Queried_Feature)
	if result.status == .OK && result.value != nil && result.value_count > 0 {
		items := slice.from_ptr((^maplibre_native_c.mln_rendered_feature)(result.value), int(result.value_count))
		to_string :: proc(view: maplibre_native_c.mln_buffer_view) -> string {
			if view.data == nil || view.size == 0 {
				return ""
			}
			bytes_ := slice.from_ptr((^u8)(view.data), int(view.size))
			return strings.clone(support.string_from_utf8_lossy(bytes_))
		}
		for item in items {
			append(
				&out,
				Queried_Feature {
					layer_id = to_string(item.layer_id),
					source_id = to_string(item.source_id),
					feature_json = to_string(item.feature),
				},
			)
		}
	}
	support.sender_send(tx^, On_Query_Done_Result{result.status, out})
}

// The pixels of the map's texture: `stride` bytes for each of `height` rows of
// premultiplied RGBA.
@(private)
Readback_Image :: struct {
	width:  u32,
	height: u32,
	stride: u32,
	rgba:   [dynamic]u8, // Owned.
}

@(private)
readback_image_destroy :: proc(self: ^Readback_Image) {
	delete(self.rgba)
	self^ = {}
}

@(private, require_results)
readback_image_pixel :: proc(self: ^Readback_Image, x, y: u32) -> [4]u8 {
	offset := int(y * self.stride + x * 4)
	return {self.rgba[offset], self.rgba[offset + 1], self.rgba[offset + 2], self.rgba[offset + 3]}
}

// What `on_readback_done` sends.
@(private = "file")
On_Readback_Done_Result :: struct {
	status: maplibre_native_c.mln_status,
	image:  Maybe(Readback_Image), // Owned.
}

@(private = "file")
on_readback_done_result_destroy :: proc(result: ^On_Readback_Done_Result) {
	if image, ok := &result.image.?; ok {
		readback_image_destroy(image)
	}
	result^ = {}
}

@(private = "file")
on_readback_done :: proc "c" (user_data: rawptr, result: ^maplibre_native_c.mln_completion_result) {
	context = support.thread_context(support.process_allocator())
	tx := (^support.Sender(On_Readback_Done_Result))(user_data)
	image: Maybe(Readback_Image)
	if result.status == .OK && result.value != nil {
		rb := (^maplibre_native_c.mln_texture_readback_result)(result.value)
		rgba := make([dynamic]u8)
		if rb.data.data != nil && rb.data.size != 0 {
			append(&rgba, ..slice.from_ptr((^u8)(rb.data.data), int(rb.data.size)))
		}
		image = Readback_Image {
			width  = rb.info.width,
			height = rb.info.height,
			stride = rb.info.stride,
			rgba   = rgba,
		}
	}
	support.sender_send(tx^, On_Readback_Done_Result{result.status, image})
}

// Event-driven delivery queue wrapper for deterministic tests (no sleeps). It
// owns the queue: free it with `c_delivery_queue_destroy`.
@(private)
C_Delivery_Queue :: struct {
	raw:     maplibre_native_c.mln_delivery_queue,
	wake_rx: support.Receiver(struct {}), // Owned. One item for each wake.
}

@(private = "file")
on_queue_wake :: proc "c" (user_data: rawptr) {
	context = support.thread_context(support.process_allocator())
	tx := (^support.Sender(struct {}))(user_data)
	support.sender_send(tx^)
}

@(private, require_results)
c_delivery_queue_make :: proc() -> C_Delivery_Queue {
	allocator := support.process_allocator()
	wake_tx, wake_rx := support.channel_make(struct {}, nil, allocator)
	opts := maplibre_native_c.mln_delivery_queue_options {
		size = u32(size_of(maplibre_native_c.mln_delivery_queue_options)),
		wake = {
			callback = on_queue_wake,
			user_data = new_clone(wake_tx, allocator),
			release_user_data = release_sender(struct {}),
		},
	}
	raw: maplibre_native_c.mln_delivery_queue
	diag := DIAG_EMPTY
	st := maplibre_native_c._export_mln_delivery_queue_create(&opts, &raw, &diag)
	fmt.assertf(st == .OK, "mln_delivery_queue_create failed: %s", diag_str(&diag))
	return {raw = raw, wake_rx = wake_rx}
}

@(private)
c_delivery_queue_dispatch :: proc(self: ^C_Delivery_Queue) {
	diag := DIAG_EMPTY
	st := maplibre_native_c._export_mln_delivery_queue_dispatch(self.raw, &diag)
	fmt.assertf(st == .OK, "mln_delivery_queue_dispatch failed: %s", diag_str(&diag))
}

// Dispatches the queue, after its next wake.
@(private)
c_delivery_queue_wait_and_dispatch :: proc(self: ^C_Delivery_Queue) {
	_, ok := support.receiver_recv(self.wake_rx)
	assert(ok, "delivery queue wake")
	c_delivery_queue_dispatch(self)
}

@(private)
c_delivery_queue_destroy :: proc(self: ^C_Delivery_Queue) {
	raw := self.raw
	self.raw = 0
	if u64(raw) != maplibre_native_c.MLN_HANDLE_NULL {
		maplibre_native_c._export_mln_handle_dispose(u64(raw), nil)
	}
	support.receiver_destroy(&self.wake_rx)
}

// Wrapper driving a static offscreen map 100% through `libmaplibre_native_c`.
// It owns the runtime and its map: free it with `c_map_host_destroy`.
@(private)
C_Map_Host :: struct {
	runtime: maplibre_native_c.mln_runtime_,
	map_:    maplibre_native_c.mln_map `debug:"map"`,
}

@(private, require_results)
c_map_host_make :: proc(registry: ^Registry, width, height: u32) -> C_Map_Host {
	return c_map_host_with_asset_path(registry, width, height, "")
}

// A host whose `asset://` URLs name the files under `asset_path`.
@(private, require_results)
c_map_host_with_asset_path :: proc(registry: ^Registry, width, height: u32, asset_path: string) -> C_Map_Host {
	diag := DIAG_EMPTY
	rt_opts := maplibre_native_c.mln_runtime_options {
		size       = u32(size_of(maplibre_native_c.mln_runtime_options)),
		asset_path = view_from_str(asset_path),
		registry   = registry.raw,
	}
	runtime_: maplibre_native_c.mln_runtime_
	st := maplibre_native_c._export_mln_runtime_create(&rt_opts, &runtime_, &diag)
	fmt.assertf(st == .OK, "mln_runtime_create failed: %s", diag_str(&diag))

	map_opts := maplibre_native_c.mln_map_create_options {
		size                       = u32(size_of(maplibre_native_c.mln_map_create_options)),
		fields                     = {},
		initial_extent             = {width, height, 1},
		map_mode                   = .STATIC,
		event_mask                 = {},
		tile_cache_enabled         = true,
		system_fonts_enabled       = true,
		local_ideographs_enabled   = true,
		terrain_skirt_length       = .AUTO,
		terrain_drape_memory_limit = 0,
	}
	map_: maplibre_native_c.mln_map
	{
		comp, rx := completion_channel(On_Status_Done_Result, on_status_done, on_status_done_result_destroy)
		defer support.receiver_destroy(&rx)
		st = maplibre_native_c._export_mln_runtime_create_map(runtime_, &map_opts, &map_, &comp, &diag)
		fmt.assertf(st == .OK, "mln_runtime_create_map failed: %s", diag_str(&diag))
		done, ok := support.receiver_recv(rx)
		defer on_status_done_result_destroy(&done)
		assert(ok, "create_map completion")
		fmt.assertf(done.status == .OK, "create_map completed with error: %s", done.message)
	}

	target := maplibre_native_c.mln_render_target {
		size = u32(size_of(maplibre_native_c.mln_render_target)),
		kind = .OFFSCREEN,
		data = {offscreen = {logical_size = {width, height}}},
	}
	attach_opts := maplibre_native_c.mln_render_attach_options {
		size   = u32(size_of(maplibre_native_c.mln_render_attach_options)),
		driver = .CORE_WORKER,
	}
	comp, rx := completion_channel(On_Status_Done_Result, on_status_done, on_status_done_result_destroy)
	defer support.receiver_destroy(&rx)
	st = maplibre_native_c._export_mln_map_attach_target(map_, &target, 0, &attach_opts, &comp, &diag)
	fmt.assertf(st == .OK, "mln_map_attach_target failed: %s", diag_str(&diag))
	done, ok := support.receiver_recv(rx)
	defer on_status_done_result_destroy(&done)
	assert(ok, "attach completion")
	fmt.assertf(done.status == .OK, "attach completed with error: %s", done.message)

	return {runtime = runtime_, map_ = map_}
}

@(private)
c_map_host_set_style_json :: proc(self: ^C_Map_Host, style_json: string) {
	diag := DIAG_EMPTY
	comp, rx := completion_channel(On_Status_Done_Result, on_status_done, on_status_done_result_destroy)
	defer support.receiver_destroy(&rx)
	style := maplibre_native_c.mln_json_document {
		size = u32(size_of(maplibre_native_c.mln_json_document)),
		kind = .TEXT,
		data = {text = view_from_str(style_json)},
	}
	st := maplibre_native_c._export_mln_map_set_style(self.map_, &style, &comp, &diag)
	fmt.assertf(st == .OK, "mln_map_set_style failed: %s", diag_str(&diag))
	done, ok := support.receiver_recv(rx)
	defer on_status_done_result_destroy(&done)
	assert(ok, "set_style_json completion")
	fmt.assertf(done.status == .OK, "set_style_json completed with error: %s", done.message)
}

// Declares the 1x1 dynamic style image `id`, or draws `pixel` into it.
@(private)
c_map_host_dynamic_icon :: proc(self: ^C_Map_Host, id: string, pixel: Maybe([4]u8)) {
	diag := DIAG_EMPTY
	comp, rx := completion_channel(On_Status_Done_Result, on_status_done, on_status_done_result_destroy)
	defer support.receiver_destroy(&rx)
	status: maplibre_native_c.mln_status
	if value, ok := pixel.?; ok {
		image := maplibre_native_c.mln_premultiplied_rgba8_image {
			size        = u32(size_of(maplibre_native_c.mln_premultiplied_rgba8_image)),
			width       = 1,
			height      = 1,
			stride      = 4,
			pixels      = raw_data(value[:]),
			byte_length = len(value),
		}
		status = maplibre_native_c._export_mln_map_update_style_image(
			self.map_,
			view_from_str(id),
			&image,
			&comp,
			&diag,
		)
	} else {
		status = maplibre_native_c._export_mln_map_set_dynamic_style_image(
			self.map_,
			view_from_str(id),
			1,
			1,
			nil,
			&comp,
			&diag,
		)
	}
	assert(status == .OK, diag_str(&diag))
	done, ok := support.receiver_recv(rx)
	defer on_status_done_result_destroy(&done)
	assert(ok)
	assert(done.status == .OK, done.message)
}

@(private)
c_map_host_set_style_image :: proc(
	self: ^C_Map_Host,
	image_id: string,
	width, height: u32,
	pixels: []u8,
	pixel_ratio: f32,
	sdf: bool,
) {
	diag := DIAG_EMPTY
	image := maplibre_native_c.mln_premultiplied_rgba8_image {
		size        = u32(size_of(maplibre_native_c.mln_premultiplied_rgba8_image)),
		width       = width,
		height      = height,
		stride      = width * 4,
		pixels      = raw_data(pixels),
		byte_length = len(pixels),
	}
	options := maplibre_native_c.mln_style_image_options {
		size        = u32(size_of(maplibre_native_c.mln_style_image_options)),
		fields      = {.PIXEL_RATIO, .SDF},
		pixel_ratio = pixel_ratio,
		sdf         = sdf,
	}
	comp, rx := completion_channel(On_Status_Done_Result, on_status_done, on_status_done_result_destroy)
	defer support.receiver_destroy(&rx)
	st := maplibre_native_c._export_mln_map_set_style_image(
		self.map_,
		view_from_str(image_id),
		&image,
		&options,
		&comp,
		&diag,
	)
	fmt.assertf(st == .OK, "mln_map_set_style_image failed: %s", diag_str(&diag))
	done, ok := support.receiver_recv(rx)
	defer on_status_done_result_destroy(&done)
	assert(ok, "set_style_image completion")
	fmt.assertf(done.status == .OK, "set_style_image completed with error: %s", done.message)
}

@(private)
c_map_host_remove_style_layer :: proc(self: ^C_Map_Host, layer_id: string) {
	diag := DIAG_EMPTY
	comp, rx := completion_channel(On_Status_Done_Result, on_status_done, on_status_done_result_destroy)
	defer support.receiver_destroy(&rx)
	st := maplibre_native_c._export_mln_map_remove_style_layer(self.map_, view_from_str(layer_id), &comp, &diag)
	fmt.assertf(st == .OK, "mln_map_remove_style_layer failed: %s", diag_str(&diag))
	done, ok := support.receiver_recv(rx)
	defer on_status_done_result_destroy(&done)
	assert(ok, "remove_style_layer completion")
	fmt.assertf(done.status == .OK, "remove_style_layer completed with error: %s", done.message)
}

// Requests a still image and waits for it: the completion's status and
// message. The message is from `allocator`; the caller deletes it.
@(private, require_results)
c_map_host_try_render_still :: proc(
	self: ^C_Map_Host,
	allocator := context.allocator,
) -> (
	status: maplibre_native_c.mln_status,
	message: string,
) {
	diag := DIAG_EMPTY
	comp, rx := completion_channel(On_Status_Done_Result, on_status_done, on_status_done_result_destroy)
	defer support.receiver_destroy(&rx)
	st := maplibre_native_c._export_mln_map_request_still_image(self.map_, &comp, &diag)
	fmt.assertf(st == .OK, "mln_map_request_still_image failed: %s", diag_str(&diag))
	done, ok := support.receiver_recv(rx)
	defer on_status_done_result_destroy(&done)
	assert(ok, "request_still_image completion")
	return done.status, strings.clone(done.message, allocator)
}

@(private)
c_map_host_render_still :: proc(self: ^C_Map_Host) {
	cst, cmsg := c_map_host_try_render_still(self)
	defer delete(cmsg)
	fmt.assertf(cst == .OK, "request_still_image completed with error: %s", cmsg)
}

// Requests a still image while pumping `queue_` whenever it wakes until
// rendering completes on `queue_`.
@(private)
c_map_host_render_still_pumping :: proc(self: ^C_Map_Host, queue_: ^C_Delivery_Queue) {
	diag := DIAG_EMPTY
	comp, rx := completion_channel(On_Status_Done_Result, on_status_done, on_status_done_result_destroy)
	defer support.receiver_destroy(&rx)
	comp.queue = queue_.raw
	st := maplibre_native_c._export_mln_map_request_still_image(self.map_, &comp, &diag)
	fmt.assertf(st == .OK, "mln_map_request_still_image failed: %s", diag_str(&diag))
	c_delivery_queue_dispatch(queue_)
	outcome, ok, _ := support.receiver_try_recv(rx)
	defer on_status_done_result_destroy(&outcome)
	for !ok {
		c_delivery_queue_wait_and_dispatch(queue_)
		outcome, ok, _ = support.receiver_try_recv(rx)
	}
	fmt.assertf(outcome.status == .OK, "request_still_image completed with error: %s", outcome.message)
}

@(private)
c_map_host_invalidate_source_tile :: proc(
	self: ^C_Map_Host,
	source_id: string,
	tile_id: mln_plugin.Canonical_Tile_Id,
) {
	tile := maplibre_native_c.mln_canonical_tile_id{tile_id.z, tile_id.x, tile_id.y}
	c_map_host_invalidate_source_tiles(self, source_id, .TILE, {tile = tile})
}

@(private)
c_map_host_invalidate_source_region :: proc(self: ^C_Map_Host, source_id: string, bounds: mln_plugin.Lat_Lng_Bounds) {
	region := maplibre_native_c.mln_lat_lng_bounds {
		southwest = {latitude = bounds.southwest.latitude, longitude = bounds.southwest.longitude},
		northeast = {latitude = bounds.northeast.latitude, longitude = bounds.northeast.longitude},
	}
	c_map_host_invalidate_source_tiles(self, source_id, .REGION, {region = region})
}

@(private)
c_map_host_clear_source_tiles :: proc(self: ^C_Map_Host, source_id: string) {
	tile := maplibre_native_c.mln_canonical_tile_id{0, 0, 0}
	c_map_host_invalidate_source_tiles(self, source_id, .ALL, {tile = tile})
}

@(private = "file")
c_map_host_invalidate_source_tiles :: proc(
	self: ^C_Map_Host,
	source_id: string,
	kind: maplibre_native_c.mln_source_tile_selection_kind,
	data: maplibre_native_c.mln_source_tile_selection_data,
) {
	diag := DIAG_EMPTY
	comp, rx := completion_channel(On_Status_Done_Result, on_status_done, on_status_done_result_destroy)
	defer support.receiver_destroy(&rx)
	tiles := maplibre_native_c.mln_source_tile_selection {
		size = u32(size_of(maplibre_native_c.mln_source_tile_selection)),
		kind = kind,
		data = data,
	}
	st := maplibre_native_c._export_mln_map_invalidate_source_tiles(
		self.map_,
		view_from_str(source_id),
		&tiles,
		&comp,
		&diag,
	)
	fmt.assertf(st == .OK, "mln_map_invalidate_source_tiles failed: %s", diag_str(&diag))
	done, ok := support.receiver_recv(rx)
	defer on_status_done_result_destroy(&done)
	assert(ok, "invalidate_source_tiles completion")
	fmt.assertf(done.status == .OK, "invalidate_source_tiles completed with error: %s", done.message)
}

// Reads the pixels of the last frame. The image is from `allocator`; free it
// with `readback_image_destroy`.
@(private, require_results)
c_map_host_read_image :: proc(self: ^C_Map_Host, allocator := context.allocator) -> Readback_Image {
	diag := DIAG_EMPTY
	comp, rx := completion_channel(On_Readback_Done_Result, on_readback_done, on_readback_done_result_destroy)
	defer support.receiver_destroy(&rx)
	st := maplibre_native_c._export_mln_map_read_texture(self.map_, &comp, &diag)
	fmt.assertf(st == .OK, "mln_map_read_texture failed: %s", diag_str(&diag))
	done, ok := support.receiver_recv(rx)
	defer on_readback_done_result_destroy(&done)
	assert(ok, "read_texture completion")
	fmt.assertf(done.status == .OK, "read_texture completed with error %d", i32(done.status))
	image, has_image := done.image.?
	assert(has_image, "readback image")
	image.rgba = slice.clone_to_dynamic(image.rgba[:], allocator)
	return image
}

// The features drawn at the screen point (`x`, `y`) that match `filter_json`.
// Returns memory from `allocator`: free each feature with
// `queried_feature_destroy`, then the array.
@(private, require_results)
c_map_host_query_point :: proc(
	self: ^C_Map_Host,
	x, y: f64,
	filter_json: Maybe(string),
	allocator := context.allocator,
) -> [dynamic]Queried_Feature {
	diag := DIAG_EMPTY
	geom := maplibre_native_c.mln_rendered_query_geometry {
		size = u32(size_of(maplibre_native_c.mln_rendered_query_geometry)),
		type = .POINT,
		data = {point = {x, y}},
	}
	filter: maplibre_native_c.mln_buffer_view
	if text, ok := filter_json.?; ok {
		filter = view_from_str(text)
	}
	opts := maplibre_native_c.mln_rendered_feature_query_options {
		size           = u32(size_of(maplibre_native_c.mln_rendered_feature_query_options)),
		fields         = {},
		layer_ids      = nil,
		layer_id_count = 0,
		filter         = filter,
	}
	comp, rx := completion_channel(On_Query_Done_Result, on_query_done, on_query_done_result_destroy)
	defer support.receiver_destroy(&rx)
	st := maplibre_native_c._export_mln_map_query_rendered_features(self.map_, &geom, &opts, &comp, &diag)
	fmt.assertf(st == .OK, "query_rendered_features failed: %s", diag_str(&diag))
	done, ok := support.receiver_recv(rx)
	defer on_query_done_result_destroy(&done)
	assert(ok, "query completion")
	fmt.assertf(done.status == .OK, "query completed with error %d", i32(done.status))
	features := make([dynamic]Queried_Feature, 0, len(done.features), allocator)
	for feature in done.features {
		append(
			&features,
			Queried_Feature {
				layer_id = strings.clone(feature.layer_id, allocator),
				source_id = strings.clone(feature.source_id, allocator),
				feature_json = strings.clone(feature.feature_json, allocator),
			},
		)
	}
	return features
}

// Releases the map, then its runtime, waiting for each.
@(private)
c_map_host_destroy :: proc(self: ^C_Map_Host) {
	host := self^
	self^ = {}
	diag := DIAG_EMPTY
	if u64(host.map_) != maplibre_native_c.MLN_HANDLE_NULL {
		comp, rx := completion_channel(On_Status_Done_Result, on_status_done, on_status_done_result_destroy)
		defer support.receiver_destroy(&rx)
		if maplibre_native_c._export_mln_map_release(host.map_, &comp, &diag) == .OK {
			done, _ := support.receiver_recv(rx)
			on_status_done_result_destroy(&done)
		}
	}
	if u64(host.runtime) != maplibre_native_c.MLN_HANDLE_NULL {
		comp, rx := completion_channel(On_Status_Done_Result, on_status_done, on_status_done_result_destroy)
		defer support.receiver_destroy(&rx)
		if maplibre_native_c._export_mln_runtime_release(host.runtime, &comp, &diag) == .OK {
			done, _ := support.receiver_recv(rx)
			on_status_done_result_destroy(&done)
		}
	}
}

// The harness frees what it is given exactly once, shown by calls that need no
// map.

// Counts its drops, as a plugin of every kind.
@(private = "file")
Counted_Plugin :: struct {
	dropped: ^int,
}

@(private = "file")
counted_plugin_destroy :: proc(plugin: ^Counted_Plugin) {
	plugin.dropped^ += 1
}

@(test)
port__common__a_refused_plugin_is_dropped_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The null handle: the library refuses the call before the entry point runs.
	builder: Registry_Builder

	layers, expressions, projections, members: int
	Instance :: struct {}
	Tile_Resources :: struct {}
	layer_type := mln_plugin.Layer_Plugin_Type(Counted_Plugin, Instance, Tile_Resources) {
		destroy = counted_plugin_destroy,
	}
	err := registry_builder_register_layer(&builder, Counted_Plugin{&layers}, &layer_type)
	testing.expect(t, err != nil)
	testing.expect_value(t, layers, 1)
	expression_type := mln_plugin.Expression_Plugin_Type(Counted_Plugin) {
		destroy = counted_plugin_destroy,
	}
	err = registry_builder_register_expression(&builder, Counted_Plugin{&expressions}, &expression_type)
	testing.expect(t, err != nil)
	testing.expect_value(t, expressions, 1)
	projection_type := mln_plugin.Projection_Plugin_Type(Counted_Plugin) {
		destroy = counted_plugin_destroy,
	}
	err = registry_builder_register_projection(&builder, Counted_Plugin{&projections}, &projection_type)
	testing.expect(t, err != nil)
	testing.expect_value(t, projections, 1)
	member_type := mln_plugin.Style_Member_Type(Counted_Plugin) {
		destroy = counted_plugin_destroy,
	}
	err = registry_builder_register_member(&builder, Counted_Plugin{&members}, &member_type)
	testing.expect(t, err != nil)
	testing.expect_value(t, members, 1)
}

// A source plugin that records what the trampolines pass it.
@(private = "file")
Recording_Source :: struct {
	using source_plugin: mln_plugin.Source_Plugin,
	t:                   ^testing.T,
	fetches:             int,
	cancels:             int,
	dropped:             int,
}

@(private = "file", rodata)
recording_source_vtable := mln_plugin.Source_Plugin_VTable {
	options = proc(plugin: ^mln_plugin.Source_Plugin) -> mln_plugin.Source_Type_Options {
		return {
			name = "org.maplibre.test-recording",
			kind = mln_plugin.Raster_Dem_Source_Options{encoding = .Terrarium},
		}
	},
	fetch_tile = proc(
		plugin: ^mln_plugin.Source_Plugin,
		info: mln_plugin.Tile_Fetch_Info,
		request: ^mln_plugin.Tile_Request,
	) {
		self := container_of(plugin, Recording_Source, "source_plugin")
		self.fetches += 1
		testing.expect_value(self.t, info.source_id, "src")
		testing.expect_value(self.t, info.options_json, "{}")
		testing.expect_value(self.t, info.tile_id, mln_plugin.Canonical_Tile_Id{3, 1, 2})
		testing.expect_value(self.t, info.necessity, mln_plugin.Tile_Necessity.Optional)
		testing.expect_value(self.t, info.projection_name, "mercator")
		testing.expect_value(self.t, info.tile_bounds, mln_plugin.Crs_Bounds{{-1, -2}, {3, 4}})
		mln_plugin.tile_request_destroy(request)
	},
	cancel_tile = proc(plugin: ^mln_plugin.Source_Plugin, info: mln_plugin.Tile_Cancel_Info) {
		self := container_of(plugin, Recording_Source, "source_plugin")
		self.cancels += 1
		testing.expect_value(self.t, info.source_id, "src")
		testing.expect_value(self.t, info.options_json, "{}")
		testing.expect_value(self.t, info.tile_id, mln_plugin.Canonical_Tile_Id{3, 1, 2})
	},
	destroy = proc(plugin: ^mln_plugin.Source_Plugin) {
		container_of(plugin, Recording_Source, "source_plugin").dropped += 1
	},
}

@(test)
port__common__a_source_plugin_is_called_and_dropped_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The library refuses the null builder: the caller still owns the plugin.
	refused := Recording_Source {
		source_plugin = {vtable = &recording_source_vtable},
		t = t,
	}
	builder: Registry_Builder
	err := registry_builder_register_source(&builder, &refused.source_plugin)
	testing.expect(t, err != nil)
	testing.expect_value(t, refused.dropped, 1)

	taken := Recording_Source {
		source_plugin = {vtable = &recording_source_vtable},
		t = t,
	}
	fetch_info := maplibre_native_c.mln_plugin_tile_fetch_info {
		size            = u32(size_of(maplibre_native_c.mln_plugin_tile_fetch_info)),
		source_id       = view_from_str("src"),
		options_json    = view_from_str("{}"),
		tile_id         = {3, 1, 2},
		necessity       = .OPTIONAL,
		projection_name = view_from_str("mercator"),
		tile_bounds     = {{-1, -2}, {3, 4}},
	}
	source_fetch_trampoline(&taken.source_plugin, &fetch_info, 0)
	testing.expect_value(t, taken.fetches, 1)
	source_fetch_trampoline(nil, &fetch_info, 0)
	source_fetch_trampoline(&taken.source_plugin, nil, 0)
	testing.expect_value(t, taken.fetches, 1)
	cancel_info := maplibre_native_c.mln_plugin_tile_cancel_info {
		size         = u32(size_of(maplibre_native_c.mln_plugin_tile_cancel_info)),
		source_id    = view_from_str("src"),
		options_json = view_from_str("{}"),
		tile_id      = {3, 1, 2},
	}
	source_cancel_trampoline(&taken.source_plugin, &cancel_info)
	source_cancel_trampoline(&taken.source_plugin, nil)
	testing.expect_value(t, taken.cancels, 1)
	testing.expect_value(t, taken.dropped, 0)
	source_release_trampoline(&taken.source_plugin)
	source_release_trampoline(nil)
	testing.expect_value(t, taken.dropped, 1)
}

@(test)
port__common__a_completion_sends_its_result_and_drops_its_sender :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		comp, rx := completion_channel(On_Status_Done_Result, on_status_done, on_status_done_result_destroy)
		defer support.receiver_destroy(&rx)
		result := maplibre_native_c.mln_completion_result {
			status     = .NATIVE_ERROR,
			diagnostic = view_from_str("no device"),
		}
		comp.callback(comp.user_data, &result)
		comp.release_user_data(comp.user_data)
		done, ok := support.receiver_recv(rx)
		defer on_status_done_result_destroy(&done)
		testing.expect(t, ok)
		testing.expect_value(t, done.status, maplibre_native_c.mln_status.NATIVE_ERROR)
		testing.expect_value(t, done.message, "no device")
		// The library released the only sender.
		_, ok = support.receiver_recv(rx)
		testing.expect(t, !ok)
	}
	{
		comp, rx := completion_channel(On_Query_Done_Result, on_query_done, on_query_done_result_destroy)
		defer support.receiver_destroy(&rx)
		features := [2]maplibre_native_c.mln_rendered_feature {
			{feature = view_from_str("{}"), layer_id = view_from_str("roads"), source_id = view_from_str("osm")},
			{},
		}
		result := maplibre_native_c.mln_completion_result {
			value_size  = u32(size_of(maplibre_native_c.mln_rendered_feature)),
			value       = &features,
			value_count = len(features),
		}
		comp.callback(comp.user_data, &result)
		comp.release_user_data(comp.user_data)
		done, ok := support.receiver_recv(rx)
		defer on_query_done_result_destroy(&done)
		testing.expect(t, ok)
		testing.expect_value(t, done.status, maplibre_native_c.mln_status.OK)
		if testing.expect_value(t, len(done.features), 2) {
			testing.expect_value(t, done.features[0], Queried_Feature{"roads", "osm", "{}"})
			testing.expect_value(t, done.features[1], Queried_Feature{})
		}
	}
	{
		comp, rx := completion_channel(On_Readback_Done_Result, on_readback_done, on_readback_done_result_destroy)
		defer support.receiver_destroy(&rx)
		pixels := [12]u8{0, 1, 2, 3, 0xff, 0xff, 4, 5, 6, 7, 0xff, 0xff}
		readback := maplibre_native_c.mln_texture_readback_result {
			data = view_from_str(string(pixels[:])),
			info = {width = 1, height = 2, stride = 6, byte_length = len(pixels)},
		}
		result := maplibre_native_c.mln_completion_result {
			value_size  = u32(size_of(maplibre_native_c.mln_texture_readback_result)),
			value       = &readback,
			value_count = 1,
		}
		comp.callback(comp.user_data, &result)
		comp.release_user_data(comp.user_data)
		done, ok := support.receiver_recv(rx)
		defer on_readback_done_result_destroy(&done)
		testing.expect(t, ok)
		testing.expect_value(t, done.status, maplibre_native_c.mln_status.OK)
		if image, has_image := &done.image.?; testing.expect(t, has_image) {
			testing.expect_value(t, image.width, 1)
			testing.expect_value(t, image.height, 2)
			testing.expect_value(t, image.stride, 6)
			testing.expect_value(t, readback_image_pixel(image, 0, 1), [4]u8{4, 5, 6, 7})
		}
	}
	{
		// A result nobody receives is dropped with the channel.
		comp, rx := completion_channel(On_Status_Done_Result, on_status_done, on_status_done_result_destroy)
		support.receiver_destroy(&rx)
		result := maplibre_native_c.mln_completion_result {
			diagnostic = view_from_str("late"),
		}
		comp.callback(comp.user_data, &result)
		comp.release_user_data(comp.user_data)
	}
}
