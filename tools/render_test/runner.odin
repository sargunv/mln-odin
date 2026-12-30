package mln_tools_render_test

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import regex "mln:third_party/regex"
import serde_json "mln:third_party/serde_json"
import common "mln:tools/common"

// The target of this file's events.
@(private = "file")
LOG_TARGET_RUNNER :: "render_test::runner"

// What a run left: a result for each test that ran, in id order. Free it with
// `run_result_destroy`.
Run_Result :: struct {
	results:    [dynamic]Test_Result, // Owned.
	statistics: Statistics,
	self_check: bool,
}

run_result_destroy :: proc(self: ^Run_Result) {
	support.destroy_list(&self.results, test_result_destroy)
	self^ = {}
}

// Whether the run succeeded: every test passed or failed as expected, or in a
// self-check, every test passed.
@(require_results)
run_result_passed :: proc(self: ^Run_Result) -> bool {
	if self.self_check {
		total := statistics_total(&self.statistics)
		return total > 0 && total == self.statistics.passed + self.statistics.ignored_passed
	}
	for &result in self.results {
		if test_result_unexpected(&result) {
			return false
		}
	}
	return true
}

// Runs the tests of `arguments`' manifest, prints each test's result and a
// summary, and writes the HTML report to the output directory. `factory` creates
// the maps; without one, only a self-check can pass. Takes ownership of
// `factory` on every path.
//
// Fails when the manifest doesn't load or the filter isn't a regex; the text
// lives in temp memory. Returns memory from `allocator`; free it with
// `run_result_destroy`.
@(require_results)
run :: proc(
	arguments: ^Arguments,
	factory: Maybe(Map_Factory),
	allocator := context.allocator,
) -> (
	result: Run_Result,
	err: Maybe(string),
) {
	factory := factory
	defer if owned, ok := &factory.?; ok {
		support.closure_destroy(owned)
	}
	filter: Maybe(regex.Regex)
	defer if owned, ok := &filter.?; ok {
		regex.regex_destroy(owned)
	}
	if pattern, ok := arguments.filter.?; ok {
		filter_, filter_err := regex.regex_make(pattern, allocator)
		if filter_err != nil {
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, "--filter: ")
			regex.error_format(&b, filter_err)
			return {}, strings.to_string(b)
		}
		filter = filter_
	}
	tests := load(arguments.manifest, allocator) or_return
	defer {
		support.destroy_list(&tests, test_case_destroy)
	}
	// Keeps the tests that the filter matches and that don't skip.
	kept := 0
	for &test in tests {
		if filter_, ok := &filter.?; ok && !regex.regex_is_match(filter_, test.id) {
			test_case_destroy(&test)
			continue
		}
		if test_case_skipped(&test) {
			print_stdout("* skipped ", test.id, " (", test.ignored.? or_else "", ")\n")
			test_case_destroy(&test)
			continue
		}
		tests[kept] = test
		kept += 1
	}
	resize(&tests, kept)

	jobs := job_count(arguments.jobs, len(tests))
	results: [dynamic]Test_Result
	if jobs > 1 {
		results = run_jobs(arguments, tests[:], jobs, allocator)
	} else {
		runner := runner_make(arguments, factory, allocator)
		factory = nil
		defer runner_destroy(&runner)
		results = make([dynamic]Test_Result, 0, len(tests), allocator)
		for &test in tests {
			test_result := runner_run(&runner, &test, allocator)
			print_result_line(&test_result)
			append(&results, test_result)
		}
	}

	statistics := statistics_of(results[:])
	stem, has_stem := support.path_file_stem(arguments.manifest)
	name := support.string_from_utf8_lossy(transmute([]u8)stem) if has_stem else "report"
	report_file := support.path_join(
		arguments.output,
		strings.concatenate({name, ".html"}, context.temp_allocator),
		context.temp_allocator,
	)
	if e := write_report(report_file, results[:], arguments.output); e != nil {
		support.log_event(
			.Error,
			LOG_TARGET_RUNNER,
			"Failed to write the report",
			{"path", report_file},
			{"error", common.io_error_text(e)},
		)
	}
	json_file := support.path_with_extension(report_file, "json", context.temp_allocator)
	json_ := serde_json.write_document_list(results[:], test_result_to_json, pretty = true, allocator = allocator)
	defer delete(json_, allocator)
	if e := os.write_entire_file(json_file, json_); e != nil {
		support.log_event(
			.Error,
			LOG_TARGET_RUNNER,
			"Failed to write the results",
			{"path", json_file},
			{"error", common.io_error_text(e)},
		)
	}
	print_stdout(statistics_summary(&statistics, context.temp_allocator))
	canonical, canonical_err := os.get_absolute_path(report_file, context.temp_allocator)
	print_stdout("Results at: ", canonical if canonical_err == nil else report_file, "\n")
	return {results = results, statistics = statistics, self_check = arguments.self_check}, nil
}

