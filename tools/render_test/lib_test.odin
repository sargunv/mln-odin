#+test
#+private file
package mln_tools_render_test

// The runner over generated suites, with a mock map.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"
import serde_json "mln:third_party/serde_json"
import common "mln:tools/common"

RED :: [4]u8{255, 0, 0, 255}
BLUE :: [4]u8{0, 0, 255, 255}
WHITE :: [4]u8{255, 255, 255, 255}

// Returns memory from `allocator`; free it with `mln_style.bitmap_image_destroy`.
solid :: proc(size: mln_style.Size, rgba: [4]u8, allocator := context.allocator) -> mln_style.Premultiplied_Image {
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, size, allocator)
	for &channel, i in image.data {
		channel = rgba[i % 4]
	}
	return image
}

// The PNG of `solid(size, rgba)`, in temp memory.
solid_png :: proc(size: mln_style.Size, rgba: [4]u8) -> string {
	image := solid(size, rgba, context.temp_allocator)
	png_ := mln_engine.encode_png(&image, context.temp_allocator)
	return string(png_[:])
}

write :: proc(path, contents: string, loc := #caller_location) {
	dir := os.dir(path)
	made := platform.path_make_directories(dir)
	fmt.assertf(made == nil || os.is_dir(dir), "%s: %v", dir, made, loc = loc)
	written := os.write_entire_file(path, contents)
	fmt.assertf(written == nil, "%s: %v", path, written, loc = loc)
}

// The calls that a suite's maps record.
Suite_Calls :: struct {
	using arc: support.Arc,
	calls:     [dynamic]string, // Owned, with its strings, from its allocator.
}

suite_calls_destroy :: proc(self: ^Suite_Calls) {
	for call in self.calls {
		delete(call, self.calls.allocator)
	}
	delete(self.calls)
}

// Renders a solid image of the style's `mock-color`, which the operations
// change: `setPaintProperty` of the layer "background"'s `background-color`
// "white" makes it white, and a style whose color is [1, 2, 3, 4] fails to
// render. Records each call, except those of the runner's warm-up draw.
Mock_Map :: struct {
	test_map:  Test_Map,
	calls:     ^Suite_Calls, // Strong.
	size:      mln_style.Size,
	color:     [4]u8,
	warm_up:   bool,
	allocator: runtime.Allocator, // Of the box.
}

@(rodata)
mock_map_vtable := Test_Map_VTable {
	reset          = mock_map_reset,
	default_camera = mock_map_default_camera,
	apply          = mock_map_apply,
	render         = mock_map_render,
	tile_cover     = mock_map_tile_cover,
	query          = mock_map_query,
	padding        = mock_map_padding,
	destroy        = mock_map_destroy,
}

mock_map_destroy :: proc(self: ^Test_Map) {
	mock := container_of(self, Mock_Map, "test_map")
	support.arc_release(mock.calls)
	free(mock, mock.allocator)
}

// Records a copy of `call`.
mock_map_log :: proc(self: ^Mock_Map, call: string) {
	append(&self.calls.calls, strings.clone(call, self.calls.calls.allocator))
}

mock_map_reset :: proc(self: ^Test_Map, options: ^Test_Options, style: string) -> Map_Error {
	mock := container_of(self, Mock_Map, "test_map")
	scale :: proc(logical: u32, pixel_ratio: f32) -> u32 {
		return support.saturating_cast(u32, f32(logical) * pixel_ratio)
	}
	mock.size = {scale(options.size.width, options.pixel_ratio), scale(options.size.height, options.pixel_ratio)}
	if style == WARM_UP_STYLE {
		mock.warm_up = true
		return nil
	}
	style_, err := serde_json.from_str(style, context.temp_allocator)
	fmt.assertf(err == nil, "the style isn't JSON: %s", style)
	color, is_array := serde_json.value_index(style_, "mock-color").(serde_json.Array)
	fmt.assertf(is_array, "the style has no mock-color: %s", style)
	for &channel, i in mock.color {
		if i >= len(color) {
			break
		}
		value, ok := serde_json.value_as_u64(color[i])
		fmt.assertf(ok, "the mock-color isn't of numbers: %s", style)
		channel = u8(value)
	}
	mock_map_log(mock, "reset")
	return nil
}

mock_map_default_camera :: proc(self: ^Test_Map) -> (camera: Camera, err: Map_Error) {
	return Camera{zoom = 1.0}, nil
}

mock_map_apply :: proc(self: ^Test_Map, operation: ^Operation) -> Map_Error {
	mock := container_of(self, Mock_Map, "test_map")
	if mock.warm_up {
		return nil
	}
	b := strings.builder_make(context.temp_allocator)
	#partial switch &op in operation {
	case Operation_Set_Camera:
		strings.write_string(&b, "camera ")
		support.write_rust_debug_maybe(&b, op.zoom, support.write_rust_debug_f64)
		mock_map_log(mock, strings.to_string(b))
	case Operation_Set_Layer_Property:
		strings.write_string(&b, strings.concatenate({"set ", op.layer, " ", op.name, " "}, context.temp_allocator))
		serde_json.value_format(&b, op.value)
		mock_map_log(mock, strings.to_string(b))
		if op.layer != "background" {
			return Map_Error_Failed(strings.concatenate({"Layer not found: ", op.layer}, context.temp_allocator))
		}
		text, is_string := op.value.(string)
		if is_string && text == "white" {
			mock.color = WHITE
		} else if !is_string {
			invalid := strings.builder_make(context.temp_allocator)
			strings.write_string(&invalid, op.name)
			strings.write_string(&invalid, " can't be ")
			serde_json.value_format(&invalid, op.value)
			return Map_Error_Invalid(strings.to_string(invalid))
		}
	case:
		operation_debug_format(&b, operation)
		mock_map_log(mock, strings.to_string(b))
	}
	return nil
}

// Writes `operation` for the log of a `Mock_Map`: a wait as `Wait(None)` or
// `Wait(Some(<duration>))`, the others as `fmt` prints them.
operation_debug_format :: proc(b: ^strings.Builder, operation: ^Operation) {
	if wait, ok := operation.(Operation_Wait); ok {
		strings.write_string(b, "Wait(")
		support.write_rust_debug_maybe(b, wait.duration, proc(b: ^strings.Builder, duration: time.Duration) {
			fmt.sbprint(b, duration)
		})
		strings.write_byte(b, ')')
		return
	}
	fmt.sbprint(b, operation^)
}

mock_map_render :: proc(
	self: ^Test_Map,
	allocator: runtime.Allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	err: Map_Error,
) {
	mock := container_of(self, Mock_Map, "test_map")
	if mock.warm_up {
		return solid(mock.size, WHITE, allocator), nil
	}
	mock_map_log(mock, "render")
	if mock.color == {1, 2, 3, 4} {
		return {}, Map_Error_Failed("mock render failure")
	}
	return solid(mock.size, mock.color, allocator), nil
}

mock_map_tile_cover :: proc(
	self: ^Test_Map,
	camera: ^Camera,
	zoom: u8,
	allocator: runtime.Allocator,
) -> (
	tiles: [dynamic]Tile_Id,
	err: Map_Error,
) {
	return slice.clone_to_dynamic([]Tile_Id{{z = zoom, x = 0, y = 0}, {z = zoom, x = 1, y = 0}}, allocator), nil
}

mock_map_query :: proc(
	self: ^Test_Map,
	query: ^Query,
	allocator: runtime.Allocator,
) -> (
	features: [dynamic]mln_engine.Tile_Feature,
	err: Map_Error,
) {
	mock_map_log(container_of(self, Mock_Map, "test_map"), "query")
	return make([dynamic]mln_engine.Tile_Feature, allocator), nil
}

mock_map_padding :: proc(self: ^Test_Map) -> (padding: mln_engine.Edge_Insets, err: Map_Error) {
	return {}, nil
}

// A suite in a temporary directory, and a manifest of it. Free it with
// `suite_destroy`.
Suite :: struct {
	dir:   testkit.Temp_Dir, // Owned.
	calls: ^Suite_Calls, // Strong.
}

