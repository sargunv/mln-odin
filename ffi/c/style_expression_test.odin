#+test
#+private file
package mln_ffi_c

import "core:fmt"
import "core:log"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"

// What `json_` evaluates to without inputs, as JSON. Returns memory from
// `allocator`.
evaluate :: proc(t: ^testing.T, json_: string, allocator := context.allocator) -> string {
	text := mln_buffer_view {
		data = raw_data(json_),
		size = uint(len(json_)),
	}
	expression: mln_style_expression
	result: [64]u8
	length: uint
	status_ := _export_mln_style_expression_create(text, nil, &expression, nil)
	testing.expect_value(t, status_, mln_status.OK)
	status_ = _export_mln_style_expression_evaluate(expression, nil, &result[0], len(result), &length, nil)
	testing.expect_value(t, status_, mln_status.OK)
	tests_dispose(u64(expression))
	return strings.clone(string(result[:length]), allocator)
}

@(test)
style_expression__tests__the_deepest_expression_parses_and_evaluates_on_a_small_stack :: proc(t: ^testing.T) {
	testkit.begin(t)
	// serde_json's recursion limit, as nested sums, from a thread with
	// musl's default stack.
	depth := 126
	Captures :: struct {
		t:    ^testing.T,
		json: string, // Borrowed: valid until the thread is joined.
	}
	captures := Captures {
		t    = t,
		json = fmt.tprintf(
			"%s1%s",
			strings.repeat(`["+", 1, `, depth, context.temp_allocator),
			strings.repeat("]", depth, context.temp_allocator),
		),
	}
	thread, err := mln_engine.builder_spawn(
		mln_engine.Builder{stack_size = 128 << 10},
		support.task_make(captures, proc(captures: ^Captures, result: ^string) {
				result^ = evaluate(captures.t, captures.json)
			}),
	)
	if !testing.expect_value(t, err, platform.NO_ERROR) {
		return
	}
	result := mln_engine.join_handle_join(thread)
	defer delete(result)
	testing.expect_value(t, result, fmt.tprintf("%d.0", depth + 1))
}

@(test)
style_expression__tests__unset_camera_input_is_never_materialized :: proc(t: ^testing.T) {
	testkit.begin(t)
	raw: mln_style_expression_inputs
	// Fill the omitted `camera` bytes with `0xFF` (invalid `bool`
	// representation for `is_globe`).
	raw.size = size_of(mln_style_expression_inputs)
	raw.fields = {.ZOOM}
	raw.zoom = 5.0
	mem.set(&raw.camera, 0xFF, size_of(raw.camera))
	inputs, err := read_inputs(&raw)
	defer inputs_destroy(&inputs)
	testing.expect(t, err == nil)
	testing.expect_value(t, inputs.zoom, 5.0)
	testing.expect(t, inputs.camera == nil)
}

@(test)
style_expression__tests__unset_options_are_never_materialized :: proc(t: ^testing.T) {
	testkit.begin(t)
	raw: mln_style_expression_options
	// The omitted optional members hold bytes that no type and no registry has,
	// so an eager read of them fails.
	mem.set(&raw, 0xAA, size_of(raw))
	raw.size = size_of(mln_style_expression_options)
	raw.fields = {}
	expected, functions, err := read_options(&raw)
	defer support.arc_release(functions)
	testing.expect(t, err == nil)
	testing.expect(t, expected == nil)
}

@(test)
style_expression__tests__builtin_pitch_and_bearing_read_camera_inputs :: proc(t: ^testing.T) {
	testkit.begin(t)
	json_ := `["+", ["pitch"], ["bearing"]]`
	text := mln_buffer_view {
		data = raw_data(json_),
		size = uint(len(json_)),
	}
	expression: mln_style_expression
	testing.expect_value(t, _export_mln_style_expression_create(text, nil, &expression, nil), mln_status.OK)

	inputs := mln_style_expression_inputs {
		size = size_of(mln_style_expression_inputs),
		fields = {.CAMERA},
		zoom = 0.0,
		color_ramp_parameter = 0.0,
		feature = mln_buffer_view{data = nil, size = 0},
		feature_state = mln_buffer_view{data = nil, size = 0},
		global_state = mln_buffer_view{data = nil, size = 0},
		canonical_tile_id = mln_canonical_tile_id{z = 0, x = 0, y = 0},
		available_images = nil,
		available_image_count = 0,
		camera = mln_style_expression_camera {
			zoom = 12.0,
			bearing = -15.0,
			pitch = 45.0,
			roll = 0.0,
			field_of_view = 36.87,
			center = mln_lat_lng{latitude = 0.0, longitude = 0.0},
			center_altitude = 0.0,
			viewport_width = 512.0,
			viewport_height = 512.0,
			meters_per_pixel = 1.0,
			is_globe = false,
		},
	}
	out: [64]u8
	length: uint
	testing.expect_value(
		t,
		_export_mln_style_expression_evaluate(expression, &inputs, &out[0], len(out), &length, nil),
		mln_status.OK,
	)
	testing.expect_value(t, string(out[:length]), "30.0")

	// Without camera inputs, both default to 0.
	testing.expect_value(
		t,
		_export_mln_style_expression_evaluate(expression, nil, &out[0], len(out), &length, nil),
		mln_status.OK,
	)
	testing.expect_value(t, string(out[:length]), "0.0")
	tests_dispose(u64(expression))
}

