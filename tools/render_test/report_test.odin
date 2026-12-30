#+test
#+private file
package mln_tools_render_test

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

expect_png_url :: proc(t: ^testing.T, data, expected: string, loc := #caller_location) {
	url := png_url(transmute([]u8)data)
	defer delete(url)
	testing.expect_value(t, url, expected, loc)
}

@(test)
report__tests__png_urls_are_base64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_png_url(t, "", "data:image/png;base64,")
	expect_png_url(t, "f", "data:image/png;base64,Zg==")
	expect_png_url(t, "fo", "data:image/png;base64,Zm8=")
	expect_png_url(t, "foobar", "data:image/png;base64,Zm9vYmFy")
}

// The data model, by the golden of testdata/model.md: the command line,
// manifests, options and operations; and the deadline that watchdog.odin
// returns.

// What the oracle made of `input`: a value's text, or its error's.
Golden_Result :: struct {
	text: string,
	ok:   bool,
}

// Replays the rows of `section` through `replay`, whose text is in temp memory.
replay_golden :: proc(t: ^testing.T, section: string, replay: proc(t: ^testing.T, input: string) -> Golden_Result) {
	path := testkit.package_file("testdata/model.jsonl")
	data, read_err := os.read_entire_file(path, context.temp_allocator)
	if !testing.expectf(t, read_err == nil, "%s: %v", path, read_err) do return
	count := 0
	for line in strings.split_lines(strings.trim_suffix(string(data), "\n"), context.temp_allocator) {
		value, err := serde_json.from_str(line, context.temp_allocator)
		row, is_row := value.(serde_json.Array)
		if !testing.expectf(t, err == nil && is_row && len(row) == 4, "not a row: %s", line) do return
		name, _ := serde_json.value_as_str(row[0])
		if name != section do continue
		count += 1
		input, _ := serde_json.value_as_str(row[1])
		kind, _ := serde_json.value_as_str(row[2])
		text, _ := serde_json.value_as_str(row[3])
		text, _ = strings.replace(
			text,
			"No such file or directory (os error 2)",
			testkit.MISSING_FILE_TEXT,
			1,
			context.temp_allocator,
		)
		actual := replay(t, input)
		expected := Golden_Result{text, kind == "ok"}
		testing.expectf(t, actual == expected, "%s %s: expected %v, got %v", section, input, expected, actual)
	}
	testing.expectf(t, count > 0, "no rows of %s", section)
}

// The JSON of `text`, in temp memory.
golden_json :: proc(t: ^testing.T, text: string) -> serde_json.Value {
	value, err := serde_json.from_str(text, context.temp_allocator)
	testing.expectf(t, err == nil, "%s parses", text)
	return value
}

// The two elements of the JSON array `text`, in temp memory.
golden_pair :: proc(t: ^testing.T, text: string) -> [2]serde_json.Value {
	pair, ok := golden_json(t, text).(serde_json.Array)
	if !testing.expectf(t, ok && len(pair) == 2, "%s is a pair", text) do return {}
	return {pair[0], pair[1]}
}

// What `read` reads of `input`, written as JSON.
round_trip :: proc(
	input: string,
	read: proc(source: serde_json.Source, allocator: runtime.Allocator) -> ($T, serde_json.Error),
	write: proc(self: ^T, s: ^serde_json.Serializer),
	destroy: proc(self: ^T),
) -> Golden_Result {
	value, err := serde_json.read_document(input, read)
	if err != nil {
		b := strings.builder_make(context.temp_allocator)
		serde_json.error_format(&b, err)
		return {strings.to_string(b), false}
	}
	defer destroy(&value)
	return {serde_json.write_document(&value, write, allocator = context.temp_allocator), true}
}

@(test)
port__model__the_run_file_keeps_rusts_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_golden(t, "arguments", proc(t: ^testing.T, input: string) -> Golden_Result {
		return round_trip(input, arguments_from_json, arguments_to_json, arguments_destroy)
	})
	replay_golden(t, "test_case", proc(t: ^testing.T, input: string) -> Golden_Result {
		return round_trip(input, test_case_from_json, test_case_to_json, test_case_destroy)
	})
}

