#+test
#+private file
// The layer plugins' render tests (render-tests/), which expect the same images
// on every backend, through tools/render_test's runner with the built-in types
// and both plugins.
package mln_plugins_debug_overlays_tests_render_tests

import "core:strings"
import "core:testing"
import "core:time"

import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_debug_overlays "mln:plugins/debug_overlays"
import "mln:support"
import "mln:support/testkit"
import render_test "mln:tools/render_test"

// How long one run of the suite may take.
RENDER_TIMEOUT :: 15 * time.Minute

// The text of the error with which the Metal backend's device fails on a
// machine that has none.
NO_METAL_DEVICE :: "No Metal device"

// Whether this machine has a Metal device: the tests render nothing without
// one, and only that skips them. A device that fails otherwise fails the tests
// that need it, as the runner reports them.
has_metal_device :: proc() -> bool {
	device, err := mln_engine.target_device_with_backend(.Metal, mln_engine.DEVICE_OPTIONS_DEFAULT)
	if err != nil {
		return err.message != NO_METAL_DEVICE
	}
	mln_engine.target_device_destroy(&device)
	return true
}

// Adds the types that the suite draws with; returns the text of the error, in
// temp memory.
register :: proc(env: rawptr, builder: ^mln_engine.Registry_Builder) -> Maybe(string) {
	add :: proc(builder: ^mln_engine.Registry_Builder) -> (err: mln_plugin.Error) {
		mln_engine.registry_builder_add_layer_plugin(
			builder,
			mln_debug_overlays.Collision_Boxes_Plugin{},
			&mln_debug_overlays.collision_boxes_plugin_type,
		) or_return
		mln_engine.registry_builder_add_layer_plugin(
			builder,
			mln_debug_overlays.Tile_Boundaries_Plugin{},
			&mln_debug_overlays.tile_boundaries_plugin_type,
		) or_return
		return nil
	}
	err := add(builder)
	if err == nil {
		return nil
	}
	// In temp memory.
	b := strings.builder_make(context.temp_allocator)
	mln_plugin.error_format(&b, err)
	return strings.to_string(b)
}

run :: proc(t: ^testing.T, name: string, tile_worker_codec: int, loc := #caller_location) {
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	// Where render-tests/ is, and where the report goes.
	built, tmp := testkit.crate_file("crates/plugins/debug-overlays", ""), testkit.temp_dir(t)
	testing.expectf(
		t,
		render_test.crate_tests_pass(built, tmp, name, tile_worker_codec, {call = register}),
		"debug-overlays render tests failed (tile_worker_codec=%d)",
		tile_worker_codec,
		loc = loc,
	)
}

@(test)
render_tests :: proc(t: ^testing.T) {
	testkit.begin(t, RENDER_TIMEOUT)
	if !testkit.require_metal(t, has_metal_device()) do return
	run(t, "debug_overlays_render_tests", 0)
}

@(test)
render_tests_through_the_codec :: proc(t: ^testing.T) {
	testkit.begin(t, RENDER_TIMEOUT)
	if !testkit.require_metal(t, has_metal_device()) do return
	run(t, "debug_overlays_render_tests_through_the_codec", 2)
}

// A registration that fails ends the run, so `register` answers with the first
// error.
@(test)
port__render_tests__register_reports_a_type_that_is_registered_already :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	testing.expect_value(t, register(nil, &builder), nil)
	testing.expect_value(
		t,
		register(nil, &builder),
		"AlreadyExists: layer type 'org.maplibre.mlnrs.plugin.collision-boxes' is already registered",
	)
}