suite_make :: proc() -> Suite {
	dir, err := testkit.temp_dir_make()
	fmt.assertf(err == nil, "a temporary directory: %v", err)
	return Suite {
		dir = dir,
		calls = support.arc_create(Suite_Calls{calls = make([dynamic]string)}, suite_calls_destroy),
	}
}

suite_destroy :: proc(self: ^Suite) {
	testkit.temp_dir_destroy(&self.dir)
	support.arc_release(self.calls)
	self^ = {}
}

// In temp memory.
suite_path :: proc(self: ^Suite, path: string) -> string {
	return support.path_join(self.dir.path, path, context.temp_allocator)
}

// An expected image of `suite_test`: the file's name, and the image's color.
Suite_Test_Expected :: struct {
	file:  string,
	color: [4]u8,
}

// A test whose style renders `color` with the `test` metadata members, and
// expected images of `expected` colors.
suite_test :: proc(self: ^Suite, id: string, color: [4]u8, test: string, expected: []Suite_Test_Expected) {
	dir := support.path_join(suite_path(self, "suite/tests"), id, context.temp_allocator)
	color_ := fmt.tprintf("[%d, %d, %d, %d]", color[0], color[1], color[2], color[3])
	style := strings.concatenate(
		{
			`{"version": 8, "mock-color": `,
			color_,
			`, "metadata": {"test": {"width": 2, "height": 2`,
			test,
			`}},
            "sources": {"a": {"type": "geojson", "data": "a"}, "b": {"type": "geojson", "data": "b"}}, "layers": []}`,
		},
		context.temp_allocator,
	)
	write(support.path_join(dir, "style.json", context.temp_allocator), style)
	for image in expected {
		write(support.path_join(dir, image.file, context.temp_allocator), solid_png({2, 2}, image.color))
	}
}

// Writes the manifest, whose ignore file is `ignores`, and returns its path, in
// temp memory.
suite_manifest :: proc(self: ^Suite, ignores: string) -> string {
	write(suite_path(self, "ignores.json"), ignores)
	manifest := suite_path(self, "manifest.json")
	write(manifest, `{"suites": ["suite"], "expectations": "expectations", "ignores": ["ignores.json"]}`)
	if !os.exists(suite_path(self, "expectations/reasons.json")) {
		write(suite_path(self, "expectations/reasons.json"), "{}")
	}
	return manifest
}

// What `suite_factory`'s closure captures.
Suite_Factory_Env :: struct {
	calls: ^Suite_Calls, // Strong.
}

// The factory of the suite's mock maps. `run` takes ownership of it.
suite_factory :: proc(self: ^Suite) -> Map_Factory {
	call :: proc(
		env: rawptr,
		config: ^Map_Config,
		allocator: runtime.Allocator,
	) -> (
		map_: ^Test_Map,
		err: Maybe(string),
	) {
		mock := new(Mock_Map, allocator)
		mock^ = Mock_Map {
			test_map = {vtable = &mock_map_vtable},
			calls = support.arc_clone((^Suite_Factory_Env)(env).calls),
			allocator = allocator,
		}
		return &mock.test_map, nil
	}
	return support.closure_create(
		Suite_Factory_Env{calls = support.arc_clone(self.calls)},
		call,
		proc(env: ^Suite_Factory_Env) {support.arc_release(env.calls)},
	)
}

// The caller frees the result with `run_result_destroy`.
suite_run :: proc(t: ^testing.T, self: ^Suite, ignores: string, loc := #caller_location) -> Run_Result {
	arguments := arguments_make(suite_manifest(self, ignores), suite_path(self, "out"))
	defer arguments_destroy(&arguments)
	result, err := run(&arguments, suite_factory(self))
	testing.expect_value(t, err, nil, loc)
	return result
}

// The result of the test `id`, borrowed from `result`. A test that didn't run
// fails the test and ends it.
result_of :: proc(result: ^Run_Result, id: string, loc := #caller_location) -> ^Test_Result {
	for &found in result.results {
		if found.id == id {
			return &found
		}
	}
	fmt.assertf(false, "%s didn't run", id, loc = loc)
	return nil
}

status :: proc(result: ^Run_Result, id: string, loc := #caller_location) -> Status {
	return result_of(result, id, loc).status
}

error :: proc(result: ^Run_Result, id: string, loc := #caller_location) -> string {
	return result_of(result, id, loc).error.? or_else ""
}

// Expects that the manifest doesn't load, with an error that contains `text`.
expect_load_error :: proc(t: ^testing.T, manifest, text: string, loc := #caller_location) {
	tests, err := load(manifest)
	defer tests_destroy(&tests)
	message, failed := err.?
	testing.expectf(t, failed && strings.contains(message, text), "%q has no %q", message, text, loc = loc)
}

tests_destroy :: proc(tests: ^[dynamic]Test_Case) {
	support.destroy_all(tests[:], test_case_destroy)
	delete(tests^)
	tests^ = nil
}

// Whether the paths are `expected`'s.
expect_paths :: proc(t: ^testing.T, paths, expected: []string, loc := #caller_location) {
	if !testing.expect_value(t, len(paths), len(expected), loc) do return
	for path, i in paths {
		testing.expectf(t, support.path_equal(path, expected[i]), "%s isn't %s", path, expected[i], loc = loc)
	}
}

@(test)
tests__a_manifest_lists_its_suites_tests :: proc(t: ^testing.T) {
	testkit.begin(t)
	suite := suite_make()
	defer suite_destroy(&suite)
	suite_test(&suite, "static/a/one", RED, "", {{"expected.png", RED}})
	suite_test(&suite, "query/b/two", RED, "", {{"expected.json", RED}})
	write(suite_path(&suite, "suite/assets/x"), "")
	write(suite_path(&suite, "other/tests/static/c/three/style.json"), "{}")
	write(suite_path(&suite, "other/assets/y"), "")
	write(suite_path(&suite, "expectations/static/a/one/expected.png"), "")
	write(suite_path(&suite, "expectations/reasons.json"), `{"static/a/one": "why"}`)
	write(suite_path(&suite, "ignores.json"), `{"query/b/two": "skip - a reason"}`)
	write(suite_path(&suite, "allowed.json"), `{"static/a/one": {"allowed": 0.5, "reason": "why"}}`)
	manifest := suite_path(&suite, "manifest.json")
	write_manifest :: proc(manifest, extra: string) {
		write(
			manifest,
			strings.concatenate(
				{
					`{"suites": ["other", "suite"], "assets": ["shared", "suite/assets"], "expectations": "expectations", "allowed": ["allowed.json"], "ignores": ["ignores.json"]`,
					extra,
					`}`,
				},
				context.temp_allocator,
			),
		)
	}
	write_manifest(manifest, "")

	tests, err := load(manifest)
	defer tests_destroy(&tests)
	testing.expect_value(t, err, nil)
	if !testing.expect_value(t, len(tests), 3) do return
	testing.expect_value(t, tests[0].id, "query/b/two")
	testing.expect_value(t, tests[1].id, "static/a/one")
	testing.expect_value(t, tests[2].id, "static/c/three")
	for test in tests {
		testing.expect_value(t, test.level_of_detail, Level_Of_Detail.Gl_Js)
	}
	write_manifest(manifest, `, "level_of_detail": "map"`)
	{
		of_map, of_map_err := load(manifest)
		defer tests_destroy(&of_map)
		testing.expect_value(t, of_map_err, nil)
		for test in of_map {
			testing.expect_value(t, test.level_of_detail, Level_Of_Detail.Map)
		}
	}
	write_manifest(manifest, "")
	one := &tests[1]
	testing.expect(t, support.path_equal(one.dir, suite_path(&suite, "suite/tests/static/a/one")))
	expect_paths(t, one.assets[:], {suite_path(&suite, "suite/assets"), suite_path(&suite, "shared")})
	{
		files := test_case_expected_files(one, ".png")
		defer strings_destroy(&files)
		expect_paths(
			t,
			files[:],
			{
				suite_path(&suite, "suite/tests/static/a/one/expected.png"),
				suite_path(&suite, "expectations/static/a/one/expected.png"),
			},
		)
	}
	testing.expect_value(t, one.allowed, 0.5)
	testing.expect(t, test_case_skipped(&tests[0]))
	expect_paths(
		t,
		tests[2].assets[:],
		{suite_path(&suite, "other/assets"), suite_path(&suite, "shared"), suite_path(&suite, "suite/assets")},
	)
	testing.expect_value(t, tests[2].expectations, nil)

	write(suite_path(&suite, "ignores.json"), `{"static/a/gone": "a reason"}`)
	expect_load_error(t, manifest, "static/a/gone")
	write(suite_path(&suite, "ignores.json"), "{}")
	write(suite_path(&suite, "expectations/reasons.json"), "{}")
	expect_load_error(t, manifest, "static/a/one has expected images")
	write(suite_path(&suite, "expectations/reasons.json"), `{"static/a/one": " "}`)
	expect_load_error(t, manifest, "static/a/one has expected images")
	write(suite_path(&suite, "expectations/reasons.json"), `{"static/a/one": "why", "static/a/gone": "why"}`)
	expect_load_error(t, manifest, "gives a reason for static/a/gone")
	write(suite_path(&suite, "expectations/reasons.json"), `{"static/a/one": "why"}`)
	write(suite_path(&suite, "other/tests/static/a/one/style.json"), "{}")
	expect_load_error(t, manifest, "static/a/one is a test of two suites")
	write_manifest(manifest, `, "unknown": 1`)
	expect_load_error(t, manifest, "unknown field")
	testing.expect_value(t, os.remove_all(suite_path(&suite, "other")), nil)
	write_manifest(manifest, "")
	expect_load_error(t, manifest, "is missing: `mise deps install --force style-spec`")
}