// The results of `input`, a JSON array; free them with `results_destroy`.
results_of :: proc(t: ^testing.T, input: string) -> [dynamic]Test_Result {
	results, err := serde_json.read_list(golden_json(t, input), test_result_from_json, nil)
	testing.expectf(t, err == nil, "%s reads", input)
	return results
}

results_destroy :: proc(results: ^[dynamic]Test_Result) {
	support.destroy_all(results[:], test_result_destroy)
	delete(results^)
}

@(test)
port__model__results_keep_rusts_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_golden(t, "test_result", proc(t: ^testing.T, input: string) -> Golden_Result {
		return round_trip(input, test_result_from_json, test_result_to_json, test_result_destroy)
	})
	replay_golden(t, "results_pretty", proc(t: ^testing.T, input: string) -> Golden_Result {
		results := results_of(t, input)
		defer results_destroy(&results)
		return {serde_json.write_document_list(results[:], test_result_to_json, true, context.temp_allocator), true}
	})
}

@(test)
port__model__a_manifest_fails_with_rusts_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_golden(t, "manifest", proc(t: ^testing.T, input: string) -> Golden_Result {
		dir := testkit.temp_dir(t)
		files := [?][2]string {
			{"m.json", input},
			{"list.json", `{"b": "x", "a": "y", "b": "z"}`},
			{"entry.json", `{"c": {"allowed": 1, "reason": "why"}}`},
			{"short.json", `{"c": {"allowed": 1}}`},
			{"long.json", `{"c": {"allowed": 1, "reason": "why", "more": 1}}`},
		}
		for file in files {
			path := support.path_join(dir, file[0], context.temp_allocator)
			testing.expect_value(t, os.write_entire_file(path, file[1]), nil)
		}
		tests, err := load(support.path_join(dir, "m.json", context.temp_allocator))
		if message, failed := err.?; failed {
			prefix := strings.concatenate({dir, "/"}, context.temp_allocator)
			text, _ := strings.remove_all(message, prefix, context.temp_allocator)
			return {text, false}
		}
		defer {
			support.destroy_list(&tests, test_case_destroy)
		}
		return {fmt.tprint(len(tests)), true}
	})
}

@(test)
port__model__options_and_operations_fail_with_rusts_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_golden(t, "options", proc(t: ^testing.T, input: string) -> Golden_Result {
		style := serde_json.json_object(
			{"metadata", serde_json.json_object({"test", golden_json(t, input)}, allocator = context.temp_allocator)},
			allocator = context.temp_allocator,
		)
		options, err := parse_options(&style)
		if message, failed := err.?; failed {
			return {message, false}
		}
		defer test_options_destroy(&options)
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, "%v %dx%d ", options.map_mode, options.size.width, options.size.height)
		support.write_rust_display_f32(&b, options.pixel_ratio)
		fmt.sbprintf(&b, " fade %d ms skew ", i64(options.fade_duration / time.Millisecond))
		support.write_rust_display_f64(&b, options.x_skew)
		strings.write_byte(&b, ' ')
		support.write_rust_display_f64(&b, options.y_skew)
		fmt.sbprintf(
			&b,
			" report %v query %v operations %d",
			options.report_size != nil,
			options.query != nil,
			len(options.operations),
		)
		return {strings.to_string(b), true}
	})
	replay_golden(t, "operations", proc(t: ^testing.T, input: string) -> Golden_Result {
		operations, err := parse_operations({golden_json(t, input)})
		if message, failed := err.?; failed {
			return {message, false}
		}
		defer {
			support.destroy_list(&operations, operation_destroy)
		}
		return {fmt.tprint(len(operations)), true}
	})
}

