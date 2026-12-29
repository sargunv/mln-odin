package mln_ffi_c

import "base:runtime"
import "core:slice"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

// `style_expression.h`: style expressions parsed and evaluated without a map.
//
// Both run on the parse thread (parse_thread.odin), so a deep expression
// needs no stack from the caller's thread.

// Parsed expressions, which only evaluation reads, so any number of threads
// may evaluate one at once.
@(private = "file")
parsed_expressions := Handle_Table(mln_style.Shared_Expr) {
	kind = .Style_Expression,
}

// The type is from `allocator`. Leaves it nil.
@(private = "file")
maybe_type_destroy :: proc(self: ^Maybe(mln_style.Type), allocator: runtime.Allocator) {
	if type, ok := &self.?; ok {
		mln_style.type_destroy(type, allocator)
	}
	self^ = nil
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file")
parse_json :: proc(
	text: string,
	name: string,
	allocator := context.allocator,
) -> (
	value: serde_json.Value,
	err: Error,
) {
	json_err: serde_json.Error
	value, json_err = serde_json.from_str(text, allocator)
	if json_err != nil {
		return nil, error_invalid_argumentf("%s is not valid JSON: %s", name, serde_json.error_text(json_err))
	}
	return value, nil
}

// `ok` is false for a kind that is an array or none of the header's.
@(private = "file", require_results)
type_kind :: proc(kind: mln_style_expression_type_kind) -> (type: mln_style.Type, ok: bool) {
	#partial switch kind {
	case .VALUE:
		return mln_style.Type_Value{}, true
	case .NUMBER:
		return mln_style.Type_Number{}, true
	case .STRING:
		return mln_style.Type_String{}, true
	case .BOOLEAN:
		return mln_style.Type_Boolean{}, true
	case .COLOR:
		return mln_style.Type_Color{}, true
	case .OBJECT:
		return mln_style.Type_Object{}, true
	case .FORMATTED:
		return mln_style.Type_Formatted{}, true
	case .IMAGE:
		return mln_style.Type_Image{}, true
	case .PADDING:
		return mln_style.Type_Padding{}, true
	case .VARIABLE_ANCHOR_OFFSET_COLLECTION:
		return mln_style.Type_Variable_Anchor_Offset_Collection{}, true
	}
	return {}, false
}

// Returns memory from `allocator`; free it with `mln_style.type_destroy`.
@(private = "file")
expected_type :: proc(
	expected: mln_style_expression_type,
	allocator := context.allocator,
) -> (
	type: mln_style.Type,
	err: Error,
) {
	if expected.kind != .ARRAY {
		scalar, ok := type_kind(expected.kind)
		if !ok {
			return {}, error_invalid_argument("expected_type.kind is unknown")
		}
		return scalar, nil
	}
	if expected.item_kind == .ARRAY {
		return {}, error_invalid_argument("expected_type.item_kind must not be an array")
	}
	item, ok := type_kind(expected.item_kind)
	if !ok {
		return {}, error_invalid_argument("expected_type.item_kind is unknown")
	}
	if expected.item_count == 0 {
		return mln_style.type_array(item, allocator), nil
	}
	return mln_style.type_array_n(item, int(expected.item_count), allocator), nil
}

// The type and function registry that a caller's options name, if any: a type
// from `allocator`, freed with `mln_style.type_destroy` (nil for none), and a new
// strong reference to the functions, which is nil only with an `err`.
//
// `options` is null or valid for `read_sized`.
@(private)
read_options :: proc(
	options: ^mln_style_expression_options,
	allocator := context.allocator,
) -> (
	expected: Maybe(mln_style.Type),
	functions: ^mln_style.Functions,
	err: Error,
) {
	if options == nil {
		return nil, mln_style.functions_with_builtins(), nil
	}
	// Optional members stay unread until their mask bits are verified.
	raw := read_sized(options) or_return
	fields := check_fields(
		raw.fields,
		KNOWN_STYLE_EXPRESSION_OPTION_FIELDS,
		"mln_style_expression_options.fields",
	) or_return
	type: Maybe(mln_style.Type)
	if .EXPECTED_TYPE in fields {
		type = expected_type(raw.expected_type, allocator) or_return
	}
	if .REGISTRY in fields && raw.registry != NULL {
		entry, resolve_err := registry_resolve(raw.registry)
		if resolve_err != nil {
			maybe_type_destroy(&type, allocator)
			return nil, nil, resolve_err
		}
		defer support.arc_release(entry)
		return type, support.arc_clone(mln_engine.registry_functions(entry.registry)), nil
	}
	return type, mln_style.functions_with_builtins(), nil
}