// The JSON of `text`, in temp memory.
json_of :: proc(text: string, loc := #caller_location) -> serde_json.Value {
	value, err := serde_json.from_str(text, context.temp_allocator)
	fmt.assertf(err == nil, "%s isn't JSON", text, loc = loc)
	return value
}

// The options of a style whose `metadata.test` is the JSON `test`. Free them
// with `test_options_destroy`.
options_of :: proc(test: string) -> (options: Test_Options, err: Maybe(string)) {
	style := json_of(strings.concatenate({`{"metadata": {"test": `, test, `}}`}, context.temp_allocator))
	return parse_options(&style)
}

// `options_of`, which must parse.
expect_options :: proc(t: ^testing.T, test: string, loc := #caller_location) -> Test_Options {
	options, err := options_of(test)
	testing.expect_value(t, err, nil, loc)
	return options
}

// The error of `options_of`, which must fail; "" when it doesn't.
options_error :: proc(t: ^testing.T, test: string, loc := #caller_location) -> string {
	options, err := options_of(test)
	defer test_options_destroy(&options)
	message, failed := err.?
	testing.expectf(t, failed, "%s parses", test, loc = loc)
	return message
}

@(test)
tests__options_parse_from_metadata :: proc(t: ^testing.T) {
	testkit.begin(t)
	empty := json_of("{}")
	defaults, err := parse_options(&empty)
	defer test_options_destroy(&defaults)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, defaults.size, {512, 512})
	testing.expect_value(t, defaults.allowed, 0.00025)
	testing.expect_value(t, defaults.threshold, 0.1285)
	testing.expect(t, defaults.query == nil)
	testing.expect_value(t, defaults.map_mode, Map_Mode.Static)
	testing.expect_value(t, defaults.fade_duration, time.Duration(0))

	tile := expect_options(t, `{"mapMode": "tile", "width": 64, "pixelRatio": 2}`)
	defer test_options_destroy(&tile)
	testing.expect_value(t, tile.map_mode, Map_Mode.Tile)
	testing.expect_value(t, tile.size, {512, 512})
	testing.expect_value(t, tile.pixel_ratio, 2.0)
	queried := expect_options(t, `{"queryGeometry": [[1, 2], [3, 4]], "queryOptions": {"layers": ["a"]}}`)
	defer test_options_destroy(&queried)
	query, has_query := queried.query.?
	testing.expect(t, has_query)
	layers, has_layers := query.layers.?
	testing.expect(t, has_layers && slice.equal(layers[:], []string{"a"}))
	// A timed wait or a fade duration runs the test on the continuous map's
	// clock.
	timed := expect_options(t, `{"operations": [["wait", 100]]}`)
	defer test_options_destroy(&timed)
	testing.expect_value(t, timed.map_mode, Map_Mode.Continuous)
	testing.expect_value(t, timed.fade_duration, time.Duration(0))
	fading := expect_options(t, `{"fadeDuration": 100, "operations": [["idle"]]}`)
	defer test_options_destroy(&fading)
	testing.expect_value(t, fading.map_mode, Map_Mode.Continuous)
	testing.expect_value(t, fading.fade_duration, 100 * time.Millisecond)
	// GL JS's map fades nothing until an `idle` lets it go idle.
	busy := expect_options(t, `{"fadeDuration": 100}`)
	defer test_options_destroy(&busy)
	testing.expect_value(t, busy.map_mode, Map_Mode.Continuous)
	testing.expect_value(t, busy.fade_duration, time.Duration(0))
	later := options_error(t, `{"fadeDuration": 100, "operations": [["wait", 100], ["idle"]]}`)
	testing.expect(t, strings.has_prefix(later, "Unsupported"))
	testing.expect(t, strings.contains(options_error(t, `{"fadeDuration": -1}`), "fadeDuration"))
	report_ := expect_options(t, `{"width": 64, "pixelRatio": 2, "reportHeight": 16, "maxZoom": 3}`)
	defer test_options_destroy(&report_)
	testing.expect_value(t, report_.report_size, {128, 16})
	testing.expect_value(t, report_.max_zoom, 3.0)
	fractional := expect_options(t, `{"width": 90, "pixelRatio": 1.3, "reportHeight": 1}`)
	defer test_options_destroy(&fractional)
	testing.expect_value(t, fractional.report_size, {117, 1})
	testing.expect(t, strings.has_prefix(options_error(t, `{"width": "wide"}`), "Invalid metadata.test"))
	_ = options_error(t, `{"mapMode": "moving"}`)
}

// Parses the JSON array `text`'s operations. Free them with
// `operations_destroy`.
operations_of :: proc(text: string) -> (operations: [dynamic]Operation, err: Maybe(string)) {
	array, ok := json_of(text).(serde_json.Array)
	fmt.assertf(ok, "%s isn't an array", text)
	return parse_operations(([]serde_json.Value)(array[:]))
}

operations_destroy :: proc(operations: ^[dynamic]Operation) {
	support.destroy_all(operations[:], operation_destroy)
	delete(operations^)
	operations^ = nil
}

// The error of `operations_of`, which must fail; "" when it doesn't.
operations_error :: proc(t: ^testing.T, text: string, loc := #caller_location) -> string {
	operations, err := operations_of(text)
	defer operations_destroy(&operations)
	message, failed := err.?
	testing.expectf(t, failed, "%s parses", text, loc = loc)
	return message
}

expect_operation :: proc(t: ^testing.T, actual: ^Operation, expected: Operation, loc := #caller_location) {
	expected := expected
	testing.expectf(t, operation_equal(actual, &expected), "%v isn't %v", actual^, expected, loc = loc)
}