@(test)
port__model__the_command_line_parses_as_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_golden(t, "command_line", proc(t: ^testing.T, input: string) -> Golden_Result {
		args := make([dynamic]string, context.temp_allocator)
		values, _ := golden_json(t, input).(serde_json.Array)
		for value in values {
			arg, _ := serde_json.value_as_str(value)
			append(&args, arg)
		}
		command, err := parse_arguments(args[:])
		if message, failed := err.?; failed {
			return {message, false}
		}
		defer command_destroy(&command)
		result: Golden_Result
		switch &c in command {
		case Arguments:
			result = {serde_json.write_document(&c, arguments_to_json, allocator = context.temp_allocator), true}
		case Command_Help:
			result = {"help", true}
		}
		return result
	})
}

@(test)
port__model__json_compares_and_differs_as_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_golden(t, "json_equal", proc(t: ^testing.T, input: string) -> Golden_Result {
		pair := golden_pair(t, input)
		return {fmt.tprint(json_equal(&pair[0], &pair[1])), true}
	})
	replay_golden(t, "json_diff", proc(t: ^testing.T, input: string) -> Golden_Result {
		pair := golden_pair(t, input)
		return {json_diff(&pair[0], &pair[1], context.temp_allocator), true}
	})
}

@(test)
port__model__query_results_hold_their_source_and_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	properties := mln_style.value_object_make()
	mln_style.sorted_map_insert(&properties, strings.clone("name"), strings.clone("a"))
	state := mln_style.value_object_make()
	mln_style.sorted_map_insert(&state, strings.clone("hover"), true)
	features := [?]mln_engine.Tile_Feature {
		{
			properties = properties,
			id = u64(7),
			source = strings.clone("s"),
			source_layer = strings.clone("l"),
			state = state,
			allocator = context.allocator,
		},
		{source = strings.clone("t"), allocator = context.allocator},
	}
	defer for &feature in features {
		mln_engine.tile_feature_destroy(&feature)
	}
	json_ := features_json(features[:])
	defer serde_json.value_destroy(&json_)
	testing.expect_value(
		t,
		serde_json.to_string(json_, context.temp_allocator),
		`[{"type":"Feature","geometry":null,"id":7,"properties":{"name":"a"},` +
		`"source":"s","sourceLayer":"l","state":{"hover":true}},` +
		`{"type":"Feature","geometry":null,"properties":{},"source":"t","state":{}}]`,
	)
}

@(test)
port__model__overlays_go_on_top_of_the_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_golden(t, "overlays", proc(t: ^testing.T, input: string) -> Golden_Result {
		style, err := serde_json.from_str(input)
		testing.expectf(t, err == nil, "%s parses", input)
		defer serde_json.value_destroy(&style)
		add(&style, true, true)
		return {serde_json.to_string(style, context.temp_allocator), true}
	})
}

@(test)
port__model__a_run_reports_as_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_golden(t, "lines", proc(t: ^testing.T, input: string) -> Golden_Result {
		results := results_of(t, input)
		defer results_destroy(&results)
		lines := make([dynamic]string, context.temp_allocator)
		for &result in results {
			append(&lines, test_result_line(&result, context.temp_allocator))
		}
		return {strings.join(lines[:], "\n", context.temp_allocator), true}
	})
	replay_golden(t, "summary", proc(t: ^testing.T, input: string) -> Golden_Result {
		results := results_of(t, input)
		defer results_destroy(&results)
		statistics := statistics_of(results[:])
		return {statistics_summary(&statistics, context.temp_allocator), true}
	})
	replay_golden(t, "report", proc(t: ^testing.T, input: string) -> Golden_Result {
		results := results_of(t, input)
		defer results_destroy(&results)
		return {report(results[:], "/nonexistent", context.temp_allocator), true}
	})
}