// How long the warm-up draw may take: far longer than a test, since a cold
// graphics device can take minutes over its first draw, yet bounded, so that a
// device that never draws still lets the run end.
@(private = "file")
WARM_UP_LIMIT :: 600 * time.Second

// The style of the warm-up draw: layers of a few kinds over data of its own, so
// that it loads nothing. It answers the process's cold start, its device and
// first shaders: the first test of another kind of layer, such as a symbol or
// raster layer, still compiles that kind's pipelines within its own limit.
@(private)
WARM_UP_STYLE :: `{"version": 8, "metadata": {"test": {"width": 64, "height": 64}},
  "sources": {"shapes": {"type": "geojson", "data": {"type": "FeatureCollection", "features": [
    {"type": "Feature", "properties": {}, "geometry": {"type": "Polygon", "coordinates": [[[-40, -40], [40, -40], [40, 40], [-40, -40]]]}},
    {"type": "Feature", "properties": {}, "geometry": {"type": "LineString", "coordinates": [[-60, 0], [60, 0]]}},
    {"type": "Feature", "properties": {}, "geometry": {"type": "Point", "coordinates": [0, 0]}}]}}},
  "layers": [
    {"id": "background", "type": "background", "paint": {"background-color": "white"}},
    {"id": "fill", "type": "fill", "source": "shapes", "filter": ["==", ["geometry-type"], "Polygon"], "paint": {"fill-color": "red"}},
    {"id": "line", "type": "line", "source": "shapes", "filter": ["==", ["geometry-type"], "LineString"], "paint": {"line-width": 4}},
    {"id": "circle", "type": "circle", "source": "shapes", "filter": ["==", ["geometry-type"], "Point"]}]}`

// Runs tests one at a time, each on a map of its own. Free it with
// `runner_destroy`.
@(private)
Runner :: struct {
	factory:           Maybe(Map_Factory), // Owned.
	output:            string, // Owned.
	timeout:           Maybe(time.Duration),
	tile_worker_codec: int,
	self_check:        bool,
	// Whether the warm-up draw ran.
	warmed_up:         bool,
	allocator:         runtime.Allocator, // Of `output`.
}

@(private)
runner_destroy :: proc(self: ^Runner) {
	if factory, ok := &self.factory.?; ok {
		support.closure_destroy(factory)
	}
	delete(self.output, self.allocator)
	self^ = {}
}

// What a test rendered: its image, and a query test's features as JSON. A value
// tree on the allocator that `outcome_destroy` takes.
@(private = "file")
Outcome :: struct {
	image:    Maybe(mln_style.Premultiplied_Image), // Owned.
	features: Maybe(serde_json.Value), // Owned.
}

// Frees what `self` owns, which came from `allocator`.
@(private = "file")
outcome_destroy :: proc(self: ^Outcome, allocator := context.allocator) {
	if image, ok := &self.image.?; ok {
		mln_style.bitmap_image_destroy(image)
	}
	if features, ok := &self.features.?; ok {
		serde_json.value_destroy(features, allocator)
	}
	self^ = {}
}

// Takes ownership of `factory`, and makes `en-US` the process's default locale:
// the expected images are of it where a style names no locale. Where the
// process set another before, that is logged. Returns memory from `allocator`;
// free it with `runner_destroy`.
@(private, require_results)
runner_make :: proc(arguments: ^Arguments, factory: Maybe(Map_Factory), allocator := context.allocator) -> Runner {
	if message, failed := mln_style.set_default_locale("en-US").?; failed {
		support.log_event(.Error, LOG_TARGET_RUNNER, "Failed to set the default locale", {"error", message})
	}
	return {
		factory = factory,
		output = strings.clone(arguments.output, allocator),
		timeout = arguments.timeout,
		tile_worker_codec = arguments.tile_worker_codec,
		self_check = arguments.self_check,
		allocator = allocator,
	}
}

