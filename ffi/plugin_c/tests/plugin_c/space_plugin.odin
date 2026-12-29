#+test
#+private file
package mln_ffi_plugin_c_tests_plugin_c

// `mln_space`'s render tests over the C Plugin ABI.

import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"
import maplibre_native_c "mln:ffi/c"
import mln_plugin_c "mln:ffi/plugin_c"
import mln_plugin "mln:plugin_sdk"
import mln_space "mln:plugins/space"
import "mln:support"
import "mln:support/testkit"
import render_test "mln:tools/render_test"

@(test)
space_plugin__space_layers_render_through_the_plugin_abi :: proc(t: ^testing.T) {
	testkit.begin(t, 15 * time.Minute)
	if !testkit.require_metal(t, has_metal_device()) do return
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()

	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "registry builder")
	defer registry_builder_destroy(&builder)
	load_err := registry_builder_load_plugin(
		&builder,
		proc(registrar: ^mln_plugin_c.Plugin_Registrar) -> mln_plugin.Error {
			return mln_space.register(&registrar.plugin_registrar)
		},
	)
	expect_ok(load_err, "register space plugin")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	defer registry_destroy(&registry)
	extracted, resolved := maplibre_native_c.extract_registry(u64(registry.raw))
	assert(resolved, "resolve registry handle")
	defer maplibre_native_c.extracted_registry_destroy(&extracted)

	manifest := testkit.crate_file("crates/plugins/space", "render-tests/manifest.json")
	// Goes when the test ends.
	output_dir := render_test.test_output_dir(testkit.temp_dir(t), context.temp_allocator)
	output, _ := os.join_path({output_dir, "render_tests_space_abi"}, context.temp_allocator)
	arguments := render_test.arguments_make(manifest, output)
	defer render_test.arguments_destroy(&arguments)
	summary, run_err := render_test.run(
		&arguments,
		render_test.factory(maplibre_native_c.extracted_registry_registry(&extracted)),
	)
	defer render_test.run_result_destroy(&summary)
	if message, failed := run_err.?; failed {
		fmt.panicf("render-test run: %s", message)
	}
	testing.expect(t, len(summary.results) != 0)
	unexpected := make([dynamic]render_test.Test_Result, context.temp_allocator)
	for &result in summary.results {
		if render_test.test_result_unexpected(&result) {
			append(&unexpected, result)
		}
	}
	testing.expectf(t, render_test.run_result_passed(&summary), "%v", unexpected)
}