@(test)
port__model__seconds_round_to_nanoseconds_as_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_golden(
		t,
		"duration",
		proc(t: ^testing.T, input: string) -> Golden_Result {
			bits, _ := strconv.parse_u64_of_base(input, 16)
			duration, ok := support.duration_try_from_secs_f64(transmute(f64)bits)
			if !ok {
				// The procs only say that the length doesn't fit; the golden
				// says why.
				reason := "either too big or NaN" if bits >> 63 == 0 else "negative"
				return {fmt.tprintf("cannot convert float seconds to Duration: value is %s", reason), false}
			}
			return {fmt.tprint(i64(duration)), true}
		},
	)
}

@(test)
port__model__paths_compare_by_component :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_golden(t, "path_equal", proc(t: ^testing.T, input: string) -> Golden_Result {
		pair := golden_pair(t, input)
		a, _ := serde_json.value_as_str(pair[0])
		b, _ := serde_json.value_as_str(pair[1])
		return {fmt.tprint(support.path_equal(a, b)), true}
	})
}

// Every heap owner's copy equals it, and outlives it.
@(test)
port__model__a_copy_outlives_its_original :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := golden_json(
		t,
		`{"metadata": {"test": {"queryGeometry": [1, 2], "queryOptions": {"layers": ["a"], "filter": ["==", "b", 1]},
		"operations": [["wait"], ["wait", 5], ["idle"], ["easeTo", {"zoom": 1, "padding": {"top": 1, "left": 2, "bottom": 3, "right": 4}}],
		["sleep", 5], ["addImage", "a", "b"], ["removeImage", "a"], ["setStyle", "url"], ["setStyle", {"a": 1}], ["setZoom", 1],
		["setPadding", {"top": 1, "left": 2, "bottom": 3, "right": 4}], ["setCenterClampedToGround", true], ["setFilter", "a", ["b"]],
		["setLayerZoomRange", "a", 1, 2], ["setPaintProperty", "a", "b", {"c": 1}], ["setLight", {"d": 1}], ["setTerrain"],
		["addLayer", {"id": "a"}, "b"], ["addLayer", {"id": "a"}], ["removeLayer", "a"], ["addSource", "a", {"type": "x"}],
		["removeSource", "a"], ["setGlobalStateProperty", "a", [1]], ["setFeatureState", {"source": "a", "id": 7}, {"hover": {"x": "y"}}],
		["getFeatureState", {"source": "a", "sourceLayer": "b"}], ["removeFeatureState", {"source": "a"}, "k"],
		["setTileLodZoomShift", 1]]}}}`,
	)
	options, err := parse_options(&style)
	testing.expect_value(t, err, nil)
	query, has_query := options.query.?
	if !testing.expect(t, has_query) do return
	query_copy := query_clone(&query)
	defer query_destroy(&query_copy)
	testing.expect(t, query_equal(&query, &query_copy))
	copies := make([dynamic]Operation, 0, len(options.operations))
	defer {
		support.destroy_list(&copies, operation_destroy)
	}
	for &operation, i in options.operations {
		append(&copies, operation_clone(&operation))
		for &other, j in options.operations {
			testing.expectf(t, operation_equal(&copies[i], &other) == (i == j), "operations %d and %d", i, j)
		}
	}
	test_options_destroy(&options)
	again, again_err := parse_options(&style)
	defer test_options_destroy(&again)
	testing.expect_value(t, again_err, nil)
	if !testing.expect_value(t, len(copies), len(again.operations)) do return
	for &operation, i in again.operations {
		testing.expectf(t, operation_equal(&copies[i], &operation), "operation %d", i)
	}

	assets := make([dynamic]string)
	append(&assets, strings.clone("a//b"), strings.clone("c"))
	config := Map_Config {
		map_mode      = .Tile,
		fade_duration = time.Second,
		size          = {1, 2},
		pixel_ratio   = 2.0,
		max_pitch     = 60.0,
		assets        = assets,
	}
	config_copy := map_config_clone(&config)
	defer map_config_destroy(&config_copy)
	testing.expect(t, map_config_equal(&config, &config_copy))
	map_config_destroy(&config)
	testing.expect_value(t, len(config_copy.assets), 2)
	testing.expect_value(t, config_copy.assets[0], "a//b")
	delete(config_copy.assets[0])
	config_copy.assets[0] = strings.clone("a/b/")
	other := map_config_clone(&config_copy)
	defer map_config_destroy(&other)
	testing.expect(t, map_config_equal(&config_copy, &other))
	other.max_pitch = nil
	testing.expect(t, !map_config_equal(&config_copy, &other))

	error := Map_Error(Map_Error_Unsupported("why"))
	error_copy := map_error_clone(error)
	defer map_error_destroy(&error_copy)
	testing.expect(t, map_error_equal(error, error_copy))
	testing.expect(t, !map_error_equal(error, Map_Error_Failed("why")))
	b := strings.builder_make(context.temp_allocator)
	map_error_format(&b, error_copy)
	testing.expect_value(t, strings.to_string(b), "Unsupported: why")
}