@(test)
tests__operations_parse :: proc(t: ^testing.T) {
	testkit.begin(t)
	operations, err := operations_of(
		`[
        ["wait"],
        ["idle"],
        ["wait", 80],
        ["sleep", "250"],
        ["setZoom", 3],
        ["setCenter", [10, 20]],
        ["removeFeatureState", {"source": "a"}],
        ["setFeatureState", {"source": "a", "sourceLayer": "b", "id": 7}, {"hover": true}],
        ["setTerrain"],
        ["setTileLodZoomShift", 2],
        ["setVerticalFieldOfView", 90],
        ["resize", 128, 64]
    ]`,
	)
	defer operations_destroy(&operations)
	testing.expect_value(t, err, nil)
	if !testing.expect_value(t, len(operations), 12) do return
	expect_operation(t, &operations[0], Operation_Wait{nil})
	expect_operation(t, &operations[1], Operation_Idle{})
	waited, waited_err := operations_of(`[["wait", "idle"]]`)
	defer operations_destroy(&waited)
	testing.expect_value(t, waited_err, nil)
	if !testing.expect_value(t, len(waited), 1) do return
	expect_operation(t, &waited[0], Operation_Idle{})
	expect_operation(t, &operations[2], Operation_Wait{80 * time.Millisecond})
	rest := operations[1:]
	expect_operation(t, &rest[2], Operation_Sleep(250 * time.Millisecond))
	expect_operation(t, &rest[3], Operation_Set_Camera{zoom = 3.0})
	camera, is_camera := rest[4].(Operation_Set_Camera)
	testing.expect(t, is_camera)
	center, has_center := camera.center.?
	testing.expect(t, has_center)
	testing.expect_value(t, center.lon, 10.0)
	testing.expect_value(t, center.lat, 20.0)
	all := Feature_Selector {
		source = "a",
	}
	expect_operation(t, &rest[5], Operation_Remove_Feature_State{feature = all, key = nil})
	set_state, is_set_state := rest[6].(Operation_Set_Feature_State)
	testing.expect(t, is_set_state)
	testing.expect_value(t, set_state.feature.source_layer, "b")
	testing.expect_value(t, set_state.feature.id, "7")
	expect_operation(t, &rest[7], Operation_Set_Terrain{nil})
	expect_operation(t, &rest[9], Operation_Set_Camera{fov = 90.0})
	expect_operation(t, &rest[10], Operation_Resize{128, 64})
	testing.expect(t, strings.contains(operations_error(t, `[["resize", 0, 64]]`), "positive integer"))

	testing.expect_value(t, operations_error(t, `[["frobnicate"]]`), "Unsupported operation: frobnicate")

	padded, padded_err := operations_of(
		`[["setPadding", {"top": 1, "left": 2, "bottom": 3, "right": 4}],
        ["easeTo", {"padding": {"top": 1, "left": 2, "bottom": 3, "right": 4}, "zoom": 2}]]`,
	)
	defer operations_destroy(&padded)
	padding_ := mln_engine.Edge_Insets {
		top    = 1.0,
		left   = 2.0,
		bottom = 3.0,
		right  = 4.0,
	}
	testing.expect_value(t, padded_err, nil)
	if !testing.expect_value(t, len(padded), 2) do return
	expect_operation(t, &padded[0], Operation_Set_Padding(padding_))
	expect_operation(
		t,
		&padded[1],
		Operation_Ease_To{camera = Camera{zoom = 2.0}, padding = padding_, duration = 500 * time.Millisecond},
	)
	testing.expect(t, strings.contains(operations_error(t, `[["setPadding", {"top": 1}]]`), "no left"))
	testing.expect(t, strings.has_prefix(operations_error(t, `[["sleep", 1e300]]`), "sleep takes"))
	testing.expect(t, strings.has_prefix(operations_error(t, `[["sleep", -1]]`), "sleep takes"))
	testing.expect_value(t, operations_error(t, `[["setZoom"]]`), "setZoom needs an argument 1")
	testing.expect_value(t, operations_error(t, `[["setZoom", "3"]]`), `setZoom's argument 1 is a number, not "3"`)
	testing.expect(t, strings.has_prefix(operations_error(t, `[{"wait": true}]`), "An operation is an array"))
}

@(test)
tests__tests_pass_fail_and_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	suite := suite_make()
	defer suite_destroy(&suite)
	suite_test(&suite, "static/passes", RED, "", {{"expected.png", RED}})
	suite_test(&suite, "static/fails", RED, "", {{"expected.png", BLUE}})
	suite_test(&suite, "static/matches-another", BLUE, "", {{"expected.png", RED}, {"expected-other.png", BLUE}})
	suite_test(&suite, "static/render-fails", {1, 2, 3, 4}, "", {{"expected.png", RED}})
	suite_test(&suite, "static/no-expected", RED, "", {})
	suite_test(&suite, "static/ignored", RED, "", {{"expected.png", BLUE}})
	suite_test(&suite, "static/stale-ignore", RED, "", {{"expected.png", RED}})
	suite_test(&suite, "static/skipped", RED, "", {{"expected.png", BLUE}})
	suite_test(&suite, "static/overridden", RED, "", {{"expected.png", BLUE}})
	red := solid_png({2, 2}, RED)
	write(suite_path(&suite, "expectations/static/overridden/expected.png"), red)
	suite_test(&suite, "static/stale-override", RED, "", {{"expected.png", RED}})
	write(suite_path(&suite, "expectations/static/stale-override/expected.png"), red)
	write(
		suite_path(&suite, "expectations/reasons.json"),
		`{"static/overridden": "why", "static/stale-override": "why"}`,
	)
	result := suite_run(
		t,
		&suite,
		`{"static/ignored": "a reason", "static/stale-ignore": "a reason", "static/skipped": "skip - a reason"}`,
	)
	defer run_result_destroy(&result)

	testing.expect_value(t, status(&result, "static/passes"), Status.Passed)
	testing.expect_value(t, status(&result, "static/fails"), Status.Failed)
	testing.expect_value(t, status(&result, "static/matches-another"), Status.Passed)
	testing.expect_value(t, status(&result, "static/render-fails"), Status.Errored)
	testing.expect_value(t, error(&result, "static/render-fails"), "Rendering failed: mock render failure")
	testing.expect_value(t, error(&result, "static/no-expected"), "The test has no expected image")
	testing.expect_value(t, status(&result, "static/overridden"), Status.Passed)
	testing.expect(t, !result_of(&result, "static/overridden").unneeded_expectations)
	testing.expect(t, result_of(&result, "static/stale-override").unneeded_expectations)
	testing.expect_value(t, result.statistics.unneeded_expectations, 1)
	for found in result.results {
		testing.expect(t, found.id != "static/skipped")
	}
	testing.expect_value(t, result.statistics.passed, 4)
	testing.expect_value(t, result.statistics.failed, 1)
	testing.expect_value(t, result.statistics.errored, 2)
	testing.expect_value(t, result.statistics.ignored, 1)
	testing.expect_value(t, result.statistics.ignored_passed, 1)
	testing.expect(t, !run_result_passed(&result))

	report_, report_err := os.read_entire_file(suite_path(&suite, "out/manifest.html"), context.temp_allocator)
	testing.expect_value(t, report_err, nil)
	html := string(report_)
	testing.expect(t, strings.contains(html, "static/fails") && !strings.contains(html, "static/ignored"))
	testing.expect(t, strings.contains(html, `<img width="2" height="2" src="data:image/png;base64,`))
	testing.expect(t, strings.contains(html, `data-alt-src="data:image/png;base64,`))
	for file in ([?]string{"actual.png", "expected.png", "diff.png"}) {
		path := support.path_join(suite_path(&suite, "out/static/fails"), file, context.temp_allocator)
		testing.expectf(t, os.is_file(path), "%s", file)
	}
	testing.expect(t, !os.exists(suite_path(&suite, "out/static/passes")))
	testing.expect(t, os.is_file(suite_path(&suite, "out/static/no-expected/actual.png")))
	text, text_err := os.read_entire_file(suite_path(&suite, "out/manifest.json"), context.temp_allocator)
	testing.expect_value(t, text_err, nil)
	json_ := json_of(string(text))
	results, results_err := serde_json.read_list(
		json_,
		test_result_from_json,
		proc(item: ^Test_Result, allocator: runtime.Allocator) {test_result_destroy(item)},
	)
	defer {
		support.destroy_list(&results, test_result_destroy)
	}
	testing.expect_value(t, results_err, nil)
	if !testing.expect_value(t, len(results), len(result.results)) do return
	for &read, i in results {
		testing.expectf(t, test_result_equal(&read, &result.results[i]), "%v isn't %v", read, result.results[i])
	}
}

// How many of the suite's calls are `call`.
calls_count :: proc(suite: ^Suite, call: string) -> (count: int) {
	for made in suite.calls.calls {
		if made == call {
			count += 1
		}
	}
	return
}