// Takes ownership of `expected`, which comes from `allocator`, on every path,
// and borrows `functions`. Returns a strong reference from `allocator`.
@(private = "file")
parse :: proc(
	json_: string,
	expected: Maybe(mln_style.Type),
	functions: ^mln_style.Functions,
	allocator := context.allocator,
) -> (
	expression: ^mln_style.Shared_Expr,
	err: Error,
) {
	expected := expected
	document, json_err := parse_json(json_, "expression", allocator)
	if json_err != nil {
		maybe_type_destroy(&expected, allocator)
		return {}, json_err
	}
	defer serde_json.value_destroy(&document, allocator)
	// A result that must be a string is coerced rather than asserted, as a
	// string layer property's is.
	annotation: Maybe(mln_style.Type_Annotation_Option)
	parsing: mln_style.Parsing_Context
	if type, ok := expected.?; ok {
		if _, is_string := type.(mln_style.Type_String); is_string {
			annotation = .Coerce
		}
		parsing = mln_style.parsing_context_with_expected(functions, type, allocator)
	} else {
		parsing = mln_style.parsing_context_make(functions, allocator)
	}
	defer mln_style.parsing_context_destroy(&parsing)
	convertible := mln_style.convertible_from_t(&document)
	parsed, ok := mln_style.parsing_context_parse_expression(&parsing, &convertible, annotation)
	if !ok {
		errors := mln_style.parsing_context_combined_errors(&parsing, context.temp_allocator)
		return {}, error_invalid_argumentf("expression: %s", errors)
	}
	// No value of another type holds a collator, so checking the result's
	// type keeps every result serializable.
	type := mln_style.expr_ty(&parsed.expr, context.temp_allocator)
	if _, is_collator := type.(mln_style.Type_Collator); is_collator {
		support.arc_release(parsed)
		return {}, error_invalid_argument("expression: a collator result has no JSON form")
	}
	return parsed, nil
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_style_expression_create :: proc(
	expression: mln_buffer_view,
	options: ^mln_style_expression_options,
	out_expression: ^mln_style_expression,
) -> Error {
	Captures :: struct {
		// Borrowed: valid until `run` returns.
		json:      string,
		expected:  Maybe(mln_style.Type), // Owned.
		functions: ^mln_style.Functions, // Borrowed: valid until `run` returns.
		allocator: runtime.Allocator,
	}
	Parsed :: struct {
		value: ^mln_style.Shared_Expr, // Strong.
		err:   Error,
	}
	// The expression outlives the call, and any thread may release it.
	allocator := support.process_allocator()
	out_handle(out_expression, "out_expression") or_return
	expected, functions := read_options(options, allocator) or_return
	defer support.arc_release(functions)
	json_, text_err := required_text(expression, "expression", context.temp_allocator)
	if text_err != nil {
		maybe_type_destroy(&expected, allocator)
		return text_err
	}
	parsed := run(
		support.task_make(Captures{json_, expected, functions, allocator}, proc(captures: ^Captures, out: ^Parsed) {
				expected := captures.expected
				captures.expected = nil
				out.value, out.err = parse(captures.json, expected, captures.functions, captures.allocator)
			}, proc(captures: ^Captures) {
				maybe_type_destroy(&captures.expected, captures.allocator)
			}),
	) or_return
	if parsed.err != nil {
		return parsed.err
	}
	handle := handle_table_insert(&parsed_expressions, parsed.value) or_return
	out_expression^ = mln_style_expression(handle)
	return nil
}

// Disposes of `expression`, as `mln_handle_dispose()` does.
@(private, require_results)
style_expression_dispose :: proc(expression: mln_style_expression) -> Error {
	// An evaluation that is running finishes with its own reference.
	object := handle_table_retire(&parsed_expressions, u64(expression)) or_return
	support.arc_release(object)
	return nil
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_style_expression_get_info :: proc(
	expression: mln_style_expression,
	out_info: ^mln_style_expression_info,
) -> Error {
	require_non_null(out_info, "out_info") or_return
	object := handle_table_get(&parsed_expressions, u64(expression)) or_return
	defer support.arc_release(object)
	info := mln_style_expression_info {
		is_feature_constant = !mln_style.expr_has(&object.expr, .Feature),
		is_zoom_constant    = !mln_style.expr_has(&object.expr, .Zoom),
	}
	return write_sized(out_info, &info)
}

// The inputs of one evaluation, copied from the caller's for the parse
// thread. The JSON ones are still text.
//
// Free it with `inputs_destroy`.
@(private)
Inputs :: struct {
	zoom:                 Maybe(f64),
	color_ramp_parameter: Maybe(f64),
	feature:              Maybe(string), // Owned.
	feature_state:        Maybe(string), // Owned.
	global_state:         Maybe(string), // Owned.
	canonical_tile_id:    Maybe(mln_style.Canonical_Tile_ID),
	available_images:     mln_style.Sorted_Set(string), // Owned, with the strings.
	camera:               Maybe(mln_style.Camera_Context),
	// What the strings are from.
	allocator:            runtime.Allocator,
}

// No inputs. Returns memory from `allocator`; free it with `inputs_destroy`.
@(private = "file", require_results)
inputs_make :: proc(allocator := context.allocator) -> Inputs {
	return {
		available_images = mln_style.sorted_set_make(string, proc(id: ^string) {delete(id^)}, allocator = allocator),
		allocator = allocator,
	}
}

@(private)
inputs_destroy :: proc(self: ^Inputs) {
	for text in ([3]Maybe(string){self.feature, self.feature_state, self.global_state}) {
		delete(text.? or_else "", self.allocator)
	}
	mln_style.sorted_set_destroy(&self.available_images)
	self^ = {}
}

@(private = "file")
read_camera :: proc(camera: ^mln_style_expression_camera) -> (result: mln_style.Camera_Context, err: Error) {
	value: mln_style.Camera_Context
	value.zoom = finite(camera.zoom, "camera.zoom") or_return
	value.bearing = finite(camera.bearing, "camera.bearing") or_return
	value.pitch = finite(camera.pitch, "camera.pitch") or_return
	value.roll = finite(camera.roll, "camera.roll") or_return
	value.field_of_view = finite(camera.field_of_view, "camera.field_of_view") or_return
	value.center = lat_lng(camera.center) or_return
	value.center_altitude = finite(camera.center_altitude, "camera.center_altitude") or_return
	value.viewport_width = finite(camera.viewport_width, "camera.viewport_width") or_return
	value.viewport_height = finite(camera.viewport_height, "camera.viewport_height") or_return
	value.meters_per_pixel = finite(camera.meters_per_pixel, "camera.meters_per_pixel") or_return
	value.is_globe = camera.is_globe
	return value, nil
}

// Checks and copies a caller's inputs. Returns memory from `allocator`; free it
// with `inputs_destroy`.
//
// `inputs` is null or valid for `read_sized`, and its views and its
// image array are valid for the header's use of them.
@(private)
read_inputs :: proc(
	inputs: ^mln_style_expression_inputs,
	allocator := context.allocator,
) -> (
	result: Inputs,
	err: Error,
) {
	// Reads `inputs`, which isn't null, into `out`. A failure leaves what it
	// has read there for the caller to destroy.
	read :: proc(inputs: ^mln_style_expression_inputs, out: ^Inputs, allocator: runtime.Allocator) -> (err: Error) {
		// Optional members (such as `camera` with its `bool is_globe`) stay
		// unread until their mask bits are verified.
		raw := read_sized(inputs) or_return
		fields := check_fields(
			raw.fields,
			KNOWN_STYLE_EXPRESSION_INPUT_FIELDS,
			"mln_style_expression_inputs.fields",
		) or_return
		if .ZOOM in fields {
			out.zoom = finite(raw.zoom, "zoom") or_return
		}
		if .COLOR_RAMP_PARAMETER in fields {
			out.color_ramp_parameter = finite(raw.color_ramp_parameter, "color_ramp_parameter") or_return
		}
		out.feature = optional_text(raw.feature, "feature", allocator) or_return
		out.feature_state = optional_text(raw.feature_state, "feature_state", allocator) or_return
		out.global_state = optional_text(raw.global_state, "global_state", allocator) or_return
		if .CANONICAL_TILE_ID in fields {
			out.canonical_tile_id = canonical_tile_id(raw.canonical_tile_id, "canonical_tile_id") or_return
		}
		if raw.available_image_count != 0 {
			if raw.available_images == nil {
				return error_invalid_argument(
					"available_images must not be null when available_image_count is nonzero",
				)
			}
			for view in slice.from_ptr(raw.available_images, int(raw.available_image_count)) {
				id := required_text(view, "available image ID", allocator) or_return
				mln_style.sorted_set_insert(&out.available_images, id)
			}
		}
		if .CAMERA in fields {
			out.camera = read_camera(&raw.camera) or_return
		}
		return nil
	}
	value := inputs_make(allocator)
	if inputs == nil {
		return value, nil
	}
	if read_err := read(inputs, &value, allocator); read_err != nil {
		inputs_destroy(&value)
		return {}, read_err
	}
	return value, nil
}

// Returns memory from `allocator`; free it with `mln_style.feature_destroy`.
@(private = "file")
parse_feature :: proc(
	text: string,
	allocator := context.allocator,
) -> (
	feature: mln_style.Feature(f64, mln_style.Property_Map),
	err: Error,
) {
	invalid :: proc(error: geojson.Error) -> Error {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "feature is invalid: ")
		geojson.error_format(&b, error)
		return error_invalid_argument(strings.to_string(b))
	}
	document := parse_json(text, "feature", allocator) or_return
	defer serde_json.value_destroy(&document, allocator)
	geo_json, json_err := geojson.geo_json_from_json(document, allocator)
	if json_err != nil {
		return {}, invalid(geojson.error_from_serde_json_error(json_err))
	}
	parsed, ok := geo_json.(geojson.Feature)
	if !ok {
		geojson.geo_json_destroy(&geo_json, allocator)
		return {}, error_invalid_argument("feature must contain one GeoJSON Feature")
	}
	converted, geo_err := mln_style.feature_try_from_feature(parsed, allocator)
	if geo_err != nil {
		return {}, invalid(geo_err)
	}
	return converted, nil
}

// `ok` is false for no `text`. Returns memory from `allocator`; free it with
// `mln_style.sorted_map_destroy`.
@(private = "file")
parse_object :: proc(
	text: Maybe(string),
	name: string,
	allocator := context.allocator,
) -> (
	object: mln_style.Value_Object,
	ok: bool,
	err: Error,
) {
	text_, given := text.?
	if !given {
		return {}, false, nil
	}
	document := parse_json(text_, name, allocator) or_return
	if !serde_json.value_is_object(document) {
		serde_json.value_destroy(&document, allocator)
		return {}, false, error_invalid_argumentf("%s must contain a JSON object", name)
	}
	value := mln_style.feature_value_from_json(document, allocator)
	is_object: bool
	object, is_object = mln_style.feature_value_into_object(value, allocator)
	if !is_object {
		mln_style.feature_value_destroy(&value, allocator)
		return {}, false, error_invalid_argumentf("%s must contain a JSON object", name)
	}
	return object, true, nil
}

// Evaluates `expression` and writes its result as JSON. Returns memory from
// `allocator`.
@(private = "file")
evaluate :: proc(
	expression: ^mln_style.Expr,
	inputs: ^Inputs,
	allocator := context.allocator,
) -> (
	json_: string,
	err: Error,
) {
	feature: mln_style.Feature(f64, mln_style.Property_Map)
	feature_text, has_feature := inputs.feature.?
	if has_feature {
		feature = parse_feature(feature_text, allocator) or_return
	}
	defer mln_style.feature_destroy(&feature, allocator)
	feature_state, has_feature_state := parse_object(inputs.feature_state, "feature_state", allocator) or_return
	defer mln_style.sorted_map_destroy(&feature_state)
	global_state, has_global_state := parse_object(inputs.global_state, "global_state", allocator) or_return
	defer mln_style.sorted_map_destroy(&global_state)
	cx := mln_style.Evaluation_Context {
		zoom                 = inputs.zoom,
		color_ramp_parameter = inputs.color_ramp_parameter,
		feature_state        = &feature_state if has_feature_state else nil,
		global_state         = &global_state if has_global_state else nil,
		available_images     = &inputs.available_images,
		camera               = inputs.camera,
	}
	if canonical, ok := &inputs.canonical_tile_id.?; ok {
		cx.canonical = canonical
	}
	result: mln_style.Expression_Value
	result_err: mln_style.Evaluation_Error
	if has_feature {
		result, result_err = mln_style.evaluate_feature_with_context(expression, &feature, cx, allocator)
	} else {
		result, result_err = mln_style.expr_evaluate(expression, &cx, allocator)
	}
	if result_err != nil {
		return "", error_invalid_argumentf("expression: %s", mln_style.evaluation_error_message(result_err))
	}
	defer mln_style.expression_value_destroy(&result, allocator)
	// A NaN or infinite number becomes null, as `JSON.stringify()` writes it.
	value := mln_style.to_feature_value(&result, allocator)
	defer mln_style.feature_value_destroy(&value, allocator)
	document := mln_style.value_to_json(&value, allocator)
	defer serde_json.value_destroy(&document, allocator)
	return serde_json.to_string(document, allocator), nil
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_style_expression_evaluate :: proc(
	expression: mln_style_expression,
	inputs: ^mln_style_expression_inputs,
	out_json: ^u8,
	json_capacity: uint,
	out_json_length: ^uint,
) -> Error {
	Captures :: struct {
		expression: ^mln_style.Expr, // Borrowed: valid until `run` returns.
		inputs:     ^Inputs, // Borrowed: valid until `run` returns.
		allocator:  runtime.Allocator,
	}
	Evaluated :: struct {
		json: string, // Owned.
		err:  Error,
	}
	require_non_null(out_json_length, "out_json_length") or_return
	if out_json == nil && json_capacity != 0 {
		return error_invalid_argument("out_json must not be null when json_capacity is nonzero")
	}
	object := handle_table_get(&parsed_expressions, u64(expression)) or_return
	defer support.arc_release(object)
	inputs_ := read_inputs(inputs) or_return
	defer inputs_destroy(&inputs_)
	captures := Captures{&object.expr, &inputs_, context.allocator}
	evaluated := run(support.task_make(captures, proc(captures: ^Captures, out: ^Evaluated) {
			out.json, out.err = evaluate(captures.expression, captures.inputs, captures.allocator)
		})) or_return
	if evaluated.err != nil {
		return evaluated.err
	}
	defer delete(evaluated.json)
	return write_text(evaluated.json, out_json, json_capacity, out_json_length, "out_json", "out_json_length")
}