@(test)
port__watchdog__a_timeout_says_what_the_test_was_doing :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_golden(t, "timed_out", proc(t: ^testing.T, input: string) -> Golden_Result {
		limit, _, during := strings.partition(input, " ")
		nanoseconds, _ := strconv.parse_i64_of_base(limit, 10)
		timed_out := Test_Timed_Out {
			limit = time.Duration(nanoseconds),
		}
		if during != "" {
			timed_out.during = during
		}
		return {test_timed_out_message(&timed_out, context.temp_allocator), true}
	})
}

// `check_deadline` returns the timeout on every call until its scope ends.
@(test)
port__watchdog__a_passed_deadline_is_returned_until_the_guard_stops_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer doing(nil)
	testing.expect_value(t, testkit.maybe(remaining()), nil)
	testing.expect_value(t, check_deadline(), nil)
	{
		doing("before the test")
		watchdog := Watchdog {
			limit = 0,
		}
		watchdog_arm(&watchdog)
		testing.expect_value(t, testkit.maybe(remaining()), Maybe(time.Duration)(0))
		testing.expect_value(t, check_deadline(), Maybe(Test_Timed_Out)(Test_Timed_Out{}))
		doing("while testing")
		testing.expect_value(t, check_deadline(), Maybe(Test_Timed_Out)(Test_Timed_Out{during = "while testing"}))
	}
	testing.expect_value(t, testkit.maybe(remaining()), nil)
	testing.expect_value(t, check_deadline(), nil)
	{
		watchdog := Watchdog {
			limit = time.Hour,
		}
		watchdog_arm(&watchdog)
		left, limited := remaining()
		testing.expect(t, limited && left > 0 && left <= time.Hour)
		testing.expect_value(t, check_deadline(), nil)
	}
	{
		// A limit too far away to be a time is no limit.
		watchdog := Watchdog {
			limit = max(time.Duration),
		}
		watchdog_arm(&watchdog)
		testing.expect_value(t, testkit.maybe(remaining()), nil)
		testing.expect_value(t, check_deadline(), nil)
	}
}

// Each member of `metadata.test` and each argument of an operation reaches its
// own field, which the golden's lines don't say.

