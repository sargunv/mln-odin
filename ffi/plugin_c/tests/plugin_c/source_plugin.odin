#+test
#+private file
package mln_ffi_plugin_c_tests_plugin_c

// End-to-end validation of unified asynchronous `Source_Plugin`,
// `Tile_Request`, map invalidation, and `mln_delivery_queue` built purely on
// the C Plugin ABI (`mln_plugin` and `libmaplibre_native_c`).
//
// The library frees a plugin on whichever thread lets go of it last, so a
// plugin's box and what it shares with its test are from
// `support.process_allocator()`.

import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import maplibre_native_c "mln:ffi/c"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

FULL_TILE_GEOJSON_TEMPLATE :: `{
  "type": "FeatureCollection",
  "features": [
    {
      "type": "Feature",
      "properties": { "tag": "__TAG__", "color": "__COLOR__" },
      "geometry": {
        "type": "Polygon",
        "coordinates": [[
          [-170.0, -80.0],
          [ 170.0, -80.0],
          [ 170.0,  80.0],
          [-170.0,  80.0],
          [-170.0, -80.0]
        ]]
      }
    }
  ]
}`

// Returns temp memory.
full_tile_geojson :: proc(tag, color: string) -> string {
	tagged, _ := strings.replace_all(FULL_TILE_GEOJSON_TEMPLATE, "__TAG__", tag, context.temp_allocator)
	colored, _ := strings.replace_all(tagged, "__COLOR__", color, context.temp_allocator)
	return colored
}

// Returns temp memory.
fill_style :: proc(source_type, extra_source_fields: string) -> string {
	return strings.concatenate(
		{
			`{
  "version": 8,
  "center": [0, 0],
  "zoom": 0,
  "sources": {
    "dyn-src": {
      "type": "`,
			source_type,
			`"`,
			extra_source_fields,
			`
    }
  },
  "layers": [
    {
      "id": "bg",
      "type": "background",
      "paint": { "background-color": "#404040" }
    },
    {
      "id": "dyn-fill",
      "type": "fill",
      "source": "dyn-src",
      "paint": {
        "fill-color": ["get", "color"],
        "fill-opacity": 1.0
      }
    }
  ]
}`,
		},
		context.temp_allocator,
	)
}

// Crosses threads.
Shared_Usize :: struct {
	using arc: support.Arc,
	usize:     int, // atomic
}

shared_usize_create :: proc(value: int) -> ^Shared_Usize {
	return support.arc_create(Shared_Usize{usize = value}, support.process_allocator())
}

shared_usize_load :: proc(self: ^Shared_Usize) -> int {
	return sync.atomic_load_explicit(&self.usize, .Acquire)
}

shared_usize_store :: proc(self: ^Shared_Usize, value: int) {
	sync.atomic_store_explicit(&self.usize, value, .Release)
}

shared_usize_increment :: proc(self: ^Shared_Usize) {
	sync.atomic_add_explicit(&self.usize, 1, .Acq_Rel)
}

// Crosses threads.
Shared_Bool :: struct {
	using arc: support.Arc,
	set:       bool, // atomic
}

shared_bool_create :: proc(value: bool) -> ^Shared_Bool {
	return support.arc_create(Shared_Bool{set = value}, support.process_allocator())
}

shared_bool_load :: proc(self: ^Shared_Bool) -> bool {
	return sync.atomic_load_explicit(&self.set, .Acquire)
}

shared_bool_store :: proc(self: ^Shared_Bool, value: bool) {
	sync.atomic_store_explicit(&self.set, value, .Release)
}

// Signals its receiver when the plugin that owns it is destroyed. The library
// releases a plugin once its last owner lets go, on whichever thread that
// is, so the release can land after the host's own release calls return: a
// test waits on the receiver rather than reading a flag.
Destroy_Signal :: struct {
	destroyed: support.Sender(struct {}), // Owned.
}

destroy_signal_destroy :: proc(self: ^Destroy_Signal) {
	support.sender_send(self.destroyed)
	support.sender_destroy(&self.destroyed)
}

watch_destroy :: proc() -> (Destroy_Signal, support.Receiver(struct {})) {
	sender, receiver := support.channel_make(struct {}, nil, support.process_allocator())
	return {sender}, receiver
}

