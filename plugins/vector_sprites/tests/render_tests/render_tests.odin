#+test
#+private file
// The plugin's render tests (render-tests/), run both on the map's thread pool
// (`tile_worker_codec = 0`) and through the worker codec (`tile_worker_codec = 2`).
package mln_plugins_vector_sprites_tests_render_tests

import "core:strings"
import "core:testing"
import "core:time"

import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_vector_sprites "mln:plugins/vector_sprites"
import "mln:support"
import "mln:support/testkit"
import render_test "mln:tools/render_test"

// How long one run of the suite may take.
RENDER_TIMEOUT :: 15 * time.Minute

// Whether this machine has the device that the tests render on
// (`render_test.harness_device`): only a machine without one skips them, and a device
// that fails otherwise fails them.
has_device :: proc() -> bool {
	device, err := render_test.harness_device()
	if err != nil {
		return !testkit.device_missing(err.message)
	}
	mln_engine.target_device_destroy(&device)
	return true
}

// Adds the types that the suite draws with; returns the text of the error, in
// temp memory.
register :: proc(env: rawptr, builder: ^mln_engine.Registry_Builder) -> Maybe(string) {
	// For the tests of `font` sprites.
	mln_engine.registry_builder_enable_experimental_style(builder)
	err := mln_vector_sprites.register(&builder.plugin_registrar)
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
	built, tmp := testkit.crate_file("crates/plugins/vector-sprites", ""), testkit.temp_dir(t)
	testing.expectf(
		t,
		render_test.crate_tests_pass(built, tmp, name, tile_worker_codec, {call = register}),
		"vector sprites render tests failed (tile_worker_codec=%d)",
		tile_worker_codec,
		loc = loc,
	)
}

@(test)
vector_icons :: proc(t: ^testing.T) {
	testkit.begin(t, RENDER_TIMEOUT)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_device(t, has_device()) do return
	run(t, "vector_icons", 0)
}

@(test)
vector_icons_with_tile_workers :: proc(t: ^testing.T) {
	testkit.begin(t, RENDER_TIMEOUT)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_device(t, has_device()) do return
	run(t, "vector_icons_workers", 2)
}