@(test)
port__options__each_member_sets_its_option :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse :: proc(t: ^testing.T, test: string, loc := #caller_location) -> Test_Options {
		style := serde_json.json_object(
			{"metadata", serde_json.json_object({"test", golden_json(t, test)}, allocator = context.temp_allocator)},
			allocator = context.temp_allocator,
		)
		options, err := parse_options(&style)
		testing.expect_value(t, err, nil, loc)
		return options
	}

	defaults := parse(t, "{}")
	defer test_options_destroy(&defaults)
	testing.expect(t, defaults.cross_source_collisions)
	testing.expect_value(t, defaults.terrain_skirt_length, Terrain_Skirt_Length.Auto)
	testing.expect(t, !defaults.axonometric)
	testing.expect_value(t, defaults.max_pitch, nil)
	testing.expect_value(t, defaults.max_zoom, nil)
	testing.expect(t, !defaults.show_padding)
	testing.expect(t, !defaults.tile_boundaries)
	testing.expect(t, !defaults.collision_boxes)
	testing.expect_value(t, defaults.report_size, nil)

	given := parse(
		t,
		`{"width": 90, "height": 70, "pixelRatio": 1.3, "allowed": 0.01, "threshold": 0.5,
		"crossSourceCollisions": false, "terrainSkirtLength": "none", "axonometric": true, "skew": [0.25, 0.75],
		"maxPitch": 85, "maxZoom": 12, "reportWidth": 7,
		"source-replace": [{"replace": "a", "with": "b"}, {"replace": "c", "with": "d"}],
		"queryGeometry": [[1, 2], [3, 4]], "queryOptions": {"layers": ["x", "y"], "filter": ["has", "z"]}}`,
	)
	defer test_options_destroy(&given)
	testing.expect_value(t, given.size, {90, 70})
	testing.expect_value(t, given.pixel_ratio, 1.3)
	testing.expect_value(t, given.allowed, 0.01)
	testing.expect_value(t, given.threshold, 0.5)
	testing.expect(t, !given.cross_source_collisions)
	testing.expect_value(t, given.terrain_skirt_length, Terrain_Skirt_Length.None)
	testing.expect(t, given.axonometric)
	testing.expect_value(t, given.x_skew, 0.25)
	testing.expect_value(t, given.y_skew, 0.75)
	testing.expect_value(t, given.max_pitch, 85.0)
	testing.expect_value(t, given.max_zoom, 12.0)
	// A height that isn't given is the render's, 70 * 1.3 = 91 in f64.
	testing.expect_value(t, given.report_size, {7, 91})
	if testing.expect_value(t, len(given.source_replace), 2) {
		testing.expect_value(t, given.source_replace[0], [2]string{"a", "b"})
		testing.expect_value(t, given.source_replace[1], [2]string{"c", "d"})
	}
	query, has_query := given.query.?
	if !testing.expect(t, has_query) do return
	testing.expect_value(t, query.geometry, Query_Geometry([2][2]f64{{1, 2}, {3, 4}}))
	layers, has_layers := query.layers.?
	testing.expect(t, has_layers && len(layers) == 2 && layers[0] == "x" && layers[1] == "y")
	filter, has_filter := query.filter.?
	testing.expect(t, has_filter)
	testing.expect_value(t, serde_json.to_string(filter, context.temp_allocator), `["has","z"]`)

	// Each of the three flags alone.
	padded := parse(t, `{"showPadding": true}`)
	defer test_options_destroy(&padded)
	testing.expect(t, padded.show_padding && !padded.tile_boundaries && !padded.collision_boxes)
	tiles := parse(t, `{"debug": true}`)
	defer test_options_destroy(&tiles)
	testing.expect(t, !tiles.show_padding && tiles.tile_boundaries && !tiles.collision_boxes)
	collisions := parse(t, `{"collisionDebug": true}`)
	defer test_options_destroy(&collisions)
	testing.expect(t, !collisions.show_padding && !collisions.tile_boundaries && collisions.collision_boxes)
}