// Whether a pixel shows the background, `#404040`.
is_gray :: proc(pixel: [4]u8) -> bool {
	r, g, b := pixel.r, pixel.g, pixel.b
	return 40 <= r && r <= 90 && 40 <= g && g <= 90 && 40 <= b && b <= 90
}

read_pixel :: proc(host: ^C_Map_Host, x, y: u32) -> [4]u8 {
	image := c_map_host_read_image(host)
	defer readback_image_destroy(&image)
	return readback_image_pixel(&image, x, y)
}

// ---------------------------------------------------------------------------
// 1. Direct synchronous GeoJSON delivery + feature query + release_user_data
// ---------------------------------------------------------------------------

// Crosses threads.
Direct_Geo_Json_Source :: struct {
	source_plugin:     mln_plugin.Source_Plugin,
	fetches:           ^Shared_Usize, // Strong.
	saw_custom_option: ^Shared_Bool, // Strong.
	destroy_signal:    Destroy_Signal,
}

@(rodata)
direct_geo_json_source_vtable := mln_plugin.Source_Plugin_VTable {
	options = direct_geo_json_source_options,
	fetch_tile = direct_geo_json_source_fetch_tile,
	destroy = proc(plugin: ^mln_plugin.Source_Plugin) {
		self := container_of(plugin, Direct_Geo_Json_Source, "source_plugin")
		direct_geo_json_source_destroy(self)
		free(self, support.process_allocator())
	},
}

// Boxed, as `registry_builder_register_source` takes it over. Takes ownership
// of the references and the signal.
direct_geo_json_source_create :: proc(
	fetches: ^Shared_Usize,
	saw_custom_option: ^Shared_Bool,
	destroy_signal: Destroy_Signal,
) -> ^mln_plugin.Source_Plugin {
	self := new_clone(
		Direct_Geo_Json_Source {
			source_plugin = {vtable = &direct_geo_json_source_vtable},
			fetches = fetches,
			saw_custom_option = saw_custom_option,
			destroy_signal = destroy_signal,
		},
		support.process_allocator(),
	)
	return &self.source_plugin
}

direct_geo_json_source_destroy :: proc(self: ^Direct_Geo_Json_Source) {
	support.arc_release(self.fetches)
	support.arc_release(self.saw_custom_option)
	destroy_signal_destroy(&self.destroy_signal)
}

direct_geo_json_source_options :: proc(plugin: ^mln_plugin.Source_Plugin) -> mln_plugin.Source_Type_Options {
	options := mln_plugin.source_type_options_geometry("org.maplibre.test-direct-geojson")
	options.min_zoom = 0.0
	options.max_zoom = 4.0
	options.tile_size = 512
	options.attribution = "Test Direct Source"
	return options
}

direct_geo_json_source_fetch_tile :: proc(
	plugin: ^mln_plugin.Source_Plugin,
	info: mln_plugin.Tile_Fetch_Info,
	request: ^mln_plugin.Tile_Request,
) {
	self := container_of(plugin, Direct_Geo_Json_Source, "source_plugin")
	shared_usize_increment(self.fetches)
	if info.source_id == "dyn-src" && strings.contains(info.options_json, `"customMarker":"hello"`) {
		shared_bool_store(self.saw_custom_option, true)
	}
	json_ := full_tile_geojson("direct-v1", "#00ff00")
	times := mln_plugin.Tile_Times {
		modified_unix_ms = 1_700_000_000_000,
		expires_unix_ms  = nil,
	}
	err := mln_plugin.tile_request_deliver(request, mln_plugin.Tile_Response_Geo_Json{json = json_, times = times})
	assert(err == nil, "deliver geojson")
}

