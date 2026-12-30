#+test
#+private file
package mln_tools_render_test

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"

import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// Whether this machine has the device that the tests render on
// (`harness_device`): only a machine without one skips them, and a device
// that fails otherwise fails them.
has_device :: proc() -> bool {
	device, err := harness_device()
	if err != nil {
		return !testkit.device_missing(err.message)
	}
	mln_engine.target_device_destroy(&device)
	return true
}

// A factory of maps of the built-ins.
builtins_factory :: proc() -> Map_Factory {
	builder := mln_engine.registry_builder_make()
	mln_engine.registry_builder_enable_experimental_style(&builder)
	registered := mln_builtins.register_builtins(&builder)
	fmt.assertf(registered == nil, "the built-ins register into an empty builder")
	return factory(mln_engine.registry_builder_build(builder))
}

// What the runner makes the map of a test with `options` and `assets` for. Free
// it with `map_config_destroy`.
config_of :: proc(options: ^Test_Options, assets: []string, tile_worker_codec: int) -> Map_Config {
	return {
		map_mode = options.map_mode,
		fade_duration = options.fade_duration,
		size = options.size,
		pixel_ratio = options.pixel_ratio,
		antialiasing_sample_count = options.antialiasing_sample_count,
		cross_source_collisions = options.cross_source_collisions,
		terrain_skirt_length = options.terrain_skirt_length,
		max_pitch = options.max_pitch,
		max_zoom = options.max_zoom,
		assets = strings_clone(assets),
		tile_worker_codec = tile_worker_codec,
	}
}

error_text :: proc(err: Map_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	map_error_format(&b, err)
	return strings.to_string(b)
}

// Loads `text` on `map_`, runs the test's operations from the style's camera and
// renders, as the runner does. Returns why it failed, in temp memory.
drive_map :: proc(
	map_: ^Test_Map,
	options: ^Test_Options,
	text: string,
) -> (
	image: mln_style.Premultiplied_Image,
	err: Map_Error,
) {
	test_map_reset(map_, options, text) or_return
	camera := Operation(Operation_Set_Camera(test_map_default_camera(map_) or_return))
	test_map_apply(map_, &camera) or_return
	if options.map_mode == .Continuous {
		wait := Operation(Operation_Wait{})
		test_map_apply(map_, &wait) or_return
	}
	for &operation in options.operations {
		if err = test_map_apply(map_, &operation); err != nil {
			_, invalid := err.(Map_Error_Invalid)
			if !invalid || !operation_ignores_invalid_value(&operation) {
				return
			}
		}
	}
	return test_map_render(map_)
}

// Why `test` doesn't draw its expected image, or for a query test, doesn't find
// its expected features, in temp memory.
suite_test_failure :: proc(factory_: ^Map_Factory, test: ^Test_Case, codec: int) -> Maybe(string) {
	file := support.path_join(test.dir, "style.json", context.temp_allocator)
	bytes, read_err := os.read_entire_file(file, context.allocator)
	if read_err != nil {
		return fmt.tprintf("%s: %v", file, read_err)
	}
	defer delete(bytes)
	style, parse_err := serde_json.from_str(string(bytes))
	if parse_err != nil {
		return fmt.tprintf("%s doesn't parse", file)
	}
	defer serde_json.value_destroy(&style)
	options := parse_options(&style) or_return
	defer test_options_destroy(&options)
	options.level_of_detail = test.level_of_detail

	config := config_of(&options, test.assets[:], codec)
	defer map_config_destroy(&config)
	map_ := factory_.call(factory_.env, &config, context.allocator) or_return
	defer test_map_destroy(map_)
	image, err := drive_map(map_, &options, string(bytes))
	defer mln_style.bitmap_image_destroy(&image)
	if err != nil {
		return error_text(err)
	}

	if query, ok := &options.query.?; ok {
		features, query_err := test_map_query(map_, query)
		defer {
			for &feature in features do mln_engine.tile_feature_destroy(&feature)
			delete(features)
		}
		if query_err != nil {
			return error_text(query_err)
		}
		actual := features_json(features[:])
		defer serde_json.value_destroy(&actual)
		files := test_case_expected_files(test, ".json")
		defer strings_destroy(&files)
		for expected_file in files {
			expected_bytes, _ := os.read_entire_file(expected_file, context.allocator)
			defer delete(expected_bytes)
			expected, _ := serde_json.from_str(string(expected_bytes))
			defer serde_json.value_destroy(&expected)
			if json_equal(&actual, &expected) {
				return nil
			}
		}
		return "the query finds other features"
	}
	expected := test_case_expected_files(test, ".png")
	defer strings_destroy(&expected)
	comparison := compare_image(&image, expected[:], options.threshold) or_return
	defer image_comparison_destroy(&comparison)
	allowed := test.allowed.? or_else options.allowed
	if comparison.difference > allowed {
		return fmt.tprintf("%v of the pixels differ", comparison.difference)
	}
	return nil
}