@(test)
port__operations__each_argument_sets_its_field :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_parsed :: proc(t: ^testing.T, operation: string, expected: Operation, loc := #caller_location) {
		operations, err := parse_operations({golden_json(t, operation)})
		defer operations_destroy(&operations, context.allocator)
		testing.expect_value(t, err, nil, loc)
		if !testing.expect_value(t, len(operations), 1, loc) do return
		expected := expected
		testing.expectf(
			t,
			operation_equal(&operations[0], &expected),
			"%v isn't %v",
			operations[0],
			expected,
			loc = loc,
		)
	}
	value := golden_json(t, `{"a": [1]}`)
	center, center_err := mln_style.lat_lng_make(20, 10)
	testing.expect_value(t, center_err, nil)

	expect_parsed(t, `["sleep"]`, Operation_Sleep(3 * time.Second))
	expect_parsed(t, `["sleep", "1e3"]`, Operation_Sleep(time.Second))
	expect_parsed(t, `["addImage", "n", "p"]`, Operation_Add_Image{"n", "p", 1.0, false})
	expect_parsed(
		t,
		`["updateImage", "n", "p", {"pixelRatio": 2, "sdf": true}]`,
		Operation_Add_Image{"n", "p", 2.0, true},
	)
	expect_parsed(t, `["removeImage", "n"]`, Operation_Remove_Image("n"))
	expect_parsed(t, `["setStyle", "u"]`, Operation_Set_Style{Style_Source_Url("u")})
	expect_parsed(t, `["setStyle", {"a": [1]}]`, Operation_Set_Style{Style_Source_Json(`{"a":[1]}`)})
	expect_parsed(t, `["setBearing", 1]`, Operation_Set_Camera{bearing = 1.0})
	expect_parsed(t, `["setPitch", 1]`, Operation_Set_Camera{pitch = 1.0})
	expect_parsed(t, `["setRoll", 1]`, Operation_Set_Camera{roll = 1.0})
	expect_parsed(t, `["setCenterElevation", 1]`, Operation_Set_Camera{center_altitude = 1.0})
	expect_parsed(
		t,
		`["easeTo", {"center": [10, 20], "zoom": 1, "bearing": 2, "pitch": 3, "duration": 250}]`,
		Operation_Ease_To {
			camera = Camera{center = center, zoom = 1.0, bearing = 2.0, pitch = 3.0},
			duration = 250 * time.Millisecond,
		},
	)
	expect_parsed(t, `["setCenterClampedToGround", false]`, Operation_Set_Center_Clamped_To_Ground(false))
	expect_parsed(t, `["setCenterClampedToGround", true]`, Operation_Set_Center_Clamped_To_Ground(true))
	expect_parsed(t, `["setFilter", "l", {"a": [1]}]`, Operation_Set_Filter{"l", value})
	expect_parsed(t, `["setLayerZoomRange", "l", 1, 2]`, Operation_Set_Layer_Zoom_Range{"l", 1, 2})
	expect_parsed(t, `["setPaintProperty", "l", "n", {"a": [1]}]`, Operation_Set_Layer_Property{"l", "n", value})
	expect_parsed(t, `["setLayoutProperty", "l", "n", {"a": [1]}]`, Operation_Set_Layer_Property{"l", "n", value})
	expect_parsed(t, `["setLight", {"a": [1]}]`, Operation_Set_Light{value})
	expect_parsed(t, `["setTerrain", {"a": [1]}]`, Operation_Set_Terrain{value})
	expect_parsed(t, `["addLayer", {"a": [1]}]`, Operation_Add_Layer{value, nil})
	expect_parsed(t, `["addLayer", {"a": [1]}, "b"]`, Operation_Add_Layer{value, "b"})
	expect_parsed(t, `["removeLayer", "l"]`, Operation_Remove_Layer("l"))
	expect_parsed(t, `["addSource", "s", {"a": [1]}]`, Operation_Add_Source{"s", value})
	expect_parsed(t, `["removeSource", "s"]`, Operation_Remove_Source("s"))
	expect_parsed(t, `["setGlobalStateProperty", "n", {"a": [1]}]`, Operation_Set_Global_State_Property{"n", value})
	expect_parsed(
		t,
		`["getFeatureState", {"source": "s", "sourceLayer": "l", "id": "i"}]`,
		Operation_Get_Feature_State{{"s", "l", "i"}},
	)
	expect_parsed(
		t,
		`["removeFeatureState", {"source": "s"}, "k"]`,
		Operation_Remove_Feature_State{Feature_Selector{source = "s"}, "k"},
	)
	expect_parsed(t, `["setTileLodZoomShift", -1.5]`, Operation_Set_Tile_Lod_Zoom_Shift(-1.5))
	expect_parsed(t, `["resize", 3, 4]`, Operation_Resize{3, 4})
}