@(test)
source_plugin__direct_geojson_source_renders_queries_and_drops_cleanly :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	fetches := shared_usize_create(0)
	defer support.arc_release(fetches)
	saw_custom_option := shared_bool_create(false)
	defer support.arc_release(saw_custom_option)
	destroy_signal, destroyed := watch_destroy()
	defer support.receiver_destroy(&destroyed)

	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "RegistryBuilder::new")
	defer registry_builder_destroy(&builder)
	register_err := registry_builder_register_source(
		&builder,
		direct_geo_json_source_create(
			support.arc_clone(fetches),
			support.arc_clone(saw_custom_option),
			destroy_signal,
		),
	)
	expect_ok(register_err, "register_source")

	// Duplicate registration must fail with `.Already_Exists` and drop the rejected plugin immediately.
	dup_destroy_signal, dup_destroyed := watch_destroy()
	defer support.receiver_destroy(&dup_destroyed)
	dup_err := registry_builder_register_source(
		&builder,
		direct_geo_json_source_create(shared_usize_create(0), shared_bool_create(false), dup_destroy_signal),
	)
	if !testing.expect(t, dup_err != nil, "duplicate registration should fail") do return
	already_exists := dup_err.status == .Already_Exists
	testing.expectf(t, already_exists, "expected AlreadyExists, got %v", dup_err.status)
	_, dup_was_destroyed, _ := support.receiver_try_recv(dup_destroyed)
	testing.expect(t, dup_was_destroyed, "rejected plugin must be dropped immediately")

	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	defer registry_destroy(&registry)
	host := c_map_host_make(&registry, 128, 128)
	defer c_map_host_destroy(&host)
	c_map_host_set_style_json(&host, fill_style("org.maplibre.test-direct-geojson", `, "customMarker": "hello"`))
	c_map_host_render_still(&host)

	testing.expect(t, shared_usize_load(fetches) >= 1, "source must have served at least one tile")
	testing.expect(t, shared_bool_load(saw_custom_option), "options_json must preserve custom members")

	pixel := read_pixel(&host, 64, 64)
	testing.expectf(
		t,
		pixel.g > 200 && pixel.r < 40 && pixel.b < 40 && pixel.a > 200,
		"expected green center pixel, got %v",
		pixel,
	)

	hits := c_map_host_query_point(&host, 64.0, 64.0, nil)
	defer {
		support.destroy_list(&hits, queried_feature_destroy)
	}
	found := false
	for h in hits {
		if h.layer_id == "dyn-fill" && strings.contains(h.feature_json, "direct-v1") {
			found = true
			break
		}
	}
	testing.expectf(t, found, "expected dyn-fill feature with tag 'direct-v1', got %v", hits)

	_, was_destroyed, disconnected := support.receiver_try_recv(destroyed)
	testing.expect(t, !was_destroyed && !disconnected, "plugin must stay alive while registry and host exist")
	c_map_host_destroy(&host)
	registry_destroy(&registry)
	_, released := support.receiver_recv(destroyed)
	testing.expect(t, released, "release_user_data must drop plugin once all owners release")
}

// ---------------------------------------------------------------------------
// 2. Async worker-thread delivery + tile/region/clear invalidation
// ---------------------------------------------------------------------------

// The threads that deliver an `Async_Versioned_Source`'s tiles. Only the test
// holds a reference, so its release, once the plugin has dropped and starts no
// more of them, is what joins them. Crosses threads.
Shared_Threads :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	threads:   [dynamic]^thread.Thread, // guarded by mutex; Owned.
}

shared_threads_create :: proc() -> ^Shared_Threads {
	allocator := support.process_allocator()
	return support.arc_create(
		Shared_Threads{threads = make([dynamic]^thread.Thread, allocator)},
		proc(self: ^Shared_Threads) {
			shared_threads_join(self)
			delete(self.threads)
			self.threads = nil
		},
		allocator,
	)
}

shared_threads_join :: proc(self: ^Shared_Threads) {
	for {
		started: ^thread.Thread
		{
			sync.guard(&self.mutex)
			started = pop_safe(&self.threads) or_else nil
		}
		if started == nil {
			return
		}
		thread.join(started)
		thread.destroy(started)
	}
}

// Crosses threads.
Async_Versioned_Source :: struct {
	source_plugin:  mln_plugin.Source_Plugin,
	version:        ^Shared_Usize, // Strong.
	fetches:        ^Shared_Usize, // Strong.
	destroy_signal: Destroy_Signal,
	threads:        ^Shared_Threads, // Borrowed: valid until the plugin drops.
}

@(rodata)
async_versioned_source_vtable := mln_plugin.Source_Plugin_VTable {
	options = async_versioned_source_options,
	fetch_tile = async_versioned_source_fetch_tile,
	destroy = proc(plugin: ^mln_plugin.Source_Plugin) {
		self := container_of(plugin, Async_Versioned_Source, "source_plugin")
		async_versioned_source_destroy(self)
		free(self, support.process_allocator())
	},
}