@(test)
tests__operations_run_in_order_from_the_styles_camera :: proc(t: ^testing.T) {
	testkit.begin(t)
	suite := suite_make()
	defer suite_destroy(&suite)
	operations := `, "operations": [["setPaintProperty", "background", "background-color", "white"], ["wait"]]`
	suite_test(&suite, "runtime/white", RED, operations, {{"expected.png", WHITE}})
	invalid := `, "operations": [["setPaintProperty", "background", "background-color", 5]]`
	suite_test(&suite, "runtime/invalid-value", RED, invalid, {{"expected.png", RED}})
	missing := `, "operations": [["setPaintProperty", "missing", "background-color", "white"]]`
	suite_test(&suite, "runtime/missing-layer", RED, missing, {{"expected.png", RED}})
	suite_test(&suite, "runtime/unknown", RED, `, "operations": [["frobnicate"]]`, {{"expected.png", RED}})
	result := suite_run(t, &suite, "{}")
	defer run_result_destroy(&result)

	testing.expect_value(t, status(&result, "runtime/white"), Status.Passed)
	testing.expect_value(t, status(&result, "runtime/invalid-value"), Status.Passed)
	testing.expect_value(t, error(&result, "runtime/missing-layer"), "Layer not found: missing")
	testing.expect_value(t, error(&result, "runtime/unknown"), "Unsupported operation: frobnicate")
	white := []string{"reset", "camera Some(1.0)", `set background background-color "white"`, "Wait(None)", "render"}
	calls := suite.calls.calls[:]
	found := false
	for i := 0; i + len(white) <= len(calls); i += 1 {
		found ||= slice.equal(calls[i:][:len(white)], white)
	}
	testing.expectf(t, found, "%v", calls)
}

@(test)
tests__source_replace_renders_with_the_sources_swapped :: proc(t: ^testing.T) {
	testkit.begin(t)
	suite := suite_make()
	defer suite_destroy(&suite)
	replace := `, "source-replace": [{"replace": "a", "with": "b"}]`
	suite_test(&suite, "static/replace", RED, replace, {{"expected.png", RED}})
	result := suite_run(t, &suite, "{}")
	defer run_result_destroy(&result)
	testing.expect_value(t, status(&result, "static/replace"), Status.Passed)
	testing.expect_value(t, calls_count(&suite, "reset"), 2)
}

@(test)
tests__tile_mode_puts_the_tiles_together :: proc(t: ^testing.T) {
	testkit.begin(t)
	suite := suite_make()
	defer suite_destroy(&suite)
	suite_test(&suite, "static/tiles", RED, `, "mapMode": "tile"`, {})
	write(suite_path(&suite, "suite/tests/static/tiles/expected.png"), solid_png({1024, 512}, RED))
	result := suite_run(t, &suite, "{}")
	defer run_result_destroy(&result)
	testing.expectf(
		t,
		status(&result, "static/tiles") == .Passed,
		"%v: %s",
		status(&result, "static/tiles"),
		error(&result, "static/tiles"),
	)
	testing.expect_value(t, calls_count(&suite, "render"), 2)
}

@(test)
tests__query_tests_compare_features :: proc(t: ^testing.T) {
	testkit.begin(t)
	suite := suite_make()
	defer suite_destroy(&suite)
	query := `, "queryGeometry": [1, 1]`
	suite_test(&suite, "query/empty", RED, query, {})
	write(suite_path(&suite, "suite/tests/query/empty/expected.json"), "[]")
	suite_test(&suite, "query/one", RED, query, {})
	write(suite_path(&suite, "suite/tests/query/one/expected.json"), `[{"type": "Feature"}]`)
	result := suite_run(t, &suite, "{}")
	defer run_result_destroy(&result)
	testing.expect_value(t, status(&result, "query/empty"), Status.Passed)
	testing.expect_value(t, status(&result, "query/one"), Status.Failed)
	testing.expect(t, !os.exists(suite_path(&suite, "out/query/empty")))
	testing.expect(t, os.is_file(suite_path(&suite, "out/query/one/actual.json")))
	diff, has_diff := result_of(&result, "query/one").query_diff.?
	testing.expect(t, has_diff && strings.contains(diff, "Feature"))
}

@(test)
tests__a_self_check_passes_only_when_every_test_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	suite := suite_make()
	defer suite_destroy(&suite)
	suite_test(&suite, "static/a", RED, "", {{"expected.png", RED}})
	suite_test(&suite, "static/b", RED, `, "queryGeometry": [1, 1]`, {})
	write(suite_path(&suite, "suite/tests/static/b/expected.json"), "[]")
	arguments := arguments_make(suite_manifest(&suite, `{"static/a": "a reason"}`), suite_path(&suite, "out"))
	defer arguments_destroy(&arguments)
	arguments.self_check = true
	{
		result, err := run(&arguments, nil)
		defer run_result_destroy(&result)
		testing.expect_value(t, err, nil)
		testing.expect(t, run_result_passed(&result))
	}
	testing.expect_value(t, len(suite.calls.calls), 0)

	suite_test(&suite, "static/c", RED, `, "operations": [["frobnicate"]]`, {{"expected.png", RED}})
	result, err := run(&arguments, nil)
	defer run_result_destroy(&result)
	testing.expect_value(t, err, nil)
	testing.expect(t, !run_result_passed(&result))
}

@(test)
tests__arguments_parse :: proc(t: ^testing.T) {
	testkit.begin(t)
	command, err := parse_arguments(
		{"--manifest", "m.json", "--output=out", "--filter", "^a/", "--jobs", "4", "--timeout", "0"},
	)
	defer command_destroy(&command)
	testing.expect_value(t, err, nil)
	arguments, is_run := command.(Arguments)
	testing.expect(t, is_run)
	testing.expect(t, support.path_equal(arguments.manifest, "m.json"))
	testing.expect(t, support.path_equal(arguments.output, "out"))
	testing.expect_value(t, arguments.filter, "^a/")
	testing.expect_value(t, arguments.jobs, 4)
	testing.expect_value(t, arguments.timeout, nil)
	{
		help, help_err := parse_arguments({"-h"})
		defer command_destroy(&help)
		testing.expect_value(t, help_err, nil)
		_, is_help := help.(Command_Help)
		testing.expect(t, is_help)
	}
	// The error of `args`, which must not parse; "" when they do.
	failure :: proc(t: ^testing.T, args: []string, loc := #caller_location) -> string {
		command_, command_err := parse_arguments(args)
		defer command_destroy(&command_)
		message, failed := command_err.?
		testing.expect(t, failed, loc = loc)
		return message
	}
	testing.expect_value(t, failure(t, {"--output", "out"}), "--manifest is required")
	testing.expect_value(t, failure(t, {"--jobs"}), "--jobs needs a value")
	testing.expect_value(t, failure(t, {"--frobnicate"}), `unknown option "--frobnicate"`)
	_ = failure(t, {"--manifest", "m", "--output", "o", "--timeout", "1e300"})
}

@(test)
tests__the_timeout_scale_multiplies_the_default_timeout :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, default_timeout(nil), 60 * time.Second)
	testing.expect_value(t, default_timeout("3"), 180 * time.Second)
	testing.expect_value(t, default_timeout("0"), 60 * time.Second)
	testing.expect_value(t, default_timeout("101"), 60 * time.Second)
	testing.expect_value(t, default_timeout("slow"), 60 * time.Second)
}

// A test that runs out of time, and who frees the map and the factory.

// What the maps of a test did.
Late_Map_Calls :: struct {
	dumps:     int,
	destroyed: int,
	factories: int, // how many factories were dropped
}

// A map that finds its test out of time when it renders.
Late_Map :: struct {
	test_map:  Test_Map,
	calls:     ^Late_Map_Calls, // Borrowed: valid until the test ends.
	warm_up:   bool,
	allocator: runtime.Allocator, // Of the box.
}

