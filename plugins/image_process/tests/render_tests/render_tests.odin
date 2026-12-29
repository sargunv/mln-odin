#+test
#+private file
// The layer type's render tests (render-tests/), which expect the same images
// on every backend, through tools/render_test's runner with the built-in types
// and this package's. The report and each test's images go in
// `image_process_render_tests` in the test output directory
// (`render_test.test_output_dir`).
package mln_plugins_image_process_tests_render_tests

import "core:strings"
import "core:testing"
import "core:time"

import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_image_process "mln:plugins/image_process"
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
	add :: proc(builder: ^mln_engine.Registry_Builder) -> (err: mln_plugin.Error) {
		mln_engine.registry_builder_enable_experimental_style(builder)
		mln_image_process.register(&builder.plugin_registrar) or_return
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

@(test)
render_tests :: proc(t: ^testing.T) {
	testkit.begin(t, RENDER_TIMEOUT)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_device(t, has_device()) do return
	// Where render-tests/ is, and where the report goes.
	built, tmp := testkit.crate_file("crates/plugins/image-process", ""), testkit.temp_dir(t)
	testing.expect(t, render_test.crate_tests_pass(built, tmp, "image_process_render_tests", 0, {call = register}))
}

// `register` hands on the error of the package's `register`, which no image of
// the suite shows: a second registration finds the first one's names taken.
@(test)
port__render_tests__register_returns_the_text_of_the_crates_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	testing.expect_value(t, register(nil, &builder), nil)
	text, failed := register(nil, &builder).?
	testing.expect(t, failed)
	testing.expect_value(
		t,
		text,
		`AlreadyExists: "layer member org.maplibre.mlnrs.plugin:source-target" is already registered`,
	)
}