async_versioned_source_destroy :: proc(self: ^Async_Versioned_Source) {
	support.arc_release(self.version)
	support.arc_release(self.fetches)
	destroy_signal_destroy(&self.destroy_signal)
}

async_versioned_source_options :: proc(plugin: ^mln_plugin.Source_Plugin) -> mln_plugin.Source_Type_Options {
	options := mln_plugin.source_type_options_geometry("org.maplibre.test-async-versioned")
	options.min_zoom = 0.0
	options.max_zoom = 2.0
	options.tile_size = 512
	return options
}

async_versioned_source_fetch_tile :: proc(
	plugin: ^mln_plugin.Source_Plugin,
	_info: mln_plugin.Tile_Fetch_Info,
	request: ^mln_plugin.Tile_Request,
) {
	Delivery :: struct {
		version: int,
		request: ^mln_plugin.Tile_Request, // Owned.
	}
	self := container_of(plugin, Async_Versioned_Source, "source_plugin")
	shared_usize_increment(self.fetches)
	version := shared_usize_load(self.version)
	sync.guard(&self.threads.mutex)
	started := thread.create_and_start_with_poly_data(
	Delivery{version, request},
	proc(delivery: Delivery) {
		// A worker that delivers can be the last to let go of the plugin, and
		// then drops it.
		defer support.run_thread_destructors()
		switch delivery.version {
		case 1:
			json_ := full_tile_geojson("ver-1", "#00ff00")
			err := mln_plugin.tile_request_deliver(delivery.request, mln_plugin.Tile_Response_Geo_Json{json = json_})
			assert(err == nil, "deliver v1")
		case 2:
			json_ := full_tile_geojson("ver-2", "#0000ff")
			err := mln_plugin.tile_request_deliver(delivery.request, mln_plugin.Tile_Response_Geo_Json{json = json_})
			assert(err == nil, "deliver v2")
		case 3:
			json_ := full_tile_geojson("ver-3", "#ff0000")
			err := mln_plugin.tile_request_deliver(delivery.request, mln_plugin.Tile_Response_Geo_Json{json = json_})
			assert(err == nil, "deliver v3")
		case:
			err := mln_plugin.tile_request_deliver(delivery.request, mln_plugin.Tile_Response_Empty{})
			assert(err == nil, "deliver empty")
		}
	},
	)
	assert(started != nil, "failed to spawn thread")
	append(&self.threads.threads, started)
}

@(test)
source_plugin__async_worker_thread_source_delivers_and_invalidates :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	version := shared_usize_create(1)
	defer support.arc_release(version)
	fetches := shared_usize_create(0)
	defer support.arc_release(fetches)
	destroy_signal, destroyed := watch_destroy()
	defer support.receiver_destroy(&destroyed)
	threads := shared_threads_create()
	// Joins them.
	defer support.arc_release(threads)

	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "RegistryBuilder::new")
	defer registry_builder_destroy(&builder)
	plugin := new_clone(
		Async_Versioned_Source {
			source_plugin = {vtable = &async_versioned_source_vtable},
			version = support.arc_clone(version),
			fetches = support.arc_clone(fetches),
			destroy_signal = destroy_signal,
			threads = threads,
		},
		support.process_allocator(),
	)
	register_err := registry_builder_register_source(&builder, &plugin.source_plugin)
	expect_ok(register_err, "register_source")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	defer registry_destroy(&registry)

	host := c_map_host_make(&registry, 128, 128)
	defer c_map_host_destroy(&host)
	c_map_host_set_style_json(&host, fill_style("org.maplibre.test-async-versioned", ""))

	// Version 1: green fill delivered asynchronously on a worker thread.
	c_map_host_render_still(&host)
	pixel := read_pixel(&host, 64, 64)
	testing.expectf(t, pixel.g > 200 && pixel.r < 40 && pixel.b < 40, "v1 expected green, got %v", pixel)

	// Invalidate tile 0/0/0 -> version 2: blue fill.
	fetches_before_tile := shared_usize_load(fetches)
	shared_usize_store(version, 2)
	c_map_host_invalidate_source_tile(&host, "dyn-src", mln_plugin.Canonical_Tile_Id{0, 0, 0})
	c_map_host_render_still(&host)
	testing.expect(t, shared_usize_load(fetches) > fetches_before_tile, "invalidate_source_tile must trigger refetch")
	pixel = read_pixel(&host, 64, 64)
	testing.expectf(t, pixel.b > 200 && pixel.r < 40 && pixel.g < 40, "v2 expected blue, got %v", pixel)

	// Invalidate region -> version 3: red fill.
	fetches_before_region := shared_usize_load(fetches)
	shared_usize_store(version, 3)
	c_map_host_invalidate_source_region(
		&host,
		"dyn-src",
		{southwest = mln_plugin.Lat_Lng{-20.0, -20.0}, northeast = mln_plugin.Lat_Lng{20.0, 20.0}},
	)
	c_map_host_render_still(&host)
	testing.expect(
		t,
		shared_usize_load(fetches) > fetches_before_region,
		"invalidate_source_region must trigger refetch",
	)
	pixel = read_pixel(&host, 64, 64)
	testing.expectf(t, pixel.r > 200 && pixel.g < 40 && pixel.b < 40, "v3 expected red, got %v", pixel)

	// Clear all tiles -> version 4: empty tile reveals background gray (#404040).
	fetches_before_clear := shared_usize_load(fetches)
	shared_usize_store(version, 4)
	c_map_host_clear_source_tiles(&host, "dyn-src")
	c_map_host_render_still(&host)
	testing.expect(t, shared_usize_load(fetches) > fetches_before_clear, "clear_source_tiles must trigger refetch")
	pixel = read_pixel(&host, 64, 64)
	testing.expectf(t, is_gray(pixel), "v4 expected gray background after empty tile, got %v", pixel)

	// A delivering worker thread can still hold the source when the render
	// that its answer finished returns, and then drops the plugin last.
	c_map_host_destroy(&host)
	registry_destroy(&registry)
	_, released := support.receiver_recv(destroyed)
	testing.expect(t, released, "async plugin must drop cleanly once owners release")
}

