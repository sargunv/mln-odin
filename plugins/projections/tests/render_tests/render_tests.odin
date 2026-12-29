#+test
#+private file
// The projection plugins' render tests (render-tests/), which expect the same
// images on every backend, through tools/render_test's runner with the built-in
// types and the plugins.
package mln_plugins_projections_tests_render_tests

import "core:strings"
import "core:testing"
import "core:time"

import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_projections "mln:plugins/projections"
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
		mln_engine.registry_builder_add_projection_plugin(
			builder,
			mln_projections.epsg3413_plugin_make(),
			&mln_projections.epsg3413_plugin_type,
		) or_return
		mln_engine.registry_builder_add_projection_plugin(
			builder,
			mln_projections.Epsg4326_Plugin{},
			&mln_projections.epsg4326_plugin_type,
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
	// Where render-tests/ is, and where the report goes.
	built, tmp := testkit.crate_file("crates/plugins/projections", ""), testkit.temp_dir(t)
	testing.expectf(
		t,
		render_test.crate_tests_pass(built, tmp, name, tile_worker_codec, {call = register}),
		"projections render tests failed (tile_worker_codec=%d)",
		tile_worker_codec,
		loc = loc,
	)
}

@(test)
render_tests :: proc(t: ^testing.T) {
	testkit.begin(t, RENDER_TIMEOUT)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	run(t, "projections_render_tests", 0)
}

@(test)
render_tests_through_the_codec :: proc(t: ^testing.T) {
	testkit.begin(t, RENDER_TIMEOUT)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	run(t, "projections_render_tests_through_the_codec", 2)
}

// A registration that fails ends the run, so `register` answers with the error
// of whichever type is registered already, after it registered those before it.
@(test)
port__render_tests__register_reports_a_projection_that_is_registered_already :: proc(t: ^testing.T) {
	testkit.begin(t)
	both := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&both)
	testing.expect_value(t, register(nil, &both), nil)
	testing.expect_value(t, register(nil, &both), "AlreadyExists: projection 'EPSG:3413' is already registered")

	epsg4326 := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&epsg4326)
	err := mln_engine.registry_builder_add_projection_plugin(
		&epsg4326,
		mln_projections.Epsg4326_Plugin{},
		&mln_projections.epsg4326_plugin_type,
	)
	testing.expect(t, err == nil)
	testing.expect_value(t, register(nil, &epsg4326), "AlreadyExists: projection 'EPSG:4326' is already registered")
	err = mln_engine.registry_builder_add_projection_plugin(
		&epsg4326,
		mln_projections.epsg3413_plugin_make(),
		&mln_projections.epsg3413_plugin_type,
	)
	testing.expect(t, err != nil, "EPSG:3413 is registered before EPSG:4326 fails")
}