// The tests of the manifest that has every test of the suites, whatever draws them. Free each with
// `test_case_destroy`, then the array.
suite_tests :: proc() -> []Test_Case {
	tests, err := load(testkit.crate_file("tools/render-test", "manifests/macos-metal.json"))
	fmt.assertf(err == nil, "%v", err)
	return tests[:]
}

expect_suite_tests :: proc(t: ^testing.T, ids: []string, codec := 0) {
	factory_ := builtins_factory()
	defer support.closure_destroy(&factory_)
	tests := suite_tests()
	defer {
		for &test in tests do test_case_destroy(&test)
		delete(tests, context.allocator)
	}
	found := 0
	for &test in tests {
		if slice.contains(ids, test.id) {
			found += 1
			failure := suite_test_failure(&factory_, &test, codec)
			testing.expectf(t, failure == nil, "%s: %v", test.id, failure)
		}
	}
	testing.expect_value(t, found, len(ids))
}

// Each test covers another of a map's paths: assets through the resource
// provider of a still map, the operations, images from files, styles from URLs.
@(test)
port__map__still_maps_draw_the_suites_images :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	defer support.run_thread_destructors()
	expect_suite_tests(
		t,
		{
			"static/background-color/literal",
			"static/projection/axonometric",
			"runtime/remove-feature-state/vector-source",
			"runtime/runtime-styling/pattern-add-remove-add",
			"runtime/runtime-styling/set-style-source-add-raster-url",
			"runtime/runtime-styling/set-style-source-add-geojson-url",
			"runtime/fill-pattern/3x-on-2x-add-image",
		},
	)
}

@(test)
port__map__queries_find_the_suites_features :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	defer support.run_thread_destructors()
	expect_suite_tests(t, {"query/fill/default", "query/feature-state/default", "query/options/filter-true"})
}

@(test)
port__map__maps_draw_the_same_through_the_tile_worker_codec :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	defer support.run_thread_destructors()
	expect_suite_tests(t, {"runtime/remove-feature-state/vector-source", "query/fill/default"}, codec = 2)
}

// The tests above again, in a process that draws on Vulkan, where there is one.
@(test)
port__map__maps_draw_the_same_on_vulkan :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, err := mln_engine.target_device_with_backend(.Vulkan, mln_engine.DEVICE_OPTIONS_DEFAULT)
	if err != nil {
		testkit.require_vulkan(t, err.kind == .Unsupported, err.message)
		return
	}
	mln_engine.target_device_destroy(&device)
	run, ok := testkit.child_run(
		t,
		{
			"port__map__still_maps_draw_the_suites_images",
			"port__map__queries_find_the_suites_features",
			"port__map__a_style_that_fails_fails_the_next_render",
			"port__map__only_waits_move_a_continuous_maps_clock",
		},
		{"MLN_RENDER_BACKEND=vulkan"},
	)
	if !ok do return
	testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
}

// A map of `mode`, 64 by 64 pixels, without assets.
small_map :: proc(factory_: ^Map_Factory, mode: Map_Mode) -> (map_: ^Test_Map, err: Maybe(string)) {
	config := Map_Config {
		map_mode    = mode,
		size        = {64, 64},
		pixel_ratio = 1,
		assets      = make([dynamic]string),
	}
	defer map_config_destroy(&config)
	return factory_.call(factory_.env, &config, context.allocator)
}

SMALL_OPTIONS :: Test_Options {
	size = {64, 64},
}

BACKGROUND_STYLE :: `{"version": 8, "center": [10, 20], "zoom": 1, "sources": {}, "layers": [
	{"id": "background", "type": "background", "paint": {"background-color": "red"}}]}`

// The color of `image`'s first pixel.
first_pixel :: proc(image: ^mln_style.Premultiplied_Image) -> [4]u8 {
	return {image.data[0], image.data[1], image.data[2], image.data[3]}
}

@(test)
port__map__a_style_that_fails_fails_the_next_render :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	defer support.run_thread_destructors()
	factory_ := builtins_factory()
	defer support.closure_destroy(&factory_)
	for mode in ([?]Map_Mode{.Static, .Continuous}) {
		map_, map_err := small_map(&factory_, mode)
		if !testing.expect_value(t, map_err, nil) do return
		defer test_map_destroy(map_)
		options := SMALL_OPTIONS
		testing.expect(t, test_map_reset(map_, &options, "{") == nil)
		_, unparsed := test_map_render(map_)
		_, failed := unparsed.(Map_Error_Failed)
		testing.expect(t, failed)

		testing.expect(t, test_map_reset(map_, &options, BACKGROUND_STYLE) == nil)
		missing := Operation(Operation_Set_Style{Style_Source_Url("local://missing.json")})
		testing.expect(t, test_map_apply(map_, &missing) == nil)
		_, unloaded := test_map_render(map_)
		testing.expectf(t, strings.contains(error_text(unloaded), "local://missing.json"), "%s", error_text(unloaded))

		// The next style that loads ends the failure.
		inline_ := Operation(Operation_Set_Style{Style_Source_Json(BACKGROUND_STYLE)})
		testing.expect(t, test_map_apply(map_, &inline_) == nil)
		image, err := test_map_render(map_)
		defer mln_style.bitmap_image_destroy(&image)
		if !testing.expectf(t, err == nil, "%s", error_text(err)) do continue
		testing.expect_value(t, first_pixel(&image), [4]u8{255, 0, 0, 255})
		camera, camera_err := test_map_default_camera(map_)
		testing.expect(t, camera_err == nil)
		testing.expect_value(t, camera.center, mln_style.Lat_Lng{lat = 20, lon = 10})
		testing.expect_value(t, camera.zoom, Maybe(f64)(1.0))
		testing.expect_value(t, camera.pitch, Maybe(f64)(0.0))
	}
}