// ---------------------------------------------------------------------------
// 3. Delivery queue integration (fetch_tile + release_user_data on caller thread)
// ---------------------------------------------------------------------------

// Crosses threads.
Queued_Source :: struct {
	source_plugin:             mln_plugin.Source_Plugin,
	expected_thread:           int,
	fetches_on_queue_thread:   ^Shared_Usize, // Strong.
	cancels:                   ^Shared_Usize, // Strong.
	destroyed_on_queue_thread: ^Shared_Bool, // Strong.
	destroyed:                 ^Shared_Bool, // Strong.
}

@(rodata)
queued_source_vtable := mln_plugin.Source_Plugin_VTable {
	options = queued_source_options,
	fetch_tile = queued_source_fetch_tile,
	cancel_tile = queued_source_cancel_tile,
	destroy = proc(plugin: ^mln_plugin.Source_Plugin) {
		self := container_of(plugin, Queued_Source, "source_plugin")
		queued_source_destroy(self)
		free(self, support.process_allocator())
	},
}

queued_source_destroy :: proc(self: ^Queued_Source) {
	if sync.current_thread_id() == self.expected_thread {
		shared_bool_store(self.destroyed_on_queue_thread, true)
	}
	shared_bool_store(self.destroyed, true)
	support.arc_release(self.fetches_on_queue_thread)
	support.arc_release(self.cancels)
	support.arc_release(self.destroyed_on_queue_thread)
	support.arc_release(self.destroyed)
}

queued_source_options :: proc(plugin: ^mln_plugin.Source_Plugin) -> mln_plugin.Source_Type_Options {
	options := mln_plugin.source_type_options_geometry("org.maplibre.test-queued-source")
	options.min_zoom = 0.0
	options.max_zoom = 2.0
	options.tile_size = 512
	return options
}

queued_source_fetch_tile :: proc(
	plugin: ^mln_plugin.Source_Plugin,
	_info: mln_plugin.Tile_Fetch_Info,
	request: ^mln_plugin.Tile_Request,
) {
	self := container_of(plugin, Queued_Source, "source_plugin")
	if sync.current_thread_id() == self.expected_thread {
		shared_usize_increment(self.fetches_on_queue_thread)
	}
	json_ := full_tile_geojson("queued-v1", "#00ff00")
	err := mln_plugin.tile_request_deliver(request, mln_plugin.Tile_Response_Geo_Json{json = json_})
	assert(err == nil, "queued deliver geojson")
}