@(rodata)
late_map_vtable := Test_Map_VTable {
	reset = proc(self: ^Test_Map, options: ^Test_Options, style: string) -> Map_Error {
		container_of(self, Late_Map, "test_map").warm_up = style == WARM_UP_STYLE
		return nil
	},
	default_camera = proc(self: ^Test_Map) -> (camera: Camera, err: Map_Error) {return {}, nil},
	apply = proc(self: ^Test_Map, operation: ^Operation) -> Map_Error {return nil},
	render = proc(
		self: ^Test_Map,
		allocator: runtime.Allocator,
	) -> (
		image: mln_style.Premultiplied_Image,
		err: Map_Error,
	) {
		if container_of(self, Late_Map, "test_map").warm_up {
			return mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1}, allocator), nil
		}
		doing("while drawing the still image")
		timed_out := check_deadline().? or_else {}
		message := test_timed_out_message(&timed_out, context.temp_allocator)
		doing(nil)
		return {}, Map_Error_Failed(message)
	},
	tile_cover = proc(
		self: ^Test_Map,
		camera: ^Camera,
		zoom: u8,
		allocator: runtime.Allocator,
	) -> (
		tiles: [dynamic]Tile_Id,
		err: Map_Error,
	) {return nil, Map_Error_Unsupported("tiles")},
	query = proc(
		self: ^Test_Map,
		query: ^Query,
		allocator: runtime.Allocator,
	) -> (
		features: [dynamic]mln_engine.Tile_Feature,
		err: Map_Error,
	) {return nil, Map_Error_Unsupported("queries")},
	padding = proc(self: ^Test_Map) -> (padding: mln_engine.Edge_Insets, err: Map_Error) {return {}, nil},
	dump_debug_logs = proc(self: ^Test_Map) {container_of(self, Late_Map, "test_map").calls.dumps += 1},
	destroy = proc(self: ^Test_Map) {
		late := container_of(self, Late_Map, "test_map")
		late.calls.destroyed += 1
		free(late, late.allocator)
	},
}

late_map_factory :: proc(calls: ^Late_Map_Calls) -> Map_Factory {
	call :: proc(
		env: rawptr,
		config: ^Map_Config,
		allocator: runtime.Allocator,
	) -> (
		map_: ^Test_Map,
		err: Maybe(string),
	) {
		late := new(Late_Map, allocator)
		late^ = Late_Map {
			test_map = {vtable = &late_map_vtable},
			calls = (^^Late_Map_Calls)(env)^,
			allocator = allocator,
		}
		return &late.test_map, nil
	}
	return support.closure_create(calls, call, proc(env: ^^Late_Map_Calls) {env^.factories += 1})
}

@(test)
port__runner__a_test_out_of_time_reports_what_it_was_doing :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	path := support.path_join(dir, "style.json", context.temp_allocator)
	testing.expect_value(t, os.write_entire_file(path, "{}"), nil)
	arguments := arguments_make("", dir)
	defer arguments_destroy(&arguments)
	arguments.timeout = time.Duration(0)
	calls: Late_Map_Calls
	runner := runner_make(&arguments, late_map_factory(&calls))
	test := Test_Case {
		id  = "static/late",
		dir = dir,
	}
	result := runner_run(&runner, &test)
	defer test_result_destroy(&result)
	testing.expect_value(t, result.status, Status.Errored)
	testing.expect_value(t, result.error, "Test timed out after 0 s (--timeout) while drawing the still image")
	testing.expect_value(t, testkit.maybe(remaining()), nil)
	// The warm-up's map, whose limit is its own, and the test's.
	testing.expect_value(t, calls, Late_Map_Calls{dumps = 1, destroyed = 2, factories = 0})
	runner_destroy(&runner)
	testing.expect_value(t, calls.factories, 1)
}

// What a run makes of a worker that dies, and what a worker leaves in the work
// directory.

// `path` under `dir`, in temp memory.
at :: proc(dir, path: string) -> string {
	return support.path_join(dir, path, context.temp_allocator)
}

// Writes a manifest of the tests `static/a` and `static/b`, each of one pixel,
// to `dir`, and returns the arguments of a self-check of them. Free them with
// `arguments_destroy`.
self_check_arguments :: proc(dir: string) -> Arguments {
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1}, context.temp_allocator)
	png_ := mln_engine.encode_png(&image, context.temp_allocator)
	for id in ([?]string{"static/a", "static/b"}) {
		test_dir := at(at(dir, "suite/tests"), id)
		write(at(test_dir, "style.json"), "{}")
		write(at(test_dir, "expected.png"), string(png_[:]))
	}
	write(at(dir, "manifest.json"), `{"suites": ["suite"]}`)
	arguments := arguments_make(at(dir, "manifest.json"), at(dir, "out"))
	arguments.self_check = true
	return arguments
}

// The dead worker is a shell script, which Windows doesn't run by its name.
when ODIN_OS != .Windows {
	@(test)
	port__jobs__a_dead_worker_errors_the_test_it_ran :: proc(t: ^testing.T) {
		testkit.begin(t)
		dir := testkit.temp_dir(t)
		// The first worker takes the first test, says something and dies; the others
		// find nothing to do.
		written := os.write_entire_file(
			at(dir, "worker.sh"),
			`#!/bin/sh
PATH=/usr/bin:/bin
[ "$1" = "--render-test-worker" ] && [ "$(uname)" != Darwin -o "$MTL_SHADER_CACHE_DISABLE" = "1" ] || exit 3
if mkdir "$2/died" 2>/dev/null; then
  printf %s $$ > "$2/claims/0"
  echo "some words" >&2
  kill -KILL $$
fi
`,
			os.Permissions_All,
		)
		testing.expect_value(t, written, nil)
		arguments := self_check_arguments(dir)
		defer arguments_destroy(&arguments)
		arguments.jobs = 2
		arguments.worker_program = strings.clone(at(dir, "worker.sh"), arguments.allocator)
		result, err := run(&arguments, nil)
		defer run_result_destroy(&result)
		testing.expect_value(t, err, nil)
		testing.expect(t, !run_result_passed(&result))
		if !testing.expect_value(t, len(result.results), 2) do return
		testing.expect_value(t, result.results[0].error, "The worker running this test exited (signal: 9 (SIGKILL))")
		testing.expect_value(t, result.results[1].error, "No worker ran this test: the workers exited (see above)")
		testing.expect(t, !os.exists(at(dir, "out/.render-test-jobs")))
	}
}

@(test)
port__jobs__a_worker_runs_the_tests_that_no_other_took :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	arguments := self_check_arguments(dir)
	defer arguments_destroy(&arguments)
	tests, err := load(arguments.manifest)
	defer {
		support.destroy_list(&tests, test_case_destroy)
	}
	testing.expect_value(t, err, nil)
	if !testing.expect_value(t, len(tests), 2) do return
	arguments_json := serde_json.write_document(&arguments, arguments_to_json, allocator = context.temp_allocator)
	tests_json := serde_json.write_document_list(tests[:], test_case_to_json, allocator = context.temp_allocator)
	write(
		at(dir, "jobs/run.json"),
		strings.concatenate({`{"arguments":`, arguments_json, `,"tests":`, tests_json, `}`}, context.temp_allocator),
	)
	write(at(dir, "jobs/claims/0"), "1")
	testing.expect_value(t, common.make_directories(at(dir, "jobs/results")), nil)

	testing.expect_value(t, run_worker(at(dir, "jobs"), nil), 0)
	testing.expect(t, !os.exists(at(dir, "jobs/results/0")))
	pid, pid_err := os.read_entire_file(at(dir, "jobs/claims/1"), context.temp_allocator)
	testing.expect_value(t, pid_err, nil)
	testing.expect_value(t, string(pid), fmt.tprintf("%d", os.get_pid()))
	bytes_, read_err := os.read_entire_file(at(dir, "jobs/results/1"), context.temp_allocator)
	testing.expect_value(t, read_err, nil)
	result, json_err := serde_json.read_document(string(bytes_), test_result_from_json)
	defer test_result_destroy(&result)
	testing.expect(t, json_err == nil)
	testing.expect_value(t, result.id, "static/b")
	testing.expect_value(t, result.status, Status.Passed)

	testing.expect_value(t, run_worker(at(dir, "nothing"), nil), 1)
}