// Every type, input, error and form of a result, against what the oracle
// answered (testdata/style/README.md).
@(test)
port__style_expression__answers_as_the_rust_api :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/style/expressions.txt")
	golden, read_err := os.read_entire_file(path, context.temp_allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s: %v", path, read_err) {
		return
	}
	text :: proc(value: string) -> mln_buffer_view {
		return mln_buffer_view{data = raw_data(value) if value != "" else nil, size = uint(len(value))}
	}
	number :: proc(t: ^testing.T, value: string) -> f64 {
		result, ok := strconv.parse_f64(value)
		testing.expectf(t, ok, "%q is not a number", value)
		return result
	}
	bits :: proc(t: ^testing.T, value: string) -> u32 {
		result, ok := strconv.parse_u64_of_base(value, 10)
		testing.expectf(t, ok && result <= u64(max(u32)), "%q is not a u32", value)
		return u32(result)
	}
	answer :: proc(status_: mln_status, text: string) -> string {
		return strings.trim_right_space(fmt.tprintf("%d %s", i32(status_), text))
	}

	builder: mln_registry_builder
	bare: mln_registry
	testing.expect_value(t, _export_mln_registry_builder_create(false, &builder, nil), mln_status.OK)
	testing.expect_value(t, _export_mln_registry_builder_build(builder, &bare, nil), mln_status.OK)
	defer tests_dispose(bare)

	count := 0
	for block in strings.split(string(golden), "\n\n", context.temp_allocator) {
		name, json_, create, info, evaluated: string
		options := mln_style_expression_options {
			size = size_of(mln_style_expression_options),
		}
		inputs := mln_style_expression_inputs {
			size = size_of(mln_style_expression_inputs),
		}
		has_options, has_inputs := false, false
		for line in strings.split_lines(block, context.temp_allocator) {
			if line == "" {
				continue
			}
			key, _, value := strings.partition(line, " ")
			switch key {
			case "case":
				name = value
			case "expr":
				json_ = value
			case "options":
				words := strings.fields(value, context.temp_allocator)
				has_options = true
				options.fields = transmute(mln_style_expression_option_fields)bits(t, words[0])
				options.expected_type = {
					kind       = mln_style_expression_type_kind(bits(t, words[1])),
					item_kind  = mln_style_expression_type_kind(bits(t, words[2])),
					item_count = bits(t, words[3]),
				}
				options.registry = bare if words[4] == "bare" else NULL
			case "inputs":
				words := strings.fields(value, context.temp_allocator)
				has_inputs = true
				inputs.fields = transmute(mln_style_expression_input_fields)bits(t, words[0])
				inputs.zoom = number(t, words[1])
				inputs.color_ramp_parameter = number(t, words[2])
			case "tile":
				words := strings.fields(value, context.temp_allocator)
				inputs.canonical_tile_id = {bits(t, words[0]), bits(t, words[1]), bits(t, words[2])}
			case "images":
				ids := strings.split(value, "|", context.temp_allocator)
				views := make([]mln_buffer_view, len(ids), context.temp_allocator)
				for id, i in ids {
					views[i] = text(id)
				}
				inputs.available_images = raw_data(views)
				inputs.available_image_count = len(views)
			case "camera":
				words := strings.fields(value, context.temp_allocator)
				v: [11]f64
				for &n, i in v {
					n = number(t, words[i])
				}
				inputs.camera = {
					zoom = v[0],
					bearing = v[1],
					pitch = v[2],
					roll = v[3],
					field_of_view = v[4],
					center = {latitude = v[5], longitude = v[6]},
					center_altitude = v[7],
					viewport_width = v[8],
					viewport_height = v[9],
					meters_per_pixel = v[10],
					is_globe = number(t, words[11]) != 0,
				}
			case "feature":
				inputs.feature = text(value)
			case "state":
				inputs.feature_state = text(value)
			case "global":
				inputs.global_state = text(value)
			case "create":
				create = value
			case "info":
				info = value
			case "evaluate":
				evaluated = value
			case:
				testing.expectf(t, false, "%s: unknown line %q", name, line)
			}
		}
		count += 1

		diagnostic := mln_diagnostic {
			size = size_of(mln_diagnostic),
		}
		expression: mln_style_expression
		status_ := _export_mln_style_expression_create(
			text(json_),
			&options if has_options else nil,
			&expression,
			&diagnostic,
		)
		message := string(cstring(&diagnostic.message[0])) if status_ != .OK else ""
		got := answer(status_, message)
		testing.expectf(t, got == create, "%s: create: got %s, expected %s", name, got, create)
		if status_ != .OK {
			testing.expectf(t, expression == NULL, "%s: a failed create gave a handle", name)
			continue
		}
		defer tests_dispose(expression)

		out_info := mln_style_expression_info {
			size = size_of(mln_style_expression_info),
		}
		testing.expect_value(t, _export_mln_style_expression_get_info(expression, &out_info, nil), mln_status.OK)
		got = fmt.tprintf("%d %d", int(out_info.is_feature_constant), int(out_info.is_zoom_constant))
		testing.expectf(t, got == info, "%s: info: got %s, expected %s", name, got, info)

		out: [4096]u8
		length: uint
		diagnostic.message[0] = 0
		status_ = _export_mln_style_expression_evaluate(
			expression,
			&inputs if has_inputs else nil,
			&out[0],
			len(out),
			&length,
			&diagnostic,
		)
		result := string(out[:length]) if status_ == .OK else string(cstring(&diagnostic.message[0]))
		got = answer(status_, result)
		if !mln_style.HAS_LOCALE_SERVICES && strings.contains(got, "locale services are unsupported") {
			log.info("skipping a result: no locale services on this system")
			continue
		}
		testing.expectf(t, got == evaluated, "%s: evaluate: got %s, expected %s", name, got, evaluated)
	}
	testing.expect_value(t, count, strings.count(string(golden), "case "))
}