queued_source_cancel_tile :: proc(plugin: ^mln_plugin.Source_Plugin, _info: mln_plugin.Tile_Cancel_Info) {
	self := container_of(plugin, Queued_Source, "source_plugin")
	shared_usize_increment(self.cancels)
}

@(test)
source_plugin__delivery_queue_source_runs_callbacks_and_release_on_queue_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	queue_ := c_delivery_queue_make()
	defer c_delivery_queue_destroy(&queue_)
	expected_thread := sync.current_thread_id()
	fetches_on_queue_thread := shared_usize_create(0)
	defer support.arc_release(fetches_on_queue_thread)
	cancels := shared_usize_create(0)
	defer support.arc_release(cancels)
	destroyed_on_queue_thread := shared_bool_create(false)
	defer support.arc_release(destroyed_on_queue_thread)
	destroyed := shared_bool_create(false)
	defer support.arc_release(destroyed)

	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "RegistryBuilder::new")
	defer registry_builder_destroy(&builder)
	plugin := new_clone(
		Queued_Source {
			source_plugin = {vtable = &queued_source_vtable},
			expected_thread = expected_thread,
			fetches_on_queue_thread = support.arc_clone(fetches_on_queue_thread),
			cancels = support.arc_clone(cancels),
			destroyed_on_queue_thread = support.arc_clone(destroyed_on_queue_thread),
			destroyed = support.arc_clone(destroyed),
		},
		support.process_allocator(),
	)
	register_err := registry_builder_register_source_with_queue(&builder, &plugin.source_plugin, queue_.raw)
	expect_ok(register_err, "register_source_with_queue")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	defer registry_destroy(&registry)

	host := c_map_host_make(&registry, 128, 128)
	defer c_map_host_destroy(&host)
	c_map_host_set_style_json(&host, fill_style("org.maplibre.test-queued-source", ""))
	c_map_host_render_still_pumping(&host, &queue_)

	testing.expect(
		t,
		shared_usize_load(fetches_on_queue_thread) >= 1,
		"fetch_tile must run on the delivery queue thread",
	)
	pixel := read_pixel(&host, 64, 64)
	testing.expectf(t, pixel.g > 200 && pixel.r < 40 && pixel.b < 40, "expected green center pixel, got %v", pixel)

	c_map_host_destroy(&host)
	registry_destroy(&registry)

	c_delivery_queue_dispatch(&queue_)
	for !shared_bool_load(destroyed) {
		c_delivery_queue_wait_and_dispatch(&queue_)
	}
	testing.expect(
		t,
		shared_bool_load(destroyed_on_queue_thread),
		"release_user_data must drop Source_Plugin on the delivery queue thread",
	)
}

// ---------------------------------------------------------------------------
// 4. Malformed style-JSON standard override is rejected cleanly
// ---------------------------------------------------------------------------

@(test)
source_plugin__invalid_style_option_override_rejects_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	fetches := shared_usize_create(0)
	defer support.arc_release(fetches)
	destroy_signal, destroyed := watch_destroy()
	defer support.receiver_destroy(&destroyed)

	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "RegistryBuilder::new")
	defer registry_builder_destroy(&builder)
	register_err := registry_builder_register_source(
		&builder,
		direct_geo_json_source_create(support.arc_clone(fetches), shared_bool_create(false), destroy_signal),
	)
	expect_ok(register_err, "register_source")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	defer registry_destroy(&registry)

	host := c_map_host_make(&registry, 64, 64)
	defer c_map_host_destroy(&host)
	// Negative `minzoom` violates style validation; source should be omitted without crashing.
	c_map_host_set_style_json(&host, fill_style("org.maplibre.test-direct-geojson", `, "minzoom": -1`))
	c_map_host_render_still(&host)

	testing.expectf(
		t,
		shared_usize_load(fetches) == 0,
		"rejected source must not fetch tiles, fetched %d",
		shared_usize_load(fetches),
	)
	pixel := read_pixel(&host, 32, 32)
	testing.expectf(t, is_gray(pixel), "expected background gray pixel when source is rejected, got %v", pixel)

	c_map_host_destroy(&host)
	registry_destroy(&registry)
	_, released := support.receiver_recv(destroyed)
	testing.expect(t, released, "rejected source's plugin must drop once owners release")
}

// ---------------------------------------------------------------------------
// 5. Missing, failed, and dropped-unanswered Tile_Request handling
// ---------------------------------------------------------------------------