// Runs `test`, writes a non-passing test's actual, expected and diff images or
// JSON to its directory of the output, and returns how it ended. The first test
// waits for the warm-up draw. Returns memory from `allocator`; free it with
// `test_result_destroy`.
@(private, require_results)
runner_run :: proc(self: ^Runner, test: ^Test_Case, allocator := context.allocator) -> Test_Result {
	// The text of the errors, and of what the maps make, for one test at a time.
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == context.temp_allocator)
	if !self.warmed_up {
		self.warmed_up = true
		runner_warm_up(self)
	}
	watchdog := Watchdog {
		limit = self.timeout.? or_else max(time.Duration),
	}
	watchdog_arm(&watchdog)
	result, err := runner_try_run(self, test, allocator)
	if error, failed := err.?; failed {
		return test_result_errored(test.id, test.ignored, error, allocator)
	}
	return result
}

// Draws a still image of `WARM_UP_STYLE` before the first test, under
// `WARM_UP_LIMIT` rather than a test's limit: a process's first draw makes its
// graphics device, connects to the GPU and compiles the first shaders, which a
// cold, busy machine can take minutes over. The tests then pay for their own
// work only. A warm-up that fails is logged, and the tests run all the same.
@(private = "file")
runner_warm_up :: proc(self: ^Runner) {
	draw_ :: proc(self: ^Runner, factory: ^Map_Factory) -> (err: Maybe(string)) {
		style, json_err := serde_json.from_str(WARM_UP_STYLE)
		defer serde_json.value_destroy(&style)
		if json_err != nil {
			return fmt.tprintf("The warm-up style isn't JSON: %s", serde_json.error_text(json_err))
		}
		options := parse_options(&style) or_return
		defer test_options_destroy(&options)
		config := runner_map_config(self, &options, make([dynamic]string))
		defer map_config_destroy(&config)
		map_ := factory.call(factory.env, &config, context.allocator) or_return
		defer test_map_destroy(map_)
		outcome := drive(map_, &options, WARM_UP_STYLE) or_return
		outcome_destroy(&outcome)
		return nil
	}

	factory, has_factory := &self.factory.?
	if !has_factory || self.self_check {
		return
	}
	watchdog := Watchdog {
		limit = WARM_UP_LIMIT if self.timeout != nil else max(time.Duration),
	}
	watchdog_arm(&watchdog)
	if error, failed := draw_(self, factory).?; failed {
		support.log_event(
			.Error,
			LOG_TARGET_RUNNER,
			"The warm-up draw failed",
			{"error", support.Str(failure_text(error))},
		)
	}
}

// The error text lives in temp memory, as those of the procs below. Returns
// memory from `allocator`; free it with `test_result_destroy`.
@(private = "file", require_results)
runner_try_run :: proc(
	self: ^Runner,
	test: ^Test_Case,
	allocator := context.allocator,
) -> (
	result: Test_Result,
	err: Maybe(string),
) {
	file := support.path_join(test.dir, "style.json", context.temp_allocator)
	file_text, read_err := common.read_text(file, allocator)
	defer delete(file_text, allocator)
	if message, failed := read_err.?; failed {
		return {}, file_error("Failed to read", file, message)
	}
	style, json_err := serde_json.from_str(file_text, allocator)
	defer serde_json.value_destroy(&style, allocator)
	if json_err != nil {
		return {}, file_error("Failed to parse", file, serde_json.error_text(json_err))
	}
	options := parse_options(&style, allocator) or_return
	defer test_options_destroy(&options)
	options.level_of_detail = test.level_of_detail
	// The style with its overlays, where it has some, which `text` then is.
	with_overlays: string
	defer delete(with_overlays, allocator)
	text := file_text
	if options.tile_boundaries || options.collision_boxes {
		add(&style, options.tile_boundaries, options.collision_boxes, allocator)
		with_overlays = serde_json.to_string(style, allocator)
		text = with_overlays
	}
	outcome := runner_render(self, test, &options, text, allocator) or_return
	checked := runner_check(self, test, &options, outcome, allocator) or_return
	kept := false
	defer if !kept {
		test_result_destroy(&checked)
	}
	// The test passes only if it renders the same with each pair of its sources
	// swapped.
	for pair in options.source_replace {
		if checked.status != .Passed {
			break
		}
		member := serde_json.value_member(&style, "sources")
		if member == nil {
			break
		}
		sources, is_object := &member.(serde_json.Object)
		if !is_object {
			break
		}
		first, second := serde_json.object_member(sources, pair[0]), serde_json.object_member(sources, pair[1])
		if first == nil || second == nil {
			continue
		}
		first^, second^ = second^, first^
		swapped := serde_json.to_string(style, allocator)
		defer delete(swapped, allocator)
		outcome = runner_render(self, test, &options, swapped, allocator) or_return
		unneeded := checked.unneeded_expectations
		test_result_destroy(&checked)
		checked = runner_check(self, test, &options, outcome, allocator) or_return
		// Unneeded only if no render needs them.
		checked.unneeded_expectations &&= unneeded
		first^, second^ = second^, first^
	}
	kept = true
	return checked, nil
}

