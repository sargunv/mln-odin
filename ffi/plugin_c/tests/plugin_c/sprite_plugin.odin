#+test
#+private file
package mln_ffi_plugin_c_tests_plugin_c

// The `svg` sprite type of `mln:plugins/vector_sprites` over the C Plugin ABI
// (`mln_plugin_c`), on two of the render tests of `crates/plugins/vector-sprites`.

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import maplibre_native_c "mln:ffi/c"
import mln_plugin_c "mln:ffi/plugin_c"
import mln_plugin "mln:plugin_sdk"
import mln_vector_sprites "mln:plugins/vector_sprites"
import "mln:support"
import "mln:support/testkit"
import render_test "mln:tools/render_test"

@(test)
sprite_plugin__vector_sprites_render_tests_via_c_plugin_abi :: proc(t: ^testing.T) {
	testkit.begin(t, 15 * time.Minute)
	if !testkit.require_device(t, has_device()) do return
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "registry builder")
	defer registry_builder_destroy(&builder)
	load_err := registry_builder_load_plugin(
		&builder,
		proc(registrar: ^mln_plugin_c.Plugin_Registrar) -> mln_plugin.Error {
			return mln_vector_sprites.register(&registrar.plugin_registrar)
		},
	)
	expect_ok(load_err, "register vector-sprites plugin")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	defer registry_destroy(&registry)
	extracted, resolved := maplibre_native_c.extract_registry(u64(registry.raw))
	assert(resolved, "resolve registry handle")
	defer maplibre_native_c.extracted_registry_destroy(&extracted)

	manifest := testkit.crate_file("crates/plugins/vector-sprites", "render-tests/manifest.json")
	output, output_err := testkit.temp_dir_make()
	fmt.assertf(output_err == nil, "tempdir: %v", output_err)
	defer testkit.temp_dir_destroy(&output)
	arguments := render_test.arguments_make(manifest, output.path)
	defer render_test.arguments_destroy(&arguments)
	arguments.filter = strings.clone("data-uri|template-url")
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
		"C-ABI vector-sprites render tests failed: %v",
		summary.statistics,
	)
	testing.expect_value(t, len(summary.results), 2)
}