// What the runner makes of a render whose rows differ, which the images of
// `Mock_Map`, of one color, don't show.

ROWS_PADDING :: mln_engine.Edge_Insets {
	top    = 4,
	left   = 6,
	bottom = 12,
	right  = 2,
}

// A map whose render has a color of its own in each row, and another set of
// colors when the style's source "a" loads "a".
Rows_Map :: struct {
	test_map:  Test_Map,
	size:      mln_style.Size,
	a:         bool,
	allocator: runtime.Allocator, // Of the box.
}

// Returns memory from `allocator`; free it with `mln_style.bitmap_image_destroy`.
rows :: proc(size: mln_style.Size, a: bool, allocator: runtime.Allocator) -> mln_style.Premultiplied_Image {
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, size, allocator)
	for &channel, i in image.data {
		row := u8(u32(i) / (4 * size.width))
		channel = [4]u8{255 - 5 * row, 255 if a else 0, 5 * row, 255}[i % 4]
	}
	return image
}

@(rodata)
rows_map_vtable := Test_Map_VTable {
	reset = proc(self: ^Test_Map, options: ^Test_Options, style: string) -> Map_Error {
		map_ := container_of(self, Rows_Map, "test_map")
		map_.size = {
			support.saturating_cast(u32, f32(options.size.width) * options.pixel_ratio),
			support.saturating_cast(u32, f32(options.size.height) * options.pixel_ratio),
		}
		if style != WARM_UP_STYLE {
			sources := serde_json.value_index(json_of(style), "sources")
			data, _ := serde_json.value_as_str(serde_json.value_index(serde_json.value_index(sources, "a"), "data"))
			map_.a = data == "a"
		}
		return nil
	},
	default_camera = proc(self: ^Test_Map) -> (camera: Camera, err: Map_Error) {return {}, nil},
	apply = proc(self: ^Test_Map, operation: ^Operation) -> Map_Error {return nil},
	render = proc(
		self: ^Test_Map,
		allocator: runtime.Allocator,
	) -> (
		image: mln_style.Premultiplied_Image,
		err: Map_Error,
	) {
		map_ := container_of(self, Rows_Map, "test_map")
		return rows(map_.size, map_.a, allocator), nil
	},
	tile_cover = proc(
		self: ^Test_Map,
		camera: ^Camera,
		zoom: u8,
		allocator: runtime.Allocator,
	) -> (
		tiles: [dynamic]Tile_Id,
		err: Map_Error,
	) {return nil, Map_Error_Unsupported("tiles")},
	query = proc(
		self: ^Test_Map,
		query: ^Query,
		allocator: runtime.Allocator,
	) -> (
		features: [dynamic]mln_engine.Tile_Feature,
		err: Map_Error,
	) {return nil, Map_Error_Unsupported("queries")},
	padding = proc(self: ^Test_Map) -> (padding: mln_engine.Edge_Insets, err: Map_Error) {return ROWS_PADDING, nil},
	destroy = proc(self: ^Test_Map) {
		map_ := container_of(self, Rows_Map, "test_map")
		free(map_, map_.allocator)
	},
}

rows_map_factory :: proc() -> Map_Factory {
	call :: proc(
		env: rawptr,
		config: ^Map_Config,
		allocator: runtime.Allocator,
	) -> (
		map_: ^Test_Map,
		err: Maybe(string),
	) {
		made := new(Rows_Map, allocator)
		made^ = Rows_Map {
			test_map = {vtable = &rows_map_vtable},
			allocator = allocator,
		}
		return &made.test_map, nil
	}
	return support.closure_create(struct{}{}, call)
}

// The PNG of `image`, in temp memory.
png_of :: proc(image: ^mln_style.Premultiplied_Image) -> string {
	png_ := mln_engine.encode_png(image, context.temp_allocator)
	return string(png_[:])
}

@(test)
port__runner__the_report_is_the_bottom_left_of_the_padded_render :: proc(t: ^testing.T) {
	testkit.begin(t)
	suite := suite_make()
	defer suite_destroy(&suite)
	// 32 x 32 logical pixels at a ratio of 1.5, and a report of 28 x 20 physical
	// ones: 18.7 x 13.3 logical.
	report_ := `, "width": 32, "height": 32, "pixelRatio": 1.5, "reportWidth": 28, "reportHeight": 20`
	image := rows({48, 48}, true, context.temp_allocator)
	padded := rows({48, 48}, true, context.temp_allocator)
	draw(&padded, 1.5, ROWS_PADDING)
	cut :: proc(image: ^mln_style.Premultiplied_Image) -> string {
		part := mln_style.bitmap_image_make(mln_style.Premultiplied, {28, 20}, context.temp_allocator)
		for row in 0 ..< 20 {
			copy(part.data[row * 28 * 4:][:28 * 4], image.data[(row + 28) * 48 * 4:][:28 * 4])
		}
		return png_of(&part)
	}
	// Written by hand: `suite_test` gives the size itself.
	write_test :: proc(suite: ^Suite, id, options, expected: string) {
		dir := support.path_join(suite_path(suite, "suite/tests"), id, context.temp_allocator)
		write(
			support.path_join(dir, "style.json", context.temp_allocator),
			strings.concatenate(
				{`{"metadata": {"test": {"allowed": 0`, options, `}}, "sources": {"a": {"data": "a"}}}`},
				context.temp_allocator,
			),
		)
		write(support.path_join(dir, "expected.png", context.temp_allocator), expected)
	}
	write_test(&suite, "static/part", report_, cut(&image))
	padding_ := strings.concatenate({report_, `, "showPadding": true`}, context.temp_allocator)
	write_test(&suite, "static/padded", padding_, cut(&padded))
	too_large := `, "width": 32, "height": 32, "reportWidth": 33, "reportHeight": 1`
	write_test(&suite, "static/too-large", too_large, cut(&image))

	arguments := arguments_make(suite_manifest(&suite, "{}"), suite_path(&suite, "out"))
	defer arguments_destroy(&arguments)
	result, err := run(&arguments, rows_map_factory())
	defer run_result_destroy(&result)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, error(&result, "static/part"), "")
	testing.expect_value(t, status(&result, "static/part"), Status.Passed)
	testing.expect_value(t, result_of(&result, "static/part").image_size, [2]u32{19, 13})
	testing.expect_value(t, status(&result, "static/padded"), Status.Passed)
	testing.expect_value(t, error(&result, "static/too-large"), "The report, 33x1, is larger than the render, 32x32")
}

@(test)
port__runner__an_expectation_that_one_of_the_renders_needs_is_needed :: proc(t: ^testing.T) {
	testkit.begin(t)
	suite := suite_make()
	defer suite_destroy(&suite)
	size := mln_style.Size{2, 2}
	first, swapped := rows(size, true, context.temp_allocator), rows(size, false, context.temp_allocator)
	// The first render matches the manifest's image alone, and the one with the
	// sources swapped the test's own.
	suite_test(&suite, "static/replace", RED, `, "source-replace": [{"replace": "a", "with": "b"}]`, {})
	write(suite_path(&suite, "suite/tests/static/replace/expected.png"), png_of(&swapped))
	write(suite_path(&suite, "expectations/static/replace/expected.png"), png_of(&first))
	write(suite_path(&suite, "expectations/reasons.json"), `{"static/replace": "why"}`)

	arguments := arguments_make(suite_manifest(&suite, "{}"), suite_path(&suite, "out"))
	defer arguments_destroy(&arguments)
	result, err := run(&arguments, rows_map_factory())
	defer run_result_destroy(&result)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, error(&result, "static/replace"), "")
	testing.expect_value(t, status(&result, "static/replace"), Status.Passed)
	testing.expect(t, !result_of(&result, "static/replace").unneeded_expectations)
	testing.expect_value(t, result.statistics.unneeded_expectations, 0)
}