// Renders `style` with a new map, and queries it for a query test. Returns
// memory from `allocator`; free it with `outcome_destroy`.
@(private = "file", require_results)
runner_render :: proc(
	self: ^Runner,
	test: ^Test_Case,
	options: ^Test_Options,
	style: string,
	allocator := context.allocator,
) -> (
	outcome: Outcome,
	err: Maybe(string),
) {
	if self.self_check {
		return self_check_outcome(test, options, allocator)
	}
	factory, has_factory := &self.factory.?
	if !has_factory {
		return {}, "The runner has no map"
	}
	config := runner_map_config(self, options, strings_clone(test.assets[:]))
	defer map_config_destroy(&config)
	map_, map_err := factory.call(factory.env, &config, context.allocator)
	if error, failed := map_err.?; failed {
		return {}, failure_text(strings.concatenate({"Failed to create the map: ", error}, context.temp_allocator))
	}
	defer test_map_destroy(map_)
	driven, drive_err := drive(map_, options, style, allocator)
	if error, failed := drive_err.?; failed {
		if _, timed_out := timed_out_message(error); timed_out {
			test_map_dump_debug_logs(map_)
		}
		return {}, failure_text(error)
	}
	return driven, nil
}

// What the map of a test with `options` is made for, which loads the files of
// `assets`. Takes ownership of `assets`; free the config with
// `map_config_destroy`.
@(private = "file", require_results)
runner_map_config :: proc(self: ^Runner, options: ^Test_Options, assets: [dynamic]string) -> Map_Config {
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
		assets = assets,
		tile_worker_codec = self.tile_worker_codec,
	}
}