@(test)
port__map__only_waits_move_a_continuous_maps_clock :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	defer support.run_thread_destructors()
	factory_ := builtins_factory()
	defer support.closure_destroy(&factory_)
	map_, map_err := small_map(&factory_, .Continuous)
	if !testing.expect_value(t, map_err, nil) do return
	defer test_map_destroy(map_)
	options := SMALL_OPTIONS
	style := `{"version": 8, "sources": {}, "transition": {"duration": 1000}, "layers": [
		{"id": "background", "type": "background", "paint": {"background-color": "black"}}]}`
	testing.expect(t, test_map_reset(map_, &options, style) == nil)
	red :: proc(t: ^testing.T, map_: ^Test_Map) -> u8 {
		image, err := test_map_render(map_)
		defer mln_style.bitmap_image_destroy(&image)
		if !testing.expectf(t, err == nil, "%s", error_text(err)) do return 0
		return first_pixel(&image)[0]
	}
	testing.expect_value(t, red(t, map_), 0)
	white := Operation(Operation_Set_Layer_Property{"background", "background-color", "#fff"})
	testing.expect(t, test_map_apply(map_, &white) == nil)
	testing.expect_value(t, red(t, map_), 0)
	testing.expect_value(t, red(t, map_), 0)
	half := Operation(Operation_Wait{500 * time.Millisecond})
	testing.expect(t, test_map_apply(map_, &half) == nil)
	midway := red(t, map_)
	testing.expectf(t, midway > 0 && midway < 255, "%d", midway)
	testing.expect_value(t, red(t, map_), midway)
	rest := Operation(Operation_Sleep(time.Second))
	testing.expect(t, test_map_apply(map_, &rest) == nil)
	testing.expect_value(t, red(t, map_), 255)
}

@(test)
port__map__a_test_out_of_time_ends_its_waits :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	defer support.run_thread_destructors()
	factory_ := builtins_factory()
	defer support.closure_destroy(&factory_)
	for mode in ([?]Map_Mode{.Static, .Continuous}) {
		map_, map_err := small_map(&factory_, mode)
		if !testing.expect_value(t, map_err, nil) do return
		defer test_map_destroy(map_)
		options := SMALL_OPTIONS
		testing.expect(t, test_map_reset(map_, &options, BACKGROUND_STYLE) == nil)
		watchdog := Watchdog {
			limit = 0,
		}
		watchdog_arm(&watchdog)
		_, drawing := test_map_render(map_)
		during := "drawing frames until the view loaded" if mode == .Continuous else "drawing the still image"
		testing.expect_value(
			t,
			error_text(drawing),
			fmt.tprintf("Test timed out after 0 s (--timeout) while %s", during),
		)
		// The request that the wait leaves drops with the map.
		loading := Operation(Operation_Set_Style{Style_Source_Url("local://missing.json")})
		testing.expect_value(
			t,
			error_text(test_map_apply(map_, &loading)),
			"Test timed out after 0 s (--timeout) while loading the style of a setStyle operation",
		)
	}
}

@(test)
port__map__a_tile_map_covers_its_view :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	defer support.run_thread_destructors()
	factory_ := builtins_factory()
	defer support.closure_destroy(&factory_)
	map_, map_err := small_map(&factory_, .Tile)
	if !testing.expect_value(t, map_err, nil) do return
	defer test_map_destroy(map_)
	options := SMALL_OPTIONS
	testing.expect(t, test_map_reset(map_, &options, BACKGROUND_STYLE) == nil)
	center := Camera {
		center = mln_style.Lat_Lng{},
		zoom   = 1.0,
	}
	tiles, err := test_map_tile_cover(map_, &center, 1)
	defer delete(tiles)
	testing.expect(t, err == nil)
	testing.expect_value(t, len(tiles), 4)
	for tile in tiles {
		testing.expect(t, tile.z == 1 && tile.x < 2 && tile.y < 2)
	}
	insets, padding_err := test_map_padding(map_)
	testing.expect(t, padding_err == nil)
	testing.expect_value(t, insets, mln_engine.Edge_Insets{})
}