// Crosses threads.
Outcome_Source :: struct {
	source_plugin: mln_plugin.Source_Plugin,
	mode:          ^Shared_Usize, // Strong.
	fetches:       ^Shared_Usize, // Strong.
}

@(rodata)
outcome_source_vtable := mln_plugin.Source_Plugin_VTable {
	options = outcome_source_options,
	fetch_tile = outcome_source_fetch_tile,
	destroy = proc(plugin: ^mln_plugin.Source_Plugin) {
		self := container_of(plugin, Outcome_Source, "source_plugin")
		outcome_source_destroy(self)
		free(self, support.process_allocator())
	},
}

outcome_source_destroy :: proc(self: ^Outcome_Source) {
	support.arc_release(self.mode)
	support.arc_release(self.fetches)
}

outcome_source_options :: proc(plugin: ^mln_plugin.Source_Plugin) -> mln_plugin.Source_Type_Options {
	options := mln_plugin.source_type_options_geometry("org.maplibre.test-outcome-source")
	options.min_zoom = 0.0
	options.max_zoom = 2.0
	options.tile_size = 512
	return options
}

outcome_source_fetch_tile :: proc(
	plugin: ^mln_plugin.Source_Plugin,
	_info: mln_plugin.Tile_Fetch_Info,
	request: ^mln_plugin.Tile_Request,
) {
	self := container_of(plugin, Outcome_Source, "source_plugin")
	shared_usize_increment(self.fetches)
	switch shared_usize_load(self.mode) {
	case 0:
		err := mln_plugin.tile_request_deliver(request, mln_plugin.Tile_Response_Missing{})
		assert(err == nil, "deliver missing")
	case 1:
		err := mln_plugin.tile_request_deliver(
			request,
			mln_plugin.Tile_Response_Error{message = "synthetic failure", retrying = false},
		)
		assert(err == nil, "deliver error")
	case:
		mln_plugin.tile_request_destroy(request)
	}
}

@(test)
source_plugin__missing_failed_and_unanswered_tile_requests_complete_cleanly :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	mode := shared_usize_create(0)
	defer support.arc_release(mode)
	fetches := shared_usize_create(0)
	defer support.arc_release(fetches)

	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "RegistryBuilder::new")
	defer registry_builder_destroy(&builder)
	plugin := new_clone(
		Outcome_Source {
			source_plugin = {vtable = &outcome_source_vtable},
			mode = support.arc_clone(mode),
			fetches = support.arc_clone(fetches),
		},
		support.process_allocator(),
	)
	register_err := registry_builder_register_source(&builder, &plugin.source_plugin)
	expect_ok(register_err, "register_source")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	defer registry_destroy(&registry)

	host := c_map_host_make(&registry, 64, 64)
	defer c_map_host_destroy(&host)
	c_map_host_set_style_json(&host, fill_style("org.maplibre.test-outcome-source", ""))

	// Mode 0: deliver_missing completes the still render with the background layer.
	c_map_host_render_still(&host)
	count_0 := shared_usize_load(fetches)
	testing.expect(t, count_0 >= 1)
	pixel := read_pixel(&host, 32, 32)
	testing.expectf(t, is_gray(pixel), "expected background gray pixel after missing tile, got %v", pixel)

	// Mode 1: fail(retrying = false) propagates the failure message to still render.
	shared_usize_store(mode, 1)
	c_map_host_clear_source_tiles(&host, "dyn-src")
	status_1, msg_1 := c_map_host_try_render_still(&host)
	defer delete(msg_1)
	testing.expect_value(t, status_1, maplibre_native_c.mln_status.NATIVE_ERROR)
	testing.expectf(t, strings.contains(msg_1, "synthetic failure"), "expected failure message, got %q", msg_1)
	count_1 := shared_usize_load(fetches)
	testing.expect(t, count_1 > count_0)

	// Mode 2: drop Tile_Request unanswered (mln_handle_dispose) fails the tile load cleanly.
	shared_usize_store(mode, 2)
	c_map_host_clear_source_tiles(&host, "dyn-src")
	status_2, msg_2 := c_map_host_try_render_still(&host)
	defer delete(msg_2)
	testing.expect_value(t, status_2, maplibre_native_c.mln_status.NATIVE_ERROR)
	testing.expect(t, shared_usize_load(fetches) > count_1)
}