// Compares what the test rendered with its expectations. Takes ownership of
// `outcome`, which came from `allocator`, on every path. Returns memory from
// `allocator`; free it with `test_result_destroy`.
@(private = "file", require_results)
runner_check :: proc(
	self: ^Runner,
	test: ^Test_Case,
	options: ^Test_Options,
	outcome: Outcome,
	allocator := context.allocator,
) -> (
	result: Test_Result,
	err: Maybe(string),
) {
	write :: proc(output, file: string, data: []u8) -> Maybe(string) {
		path := support.path_join(output, file, context.temp_allocator)
		write_err := common.make_directories(output)
		if write_err == nil {
			write_err = os.write_entire_file(path, data)
		}
		return file_error("Failed to write", path, common.io_error_text(write_err)) if write_err != nil else nil
	}
	write_png :: proc(output, file: string, image: ^mln_style.Premultiplied_Image) -> Maybe(string) {
		png_ := mln_engine.encode_png(image)
		defer delete(png_)
		return write(output, file, png_[:])
	}
	// Writes what a query test rendered and found.
	write_actual :: proc(output: string, outcome: ^Outcome) -> Maybe(string) {
		if image, ok := &outcome.image.?; ok {
			write_png(output, "actual.png", image) or_return
		}
		text := serde_json.to_string_pretty(outcome.features.? or_else nil)
		defer delete(text)
		return write(output, "actual.json", transmute([]u8)text)
	}
	// In logical pixels, as the report shows it.
	logical :: proc(physical: u32, pixel_ratio: f32) -> u32 {
		return max(support.saturating_cast(u32, support.round(f32(physical) / pixel_ratio)), 1)
	}

	outcome := outcome
	defer outcome_destroy(&outcome, allocator)
	checked := Test_Result {
		id        = strings.clone(test.id, allocator),
		status    = .Passed,
		ignored   = maybe_string_clone(test.ignored, allocator),
		allocator = allocator,
	}
	kept := false
	defer if !kept {
		test_result_destroy(&checked)
	}
	output := support.path_join(self.output, test.id, context.temp_allocator)
	if image, ok := &outcome.image.?; ok {
		checked.image_size = [2]u32 {
			logical(image.size.width, options.pixel_ratio),
			logical(image.size.height, options.pixel_ratio),
		}
	}
	if actual, has_features := &outcome.features.?; has_features {
		files := test_case_expected_files(test, ".json")
		defer strings_destroy(&files)
		if len(files) == 0 {
			_ = write_actual(output, &outcome)
			return {}, "The test has no expected result"
		}
		expected := make([dynamic]serde_json.Value)
		defer {
			support.destroy_list(&expected, serde_json.value_destroy)
		}
		for file in files {
			text, read_err := os.read_entire_file(file, context.allocator)
			defer delete(text)
			if read_err != nil {
				_ = write_actual(output, &outcome)
				return {}, file_error("Failed to read", file, common.io_error_text(read_err))
			}
			value, json_err := serde_json.from_slice(text)
			if json_err != nil {
				_ = write_actual(output, &outcome)
				return {}, file_error("Failed to parse", files[0], serde_json.error_text(json_err))
			}
			append(&expected, value)
		}
		equal := false
		for &value in expected {
			if json_equal(actual, &value) {
				equal = true
				break
			}
		}
		if !equal {
			checked.status = .Failed
			write_actual(output, &outcome) or_return
			checked.query_diff = json_diff(actual, &expected[0], allocator)
		}
	} else if image, has_image := &outcome.image.?; has_image {
		allowed := test.allowed.? or_else options.allowed
		files := test_case_expected_files(test, ".png")
		defer strings_destroy(&files)
		compared, compare_err := compare_image(image, files[:], options.threshold)
		defer image_comparison_destroy(&compared)
		if compare_err != nil {
			_ = write_png(output, "actual.png", image)
			return {}, compare_err
		}
		checked.difference = compared.difference
		if compared.difference > allowed {
			checked.status = .Failed
			write_png(output, "actual.png", image) or_return
			write(output, "expected.png", compared.expected[:]) or_return
			write_png(output, "diff.png", &compared.diff) or_return
		} else if test.expectations != nil && !self.self_check {
			// An expectation the test's own images match as well is stale.
			own := test_case_own_expected_files(test, ".png")
			defer strings_destroy(&own)
			if len(own) > 0 {
				comparison := compare_image(image, own[:], options.threshold) or_return
				defer image_comparison_destroy(&comparison)
				checked.unneeded_expectations = comparison.difference <= allowed
			}
		}
	}
	kept = true
	return checked, nil
}

// A self-check's stand-in for a render: the test's first expected image or
// result. Returns memory from `allocator`; free it with `outcome_destroy`.
@(private = "file", require_results)
self_check_outcome :: proc(
	test: ^Test_Case,
	options: ^Test_Options,
	allocator := context.allocator,
) -> (
	outcome: Outcome,
	err: Maybe(string),
) {
	if options.query != nil {
		files := test_case_expected_files(test, ".json")
		defer strings_destroy(&files)
		if len(files) == 0 {
			return {}, "The test has no expected result"
		}
		text, read_err := os.read_entire_file(files[0], context.allocator)
		defer delete(text)
		if read_err != nil {
			return {}, file_error("Failed to read", files[0], common.io_error_text(read_err))
		}
		features, json_err := serde_json.from_slice(text, allocator)
		if json_err != nil {
			return {}, file_error("Failed to parse", files[0], serde_json.error_text(json_err))
		}
		return {features = features}, nil
	}
	files := test_case_expected_files(test, ".png")
	defer strings_destroy(&files)
	if len(files) == 0 {
		return {}, "The test has no expected image"
	}
	png_, read_err := os.read_entire_file(files[0], context.allocator)
	defer delete(png_)
	if read_err != nil {
		return {}, file_error("Failed to read", files[0], common.io_error_text(read_err))
	}
	image, decode_err := mln_engine.decode_image(png_, allocator)
	if decode_err != nil {
		return {}, file_error("Failed to decode", files[0], decode_err.message)
	}
	return {image = image}, nil
}