@(test)
port__runner__a_continuous_test_shows_the_style_before_its_operations :: proc(t: ^testing.T) {
	testkit.begin(t)
	suite := suite_make()
	defer suite_destroy(&suite)
	suite_test(&suite, "runtime/timed", RED, `, "operations": [["wait", 100]]`, {{"expected.png", RED}})
	result := suite_run(t, &suite, "{}")
	defer run_result_destroy(&result)
	testing.expect_value(t, status(&result, "runtime/timed"), Status.Passed)
	expected := []string{"reset", "camera Some(1.0)", "Wait(None)", "Wait(Some(100ms))", "render"}
	calls := suite.calls.calls[:]
	testing.expectf(t, slice.equal(calls, expected), "%v", calls)
}

@(test)
port__runner__a_map_is_made_for_the_tests_options :: proc(t: ^testing.T) {
	testkit.begin(t)
	suite := suite_make()
	defer suite_destroy(&suite)
	options := `, "pixelRatio": 1.5, "fadeDuration": 100, "operations": [["idle"]], "crossSourceCollisions": false,
		"terrainSkirtLength": "none", "maxPitch": 85, "maxZoom": 12`
	suite_test(&suite, "static/options", RED, options, {})
	write(suite_path(&suite, "suite/assets/x"), "")
	arguments := arguments_make(suite_manifest(&suite, "{}"), suite_path(&suite, "out"))
	defer arguments_destroy(&arguments)
	arguments.tile_worker_codec = 2

	// What the factory was last asked for: the warm-up's map comes first.
	Asked :: struct {
		config: Map_Config, // Without its `assets`, which it doesn't own.
		suite:  string, // The path of the suite's assets. Borrowed: valid until the test ends.
		assets: bool, // Whether the assets were the suite's alone.
	}
	asked := Asked {
		suite = suite_path(&suite, "suite/assets"),
	}
	call :: proc(
		env: rawptr,
		config: ^Map_Config,
		allocator: runtime.Allocator,
	) -> (
		map_: ^Test_Map,
		err: Maybe(string),
	) {
		asked := (^^Asked)(env)^
		asked.config = config^
		asked.config.assets = nil
		asked.assets = len(config.assets) == 1 && support.path_equal(config.assets[0], asked.suite)
		return nil, "no map"
	}
	result, err := run(&arguments, support.closure_create(&asked, call))
	defer run_result_destroy(&result)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, error(&result, "static/options"), "Failed to create the map: no map")
	config := &asked.config
	testing.expect_value(t, config.map_mode, Map_Mode.Continuous)
	testing.expect_value(t, config.fade_duration, 100 * time.Millisecond)
	testing.expect_value(t, config.size, {2, 2})
	testing.expect_value(t, config.pixel_ratio, 1.5)
	testing.expect(t, !config.cross_source_collisions)
	testing.expect_value(t, config.terrain_skirt_length, Terrain_Skirt_Length.None)
	testing.expect_value(t, config.max_pitch, 85.0)
	testing.expect_value(t, config.max_zoom, 12.0)
	testing.expect_value(t, config.tile_worker_codec, 2)
	testing.expect(t, asked.assets)
}

@(test)
port__lib__main_exits_with_the_status_of_its_run :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	arguments := self_check_arguments(dir)
	defer arguments_destroy(&arguments)
	manifest, out := at(dir, "manifest.json"), at(dir, "out")
	self_check := []string{"--manifest", manifest, "--output", out, "--self-check"}
	testing.expect_value(t, main_(self_check, nil), 0)
	testing.expect(t, os.is_file(at(dir, "out/manifest.html")))
	testing.expect_value(t, os.remove(at(dir, "suite/tests/static/b/expected.png")), nil)
	testing.expect_value(t, main_(self_check, nil), 1)
	testing.expect_value(t, main_({"--manifest", at(dir, "none.json"), "--output", out}, nil), 2)
	testing.expect_value(t, main_({"--manifest", manifest}, nil), 2)
	testing.expect_value(t, main_({"--help"}, nil), 0)
	testing.expect_value(t, main_({WORKER_FLAG, at(dir, "nothing")}, nil), 1)
}

// Runs the calling test, `name`, again in a process of its own with `env` in its
// environment, and returns what it printed after a line's end.
rerun :: proc(t: ^testing.T, name: string, env: []string = nil, loc := #caller_location) -> string {
	child, ok := testkit.child_run(t, {name}, env, loc = loc)
	if !ok do return ""
	testing.expectf(t, child.exited && child.exit_code == 0, "%s", child.output, loc = loc)
	return strings.concatenate({"\n", child.output}, context.temp_allocator)
}

// Warnings and errors of every target reach stderr, and what the runner and the
// engine's debug dump log at INFO, each as a line of its level in five columns,
// its target, message and fields.
@(test)
port__lib__the_log_goes_to_stderr_as_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	if testkit.in_child_run() {
		log_to_stderr()
		support.log_event(.Info, "render_test", "one")
		support.log_event(.Info, "render_test::runner", "two", {"test", i64(-2)}, {"none", nil}, {"ratio", f64(1)})
		support.log_event(.Info, "mln_engine::general", "three")
		support.log_event(.Info, "mln_engine::timing", "four")
		support.log_event(.Warn, "mln_engine::storage", "five", {"retry", true})
		support.log_event(.Error, "regex", "six", {"name", support.Str("a b")}, {"path", string("c d")})
		support.log_event(.Debug, "render_test", "hidden 1")
		support.log_event(.Info, "mln_engine", "hidden 2")
		support.log_event(.Info, "mln_engine::generals", "hidden 3")
		support.log_event(.Info, "mln_engine::render", "hidden 4")
		support.log_event(.Info, "a::render_test", "hidden 5")
		return
	}
	output := rerun(t, #procedure)
	// Each line by itself, as the test runner logs from another thread.
	lines := [?]string {
		"\n INFO render_test: one\n",
		"\n INFO render_test::runner: two test=-2 ratio=1.0\n",
		"\n INFO mln_engine::general: three\n",
		"\n INFO mln_engine::timing: four\n",
		"\n WARN mln_engine::storage: five retry=true\n",
		"\nERROR regex: six name=\"a b\" path=c d\n",
	}
	for line in lines {
		testing.expectf(t, strings.contains(output, line), "%q is not in\n%s", line, output)
	}
	testing.expect(t, !strings.contains(output, "hidden"), output)
}

@(test)
port__lib__the_log_stays_with_the_subscriber_the_program_has :: proc(t: ^testing.T) {
	testkit.begin(t)
	if testkit.in_child_run() {
		capture := support.capture_make()
		defer support.capture_destroy(&capture)
		subscriber := support.capture_subscriber(&capture)
		if !testing.expect(t, support.log_set_global(&subscriber)) do return
		log_to_stderr()
		support.log_event(.Error, "render_test", "for the first")
		testing.expect_value(t, len(capture.events), 1)
		return
	}
	output := rerun(t, #procedure)
	testing.expect(t, !strings.contains(output, "for the first"), output)
}

// A variable that is set, to nothing too, names the directory; one that isn't
// leaves it where the test was built.
@(test)
port__lib__the_environment_names_the_directories :: proc(t: ^testing.T) {
	testkit.begin(t)
	if testkit.in_child_run() {
		testing.expect_value(t, test_output_dir("tmpdir", context.temp_allocator), "/an output")
		testing.expect_value(t, package_dir("built", context.temp_allocator), "a/package")
		for variable in ([]string{"MLN_TEST_OUTPUT", "CARGO_MANIFEST_DIR"}) {
			testing.expect_value(t, os.set_env(variable, ""), nil)
		}
		testing.expect_value(t, test_output_dir("tmpdir", context.temp_allocator), "")
		testing.expect_value(t, package_dir("built", context.temp_allocator), "")
		for variable in ([]string{"MLN_TEST_OUTPUT", "CARGO_MANIFEST_DIR"}) {
			testing.expect(t, os.unset_env(variable), variable)
		}
		testing.expect_value(t, test_output_dir("tmpdir", context.temp_allocator), "tmpdir")
		testing.expect_value(t, package_dir("built", context.temp_allocator), "built")
		return
	}
	rerun(t, #procedure, {"MLN_TEST_OUTPUT=/an output", "CARGO_MANIFEST_DIR=a/package"})
}
