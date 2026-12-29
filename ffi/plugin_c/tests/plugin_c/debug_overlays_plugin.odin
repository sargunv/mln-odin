#+test
#+private file
package mln_ffi_plugin_c_tests_plugin_c

// End-to-end validation of `mln_debug_overlays`' layer plugins over the C
// Plugin ABI (`mln_plugin_c`): runs
// `crates/plugins/debug-overlays/render-tests/manifest.json` with
// `tile_worker_codec = 0` and `tile_worker_codec = 2`, through the frame's
// collision shapes and a source's tiles as `libmaplibre_native_c` lends them.

import "core:fmt"
import "core:testing"
import "core:time"
import maplibre_native_c "mln:ffi/c"
import mln_debug_overlays "mln:plugins/debug_overlays"
import "mln:support"
import "mln:support/testkit"
import render_test "mln:tools/render_test"

run_render_suite :: proc(t: ^testing.T, tile_worker_codec: int) {
	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "registry builder")
	defer registry_builder_destroy(&builder)
	collision_err := registry_builder_register_layer(
		&builder,
		mln_debug_overlays.Collision_Boxes_Plugin{},
		&mln_debug_overlays.collision_boxes_plugin_type,
	)
	expect_ok(collision_err, "register collision boxes plugin")
	boundaries_err := registry_builder_register_layer(
		&builder,
		mln_debug_overlays.Tile_Boundaries_Plugin{},
		&mln_debug_overlays.tile_boundaries_plugin_type,
	)
	expect_ok(boundaries_err, "register tile boundaries plugin")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	defer registry_destroy(&registry)
	extracted, resolved := maplibre_native_c.extract_registry(u64(registry.raw))
	assert(resolved, "resolve registry handle")
	defer maplibre_native_c.extracted_registry_destroy(&extracted)

	manifest := testkit.crate_file("crates/plugins/debug-overlays", "render-tests/manifest.json")
	output, output_err := testkit.temp_dir_make()
	fmt.assertf(output_err == nil, "tempdir: %v", output_err)
	defer testkit.temp_dir_destroy(&output)
	arguments := render_test.arguments_make(manifest, output.path)
	defer render_test.arguments_destroy(&arguments)
	arguments.tile_worker_codec = tile_worker_codec
	summary, run_err := render_test.run(
		&arguments,
		render_test.factory(maplibre_native_c.extracted_registry_registry(&extracted)),
	)
	defer render_test.run_result_destroy(&summary)
	if message, failed := run_err.?; failed {
		fmt.panicf("render-test run: %s", message)
	}
	testing.expectf(
		t,
		render_test.run_result_passed(&summary),
		"C-ABI debug-overlays render tests failed (tile_worker_codec=%d): %v",
		tile_worker_codec,
		summary.statistics,
	)
	testing.expect(t, len(summary.results) != 0, "expected debug-overlays render tests to run")
}

@(test)
debug_overlays_plugin__debug_overlays_render_tests_via_c_plugin_abi :: proc(t: ^testing.T) {
	testkit.begin(t, 15 * time.Minute)
	if !testkit.require_metal(t, has_metal_device()) do return
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	for tile_worker_codec in ([2]int{0, 2}) {
		run_render_suite(t, tile_worker_codec)
	}
}
