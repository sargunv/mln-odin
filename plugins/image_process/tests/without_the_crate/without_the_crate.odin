#+test
#+private file
// A map whose registry lacks the package's types still draws a style written
// for them.
package mln_plugins_image_process_tests_without_the_crate

import "base:intrinsics"
import "core:slice"
import "core:strings"
import "core:testing"

import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import render_test "mln:tools/render_test"

// Whether `err` is nil. Fails the test with `what` and the error's text
// otherwise.
expect_ok :: proc(
	t: ^testing.T,
	err: $E,
	format: proc(b: ^strings.Builder, err: E),
	what: string,
	loc := #caller_location,
) -> bool where intrinsics.type_has_nil(E) {
	if err == nil {
		return true
	}
	b := strings.builder_make(context.temp_allocator)
	format(&b, err)
	return testing.expectf(t, false, "%s: %s", what, strings.to_string(b), loc = loc)
}

// The text of the error with which the Metal backend's device fails on a
// machine that has none.
NO_METAL_DEVICE :: "No Metal device"

// The image of `style`, drawn with the built-in types alone. `ok` is false
// once the test failed, or is skipped for want of a Metal device.
//
// Returns memory from `allocator`; free it with
// `mln_style.bitmap_image_destroy`, whatever `ok` is.
render :: proc(
	t: ^testing.T,
	style: string,
	allocator := context.allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	ok: bool,
) {
	size := mln_style.Size{96, 64}
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	builtins_err := mln_builtins.register_builtins(&builder)
	if !expect_ok(t, builtins_err, mln_style.register_error_format, "register_builtins") do return
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	context_options := mln_engine.Context_Options{}
	context_, context_err := mln_engine.context_with_registry(&context_options, registry)
	defer mln_engine.context_destroy(&context_)
	if !expect_ok(t, context_err, mln_style.error_format, "context_with_registry") do return
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.map_mode = .Static
	options.size = size
	options.scale_factor = 1.0
	map_, map_err := mln_engine.context_create_map(&context_, options)
	defer mln_engine.map_destroy(&map_)
	if !expect_ok(t, map_err, mln_style.error_format, "context_create_map") do return
	device, device_err := render_test.harness_device()
	// Only a machine without a GPU skips the test: a backend that this build
	// lacks, or that `MLN_RENDER_BACKEND` misnames, fails it.
	has_device := device_err == nil || device_err.message != NO_METAL_DEVICE
	if !testkit.require_metal(t, has_device) do return
	if !expect_ok(t, device_err, mln_style.error_format, "harness_device") do return
	target_err := mln_engine.map_set_target(&map_, mln_engine.Map_Target_Offscreen{size = size, device = device})
	if !expect_ok(t, target_err, mln_style.error_format, "map_set_target") do return
	style_err := mln_engine.map_set_style_json(&map_, style)
	if !expect_ok(t, style_err, mln_style.style_load_error_format, "map_set_style_json") do return
	image_err: mln_style.Error
	image, image_err = mln_engine.map_render_still(&map_, allocator)
	ok = expect_ok(t, image_err, mln_style.error_format, "a still image")
	return image, ok
}

SHAPES :: `"shapes":{"type":"geojson","data":{"type":"FeatureCollection","features":[
    {"type":"Feature","properties":{},"geometry":{"type":"Polygon","coordinates":[[[-30,-30],[30,-30],[30,30],[-30,30],[-30,-30]]]}},
    {"type":"Feature","properties":{},"geometry":{"type":"LineString","coordinates":[[-50,-40],[50,40]]}}]}}`

// The warnings among the events that `capture` holds, each its message followed
// by ` name=value` for each of its fields. In temp memory.
//
// The test captures the events of its own thread, which parses the styles and
// so logs every warning that the test looks for.
warnings :: proc(capture: ^support.Capture) -> []string {
	lines := make([dynamic]string, 0, len(capture.events), context.temp_allocator)
	for event in capture.events {
		b := strings.builder_make(context.temp_allocator)
		support.event_write_line(&b, event)
		append(&lines, strings.to_string(b))
	}
	return lines[:]
}

@(test)
a_registry_without_the_crate_leaves_out_its_layers_and_draws_routed_layers_on_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	capture := support.capture_make(.Warn)
	defer support.capture_destroy(&capture)
	subscriber := support.capture_subscriber(&capture)
	context.logger = support.subscriber_logger(&subscriber)
	background :: `{"id":"background","type":"background","paint":{"background-color":"#ffffff"}}`
	fill :: `{"id":"fill","type":"fill","source":"shapes","filter":["==",["geometry-type"],"Polygon"],
        "paint":{"fill-color":"#3080c0"}}`
	line :: `{"id":"line","type":"line","source":"shapes","filter":["==",["geometry-type"],"LineString"],
        "paint":{"line-color":"#c03020","line-width":4}}`
	// Returns memory from `allocator`; free it with `delete`.
	style :: proc(root: string, layers: []string, allocator := context.allocator) -> string {
		joined := strings.join(layers, ",", allocator)
		defer delete(joined, allocator)
		return strings.concatenate(
			{`{"version":8,"zoom":0.5,`, root, `"sources":{`, SHAPES, `},"layers":[`, joined, `]}`},
			allocator,
		)
	}

	routed, _ := strings.replace(fill, "{", `{"org.maplibre.mlnrs:destination-target":"t",`, 1)
	defer delete(routed)
	process :: `{"id":"glow","type":"org.maplibre.mlnrs.plugin.image-process","org.maplibre.mlnrs.plugin:source-target":"t",
        "org.maplibre.mlnrs.plugin:operations":[{"type":"blur","size":4}]}`
	image_style := style(`"org.maplibre.mlnrs:targets":[{"id":"t"}],`, {background, routed, process, line})
	defer delete(image_style)
	image, image_ok := render(t, image_style)
	defer mln_style.bitmap_image_destroy(&image)
	if !image_ok do return
	expected_style := style("", {background, fill, line})
	defer delete(expected_style)
	expected, expected_ok := render(t, expected_style)
	defer mln_style.bitmap_image_destroy(&expected)
	if !expected_ok do return
	unfilled_style := style("", {background, line})
	defer delete(unfilled_style)
	unfilled, unfilled_ok := render(t, unfilled_style)
	defer mln_style.bitmap_image_destroy(&unfilled)
	if !unfilled_ok do return
	testing.expect(t, !slice.equal(image.data[:], unfilled.data[:]), "the routed fill draws")
	testing.expect(
		t,
		slice.equal(image.data[:], expected.data[:]),
		"the image differs from the style's without the crate's layers",
	)

	lines := warnings(&capture)
	for says in ([]string{"org.maplibre.mlnrs.plugin.image-process", "org.maplibre.mlnrs:targets", "org.maplibre.mlnrs:destination-target"}) {
		found := false
		for warning in lines {
			if strings.contains(warning, says) {
				found = true
				break
			}
		}
		testing.expectf(t, found, "no warning of %s in %v", says, lines)
	}
}