// The bytes of a result: its length without a buffer, and what a short buffer
// and null arguments give.
@(test)
port__style_expression__checks_its_outputs :: proc(t: ^testing.T) {
	testkit.begin(t)
	json_ := `["literal","abc"]`
	text := mln_buffer_view {
		data = raw_data(json_),
		size = uint(len(json_)),
	}
	diagnostic := mln_diagnostic {
		size = size_of(mln_diagnostic),
	}
	expect_refusal :: proc(
		t: ^testing.T,
		status_: mln_status,
		diagnostic: ^mln_diagnostic,
		expected: string,
		loc := #caller_location,
	) {
		testing.expect_value(t, status_, mln_status.INVALID_ARGUMENT, loc = loc)
		testing.expect_value(t, string(cstring(&diagnostic.message[0])), expected, loc = loc)
	}
	expect_refusal(
		t,
		_export_mln_style_expression_create(text, nil, nil, &diagnostic),
		&diagnostic,
		"out_expression must point to the null handle",
	)
	expression: mln_style_expression
	testing.expect_value(t, _export_mln_style_expression_create(text, nil, &expression, nil), mln_status.OK)
	expect_refusal(
		t,
		_export_mln_style_expression_create(text, nil, &expression, &diagnostic),
		&diagnostic,
		"out_expression must point to the null handle",
	)
	out: [8]u8
	length: uint = 99
	evaluate_ :: _export_mln_style_expression_evaluate
	testing.expect_value(t, evaluate_(expression, nil, nil, 0, &length, nil), mln_status.OK)
	testing.expect_value(t, length, 5)
	// A buffer without room for the text and its NUL is left alone.
	for capacity in ([?]uint{3, 5}) {
		length = 99
		testing.expect_value(t, evaluate_(expression, nil, &out[0], capacity, &length, nil), mln_status.OK)
		testing.expect_value(t, length, 5)
		testing.expect_value(t, out, [8]u8{})
	}
	testing.expect_value(t, evaluate_(expression, nil, &out[0], 6, &length, nil), mln_status.OK)
	testing.expect_value(t, out, [8]u8{'"', 'a', 'b', 'c', '"', 0, 0, 0})
	expect_refusal(
		t,
		evaluate_(expression, nil, nil, 8, &length, &diagnostic),
		&diagnostic,
		"out_json must not be null when json_capacity is nonzero",
	)
	expect_refusal(
		t,
		evaluate_(expression, nil, &out[0], 8, nil, &diagnostic),
		&diagnostic,
		"out_json_length must not be null",
	)
	expect_refusal(
		t,
		_export_mln_style_expression_get_info(expression, nil, &diagnostic),
		&diagnostic,
		"out_info must not be null",
	)
	missing := mln_style_expression_inputs {
		size                  = size_of(mln_style_expression_inputs),
		available_image_count = 1,
	}
	expect_refusal(
		t,
		evaluate_(expression, &missing, &out[0], 8, &length, &diagnostic),
		&diagnostic,
		"available_images must not be null when available_image_count is nonzero",
	)
	info := mln_style_expression_info {
		size = 3,
	}
	expect_refusal(
		t,
		_export_mln_style_expression_get_info(expression, &info, &diagnostic),
		&diagnostic,
		"mln_style_expression_info.size is too small",
	)
	tests_dispose(expression)
	info.size = size_of(mln_style_expression_info)
	testing.expect_value(t, evaluate_(expression, nil, &out[0], 8, &length, nil), mln_status.INVALID_STATE)
	testing.expect_value(t, _export_mln_style_expression_get_info(expression, &info, nil), mln_status.INVALID_STATE)
}

