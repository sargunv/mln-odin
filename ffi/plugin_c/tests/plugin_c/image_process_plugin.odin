#+test
#+private file
package mln_ffi_plugin_c_tests_plugin_c

// End-to-end validation of `mln_image_process` over the C Plugin ABI
// (`mln_plugin_c`), running
// `crates/plugins/image-process/render-tests/manifest.json` through
// `mln_image_process.register`.

import "core:fmt"
import "core:testing"
import "core:time"
import maplibre_native_c "mln:ffi/c"
import mln_plugin_c "mln:ffi/plugin_c"
import mln_plugin "mln:plugin_sdk"
import mln_image_process "mln:plugins/image_process"
import "mln:support"
import "mln:support/testkit"
import render_test "mln:tools/render_test"

@(test)
image_process_plugin__image_process_render_tests_via_c_plugin_abi :: proc(t: ^testing.T) {
	testkit.begin(t, 15 * time.Minute)
	if !testkit.require_metal(t, has_metal_device()) do return
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()

	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "registry builder")
	defer registry_builder_destroy(&builder)
	style_err := registry_builder_enable_experimental_style(&builder)
	expect_ok(style_err, "enable shared targets")
	load_err := registry_builder_load_plugin(
		&builder,
		proc(registrar: ^mln_plugin_c.Plugin_Registrar) -> mln_plugin.Error {
			return mln_image_process.register(&registrar.plugin_registrar)
		},
	)
	expect_ok(load_err, "register image-process plugin")
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build registry")
	defer registry_destroy(&registry)
	extracted, resolved := maplibre_native_c.extract_registry(u64(registry.raw))
	assert(resolved, "resolve registry handle")
	defer maplibre_native_c.extracted_registry_destroy(&extracted)

	manifest := testkit.crate_file("crates/plugins/image-process", "render-tests/manifest.json")
	output, output_err := testkit.temp_dir_make()
	fmt.assertf(output_err == nil, "tempdir: %v", output_err)
	defer testkit.temp_dir_destroy(&output)
	arguments := render_test.arguments_make(manifest, output.path)
	defer render_test.arguments_destroy(&arguments)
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
		"C-ABI image-process render tests failed: %v",
		summary.statistics,
	)
	testing.expect(t, len(summary.results) != 0, "expected image-process render tests to run")
}
