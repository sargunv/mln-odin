#+test
#+private file
// The layers' render tests (render-tests/), which expect the same images on
// every backend, through tools/render_test's runner with the built-in types and
// this package's, and tests of which starfields ask for the next frame.
package mln_plugins_space_tests_render_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"

import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_space "mln:plugins/space"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import render_test "mln:tools/render_test"

// The text of the error with which the Metal backend's device fails on a
// machine that has none.
NO_METAL_DEVICE :: "No Metal device"

// Whether this machine has a Metal device: the suite renders nothing without
// one, and only that skips it. A device that fails otherwise fails the suite's
// test.
has_metal_device :: proc() -> bool {
	device, err := mln_engine.target_device_with_backend(.Metal, mln_engine.DEVICE_OPTIONS_DEFAULT)
	if err != nil {
		return err.message != NO_METAL_DEVICE
	}
	mln_engine.target_device_destroy(&device)
	return true
}

// Adds the package's types; returns the text of the error, in temp memory.
register :: proc(env: rawptr, builder: ^mln_engine.Registry_Builder) -> Maybe(string) {
	err := mln_space.register(&builder.plugin_registrar)
	if err == nil {
		return nil
	}
	b := strings.builder_make(context.temp_allocator)
	mln_plugin.error_format(&b, err)
	return strings.to_string(b)
}

@(test)
render_tests :: proc(t: ^testing.T) {
	testkit.begin(t, 15 * time.Minute)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	// Where render-tests/ is, and where the report goes.
	built, tmp := testkit.crate_file("crates/plugins/space", ""), testkit.temp_dir(t)
	testing.expect(t, render_test.crate_tests_pass(built, tmp, "render_tests_space", 0, {call = register}))
}

// `register` hands on the error of the crate's `register`, which no image of the
// suite shows: a second registration finds the first one's names taken.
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
		"AlreadyExists: layer type 'org.maplibre.mlnrs.plugin.starfield' is already registered",
	)
}

@(test)
only_visible_live_twinkles_request_frames__case_1_steady :: proc(t: ^testing.T) {
	testkit.begin(t)
	only_visible_live_twinkles_request_frames(t, "{}", false)
}

@(test)
only_visible_live_twinkles_request_frames__case_2_sampled :: proc(t: ^testing.T) {
	testkit.begin(t)
	only_visible_live_twinkles_request_frames(
		t,
		`{"star-density-image":"milky-way","star-center":[140,-13],"star-roll":25}`,
		false,
	)
}

@(test)
only_visible_live_twinkles_request_frames__case_3_live :: proc(t: ^testing.T) {
	testkit.begin(t)
	only_visible_live_twinkles_request_frames(t, `{"star-twinkle":0.5}`, true)
}

@(test)
only_visible_live_twinkles_request_frames__case_4_frozen :: proc(t: ^testing.T) {
	testkit.begin(t)
	only_visible_live_twinkles_request_frames(t, `{"star-twinkle":0.5,"star-time":1}`, false)
}

@(test)
only_visible_live_twinkles_request_frames__case_5_stopped :: proc(t: ^testing.T) {
	testkit.begin(t)
	only_visible_live_twinkles_request_frames(t, `{"star-twinkle":0.5,"star-twinkle-speed":0}`, false)
}

@(test)
only_visible_live_twinkles_request_frames__case_6_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	only_visible_live_twinkles_request_frames(t, `{"star-twinkle":0.5,"star-density":0}`, false)
}

@(test)
only_visible_live_twinkles_request_frames__case_7_transparent :: proc(t: ^testing.T) {
	testkit.begin(t)
	only_visible_live_twinkles_request_frames(t, `{"star-twinkle":0.5,"star-opacity":0}`, false)
}

@(test)
only_visible_live_twinkles_request_frames__case_8_off_at_this_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	only_visible_live_twinkles_request_frames(t, `{"star-twinkle":0.5,"star-size":["step",["zoom"],0,4,2]}`, false)
}

only_visible_live_twinkles_request_frames :: proc(
	t: ^testing.T,
	paint: string,
	repaint: bool,
	loc := #caller_location,
) {
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	if err := mln_builtins.register_builtins(&builder); err != nil {
		text := strings.builder_make(context.temp_allocator)
		mln_style.register_error_format(&text, err)
		testing.fail_now(t, fmt.tprintf("register_builtins: %s", strings.to_string(text)), loc)
	}
	if err := mln_space.register(&builder.plugin_registrar); err != nil {
		text := strings.builder_make(context.temp_allocator)
		mln_plugin.error_format(&text, err)
		testing.fail_now(t, fmt.tprintf("register: %s", strings.to_string(text)), loc)
	}
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	json_ := strings.concatenate(
		{
			`{"version":8,"sources":{},"layers":[{"type":"org.maplibre.mlnrs.plugin.starfield","id":"stars","paint":`,
			paint,
			`}]}`,
		},
		context.temp_allocator,
	)
	style, style_err := mln_style.style_from_json(registry.style, json_)
	defer mln_style.style_destroy(&style)
	if style_err != nil {
		text := strings.builder_make(context.temp_allocator)
		mln_style.error_format(&text, style_err)
		testing.fail_now(t, fmt.tprintf("Style::from_json: %s", strings.to_string(text)), loc)
	}
	layer_type := mln_engine.registry_layer_type(registry, "org.maplibre.mlnrs.plugin.starfield")
	defer mln_engine.erased_layer_type_release(layer_type)
	if !testing.expect(t, layer_type != nil, "the starfield layer type", loc = loc) do return
	stars := mln_style.style_layer(&style, "stars")
	if !testing.expect(t, stars != nil, "the stars layer", loc = loc) do return
	layer := mln_engine.erased_layer_type_create_render_layer(layer_type, stars.style)
	defer mln_engine.render_layer_destroy(layer)
	if !testing.expect(t, layer != nil, "a render layer", loc = loc) do return
	parameters := mln_style.property_evaluation_parameters_make(2.0)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	parameters.now = mln_style.clock_now(nil)
	mln_engine.render_layer_evaluate(layer, &parameters)
	_, live := mln_engine.render_layer_repaint(layer).(mln_engine.Repaint_Now)
	testing.expect_value(t, live, repaint, loc = loc)
	parameters.now = nil
	mln_engine.render_layer_evaluate(layer, &parameters)
	_, timeless := mln_engine.render_layer_repaint(layer).(mln_engine.Repaint_Now)
	testing.expect(t, !timeless, "a map without a clock never requests a frame at once", loc = loc)
}