// Every input is copied to its own member, and a bad text is named.
@(test)
port__style_expression__inputs_keep_their_members :: proc(t: ^testing.T) {
	testkit.begin(t)
	text :: proc(value: string) -> mln_buffer_view {
		return mln_buffer_view{data = raw_data(value), size = uint(len(value))}
	}
	images := [?]mln_buffer_view{text("b"), text("a"), text("b")}
	raw := mln_style_expression_inputs {
		size = size_of(mln_style_expression_inputs),
		fields = {.ZOOM, .COLOR_RAMP_PARAMETER, .CANONICAL_TILE_ID, .CAMERA},
		zoom = 1,
		color_ramp_parameter = 2,
		feature = text("f"),
		feature_state = text("s"),
		global_state = text("g"),
		canonical_tile_id = {z = 3, x = 1, y = 2},
		available_images = &images[0],
		available_image_count = len(images),
		camera = {
			zoom = 3,
			bearing = 4,
			pitch = 5,
			roll = 6,
			field_of_view = 7,
			center = {latitude = 8, longitude = 9},
			center_altitude = 10,
			viewport_width = 11,
			viewport_height = 12,
			meters_per_pixel = 13,
			is_globe = true,
		},
	}
	inputs, err := read_inputs(&raw)
	defer inputs_destroy(&inputs)
	testing.expect(t, err == nil)
	testing.expect_value(t, inputs.zoom, 1.0)
	testing.expect_value(t, inputs.color_ramp_parameter, 2.0)
	testing.expect_value(t, inputs.feature, "f")
	testing.expect_value(t, inputs.feature_state, "s")
	testing.expect_value(t, inputs.global_state, "g")
	tile, _ := inputs.canonical_tile_id.?
	testing.expect_value(t, [3]u32{u32(tile.z), tile.x, tile.y}, [3]u32{3, 1, 2})
	testing.expect_value(t, mln_style.sorted_set_len(&inputs.available_images), 2)
	camera, _ := inputs.camera.?
	testing.expect_value(
		t,
		[11]f64 {
			camera.zoom,
			camera.bearing,
			camera.pitch,
			camera.roll,
			camera.field_of_view,
			camera.center.lat,
			camera.center.lon,
			camera.center_altitude,
			camera.viewport_width,
			camera.viewport_height,
			camera.meters_per_pixel,
		},
		[11]f64{3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13},
	)
	testing.expect(t, camera.is_globe)

	expect_error :: proc(t: ^testing.T, raw: mln_style_expression_inputs, expected: string, loc := #caller_location) {
		raw := raw
		raw.size = size_of(mln_style_expression_inputs)
		_, err := read_inputs(&raw)
		testing.expect(t, err != nil && err.message == expected, err.message if err != nil else "", loc = loc)
	}
	no_bytes := mln_buffer_view {
		size = 1,
	}
	expect_error(t, {feature = no_bytes}, "feature is null with a nonzero size")
	expect_error(t, {feature_state = no_bytes}, "feature_state is null with a nonzero size")
	expect_error(t, {global_state = no_bytes}, "global_state is null with a nonzero size")
	// The texts and images that were already copied are freed.
	images[1] = text("a\xffb")
	expect_error(
		t,
		{feature = text("f"), available_images = &images[0], available_image_count = 3},
		"available image ID is not valid UTF-8: invalid utf-8 sequence of 1 bytes from index 1",
	)
}