// Loads `style` on `map_`, runs the test's operations from the style's camera,
// and renders, or in tile mode, renders each tile of the camera's view. Returns
// memory from `allocator`; free it with `outcome_destroy`.
@(private = "file", require_results)
drive :: proc(
	map_: ^Test_Map,
	options: ^Test_Options,
	style: string,
	allocator := context.allocator,
) -> (
	outcome: Outcome,
	err: Maybe(string),
) {
	map_error_text("", test_map_reset(map_, options, style)) or_return
	if options.map_mode == .Tile {
		return {image = render_tiles(map_, options, style, allocator) or_return}, nil
	}
	camera, camera_err := test_map_default_camera(map_)
	map_error_text("", camera_err) or_return
	operation := Operation(Operation_Set_Camera(camera))
	map_error_text("", test_map_apply(map_, &operation)) or_return
	if options.map_mode == .Continuous {
		// A continuous map shows the style before the operations change it, as GL
		// JS's harness waits for its map's first frame: what they change transitions
		// from it.
		wait: Operation = Operation_Wait{nil}
		map_error_text("Rendering failed: ", test_map_apply(map_, &wait)) or_return
	}
	run_operations(map_, options.operations[:]) or_return
	image, render_err := test_map_render(map_, allocator)
	map_error_text("Rendering failed: ", render_err) or_return
	driven := Outcome {
		image = image,
	}
	kept := false
	defer if !kept {
		outcome_destroy(&driven, allocator)
	}
	if options.show_padding {
		insets, padding_err := test_map_padding(map_)
		map_error_text("", padding_err) or_return
		draw(&image, f64(options.pixel_ratio), insets)
	}
	driven.image = nil
	driven.image = runner_report(image, options, allocator) or_return
	if query, ok := &options.query.?; ok {
		features, query_err := test_map_query(map_, query)
		defer {
			support.destroy_list(&features, mln_engine.tile_feature_destroy)
		}
		map_error_text("", query_err) or_return
		driven.features = features_json(features[:], allocator)
	}
	kept = true
	return driven, nil
}

// The part of `image` that the test expects: its bottom-left corner of
// `report_size`, as GL JS's harness reads the canvas's pixels, if the test gives
// one. Takes ownership of `image` on every path. Returns it, or a new image from
// `allocator`; free it with `mln_style.bitmap_image_destroy`.
@(private = "file", require_results)
runner_report :: proc(
	image: mln_style.Premultiplied_Image,
	options: ^Test_Options,
	allocator := context.allocator,
) -> (
	part: mln_style.Premultiplied_Image,
	err: Maybe(string),
) {
	size, ok := options.report_size.?
	if !ok {
		return image, nil
	}
	image := image
	defer mln_style.bitmap_image_destroy(&image)
	if size.width > image.size.width || size.height > image.size.height {
		return {}, fmt.tprintf("The report, %dx%d, is larger than the render, %dx%d", size.width, size.height, image.size.width, image.size.height)
	}
	cut := mln_style.bitmap_image_make(mln_style.Premultiplied, size, allocator)
	from := [2]u32{0, image.size.height - size.height}
	copy_err := mln_style.bitmap_image_copy(&image, &cut, from, {0, 0}, size)
	if copy_err != .None {
		mln_style.bitmap_image_destroy(&cut)
		return {}, strings.concatenate({"Failed to cut the report out of the render: ", image_error_names[copy_err]}, context.temp_allocator)
	}
	return cut, nil
}

@(private = "file", require_results)
run_operations :: proc(map_: ^Test_Map, operations: []Operation) -> Maybe(string) {
	for &operation in operations {
		err := test_map_apply(map_, &operation)
		if _, invalid := err.(Map_Error_Invalid); invalid && operation_ignores_invalid_value(&operation) {
			continue
		}
		map_error_text("", err) or_return
	}
	return nil
}

// The images of the tiles that cover the style camera's view at its zoom, each
// rendered on its own with the camera at its center, put together. Returns
// memory from `allocator`; free it with `mln_style.bitmap_image_destroy`.
@(private = "file", require_results)
render_tiles :: proc(
	map_: ^Test_Map,
	options: ^Test_Options,
	style: string,
	allocator := context.allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	err: Maybe(string),
) {
	// The place of the tiles at `value` among those of `set`, in pixels.
	offset :: proc(set: []u32, value, tile_size: u32) -> u32 {
		at, _ := slice.binary_search(set, value) // It is in the cover.
		return u32(at) * tile_size
	}

	camera, camera_err := test_map_default_camera(map_)
	map_error_text("", camera_err) or_return
	zoom := support.saturating_cast(u8, camera.zoom.? or_else 0.0)
	tiles, cover_err := test_map_tile_cover(map_, &camera, zoom)
	defer delete(tiles)
	map_error_text("", cover_err) or_return
	// The tiles' columns and rows, sorted, each once.
	columns := make([]u32, len(tiles), context.temp_allocator)
	rows := make([]u32, len(tiles), context.temp_allocator)
	for tile, i in tiles {
		columns[i], rows[i] = tile.x, tile.y
	}
	slice.sort(columns)
	slice.sort(rows)
	columns, rows = slice.unique(columns), slice.unique(rows)
	tile_size := support.saturating_cast(u32, mln_style.TILE_SIZE_D * f64(options.pixel_ratio))
	joined := mln_style.bitmap_image_make(
		mln_style.Premultiplied,
		{u32(len(columns)) * tile_size, u32(len(rows)) * tile_size},
		allocator,
	)
	kept := false
	defer if !kept {
		mln_style.bitmap_image_destroy(&joined)
	}
	for tile in tiles {
		map_error_text("", test_map_reset(map_, options, style)) or_return
		centered := camera
		centered.center = tile_center(tile) or_return
		operation := Operation(Operation_Set_Camera(centered))
		map_error_text("", test_map_apply(map_, &operation)) or_return
		run_operations(map_, options.operations[:]) or_return
		rendered, render_err := test_map_render(map_)
		defer mln_style.bitmap_image_destroy(&rendered)
		map_error_text(fmt.tprintf("Rendering tile %d/%d/%d failed: ", tile.z, tile.x, tile.y), render_err) or_return
		at := [2]u32{offset(columns, tile.x, tile_size), offset(rows, tile.y, tile_size)}
		from := [2]u32{0, 0}
		copy_err := mln_style.bitmap_image_copy(&rendered, &joined, from, at, rendered.size)
		if copy_err != .None {
			return {}, fmt.tprintf("Failed to copy tile %d/%d/%d: %s", tile.z, tile.x, tile.y, image_error_names[copy_err])
		}
	}
	kept = true
	return joined, nil
}

// Fails for a tile whose center isn't a valid coordinate, which the style's
// zoom decides.
@(private = "file", require_results)
tile_center :: proc(tile: Tile_Id) -> (center: mln_style.Lat_Lng, err: Maybe(string)) {
	point := [2]f64{(f64(tile.x) + 0.5) * mln_style.TILE_SIZE_D, (f64(tile.y) + 0.5) * mln_style.TILE_SIZE_D}
	scale := f64(u32(1) << tile.z)
	unproject_err: mln_style.Error
	center, unproject_err = mln_style.world_mapping_unproject(&mln_style.mercator, &point, scale, .Unwrapped)
	if unproject_err != nil {
		return {}, fmt.tprintf("a tile's center is a valid coordinate: %s", unproject_err.message)
	}
	return center, nil
}

@(private = "file", rodata)
image_error_names := [mln_style.Image_Error]string {
	.None          = "",
	.Wrong_Length  = "WrongLength",
	.No_Pixels     = "NoPixels",
	.Outside_Image = "OutsideImage",
}

// "<what> <file>: <text>", in temp memory.
@(private = "file", require_results)
file_error :: proc(what, file, text: string) -> string {
	return strings.concatenate({what, " ", file, ": ", text}, context.temp_allocator)
}

// `prefix` and the text of `err`, in temp memory; nil for nil.
@(private = "file", require_results)
map_error_text :: proc(prefix: string, err: Map_Error) -> Maybe(string) {
	if err == nil {
		return nil
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, prefix)
	map_error_format(&b, err)
	return strings.to_string(b)
}

// The timeout's message in `error`, the text of a map's error; not ok unless
// this thread's deadline passed and `error` ends with one. Returns a slice of
// `error`, whose message says what the test was doing when it ran out of time.
@(private = "file", require_results)
timed_out_message :: proc(error: string) -> (message: string, ok: bool) {
	timed_out := check_deadline().? or_return
	timed_out.during = nil
	at := strings.index(error, test_timed_out_message(&timed_out, context.temp_allocator))
	if at < 0 {
		return "", false
	}
	return error[at:], true
}

// The error of a test, or of the warm-up draw, whose map failed with `error`: a
// timeout's message once the deadline passed, without what `error` puts before
// it, or else `error`. Returns a slice of `error`.
@(private = "file", require_results)
failure_text :: proc(error: string) -> string {
	message, timed_out := timed_out_message(error)
	return message if timed_out else error
}
