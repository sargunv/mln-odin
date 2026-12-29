package mln_tools_expression_test

import "base:runtime"
import "core:fmt"
import "core:strings"

import mln_style "mln:style"
import "mln:support"
import geo_types "mln:third_party/geo_types"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"
import common "mln:tools/common"

// An empty object that owns its keys and values. Returns memory from
// `allocator`; free it with `mln_style.sorted_map_destroy`.
@(private, require_results)
value_object_make :: proc(allocator: runtime.Allocator) -> mln_style.Value_Object {
	return mln_style.sorted_map_make(
		string,
		mln_style.Feature_Value,
		string_destroy,
		proc(value: ^mln_style.Feature_Value) {mln_style.feature_value_destroy(value)},
		allocator = allocator,
	)
}

// Sets `object[key]`, freeing a value it replaces. Takes ownership of `value`,
// which came from the object's allocator.
@(private)
value_object_set :: proc(object: ^mln_style.Value_Object, key: string, value: mln_style.Feature_Value) {
	old, replaced := mln_style.sorted_map_insert(object, strings.clone(key, object.allocator), value)
	if replaced {
		mln_style.feature_value_destroy(&old, object.allocator)
	}
}

// The value, borrowed; nil when there is none.
@(private, require_results)
maybe_value_as_ref :: proc(value: ^Maybe(mln_style.Feature_Value)) -> ^mln_style.Feature_Value {
	inner, _ := &value.?
	return inner
}

// Frees what `slot` holds, which came from `allocator`, and takes ownership of
// `value`.
@(private)
maybe_value_set :: proc(
	slot: ^Maybe(mln_style.Feature_Value),
	value: Maybe(mln_style.Feature_Value),
	allocator: runtime.Allocator,
) {
	mln_style.feature_value_destroy(maybe_value_as_ref(slot), allocator)
	slot^ = value
}

@(private = "file")
string_destroy :: proc(s: ^string) {
	delete(s^)
}

@(private = "file")
properties_destroy :: proc(properties: ^mln_style.Property_Map) {
	mln_style.sorted_map_destroy(properties)
}

// What an expression is evaluated with, one entry of a test's `inputs`. Free
// it with `input_destroy`.
@(private)
Input :: struct {
	zoom:                 Maybe(f64),
	pitch:                Maybe(f64),
	bearing:              Maybe(f64),
	distance_from_camera: Maybe(f64),
	heatmap_density:      Maybe(f64),
	elevation:            Maybe(f32),
	feature_state:        Maybe(mln_style.Value_Object), // Owned.
	canonical:            Maybe(mln_style.Canonical_Tile_ID),
	available_images:     mln_style.Sorted_Set(string), // Owned, with its strings.
	feature:              mln_style.Feature(f64, mln_style.Property_Map), // Owned.
	allocator:            runtime.Allocator, // Of what the fields above own.
}

@(private)
input_destroy :: proc(self: ^Input) {
	if feature_state, ok := &self.feature_state.?; ok {
		mln_style.sorted_map_destroy(feature_state)
	}
	mln_style.sorted_set_destroy(&self.available_images)
	mln_style.feature_destroy(&self.feature, self.allocator)
	self^ = {}
}

// What parsing an expression gives, or what a test expects of it. Free it with
// `compiled_destroy`.
@(private)
Compiled :: struct {
	success:             bool,
	is_feature_constant: bool,
	is_zoom_constant:    bool,
	serialized_type:     string, // Owned.
	errors:              [dynamic]mln_style.Feature_Value, // Owned, with its values.
	allocator:           runtime.Allocator, // Of `serialized_type`, `errors` and its values.
}

// Every field but `allocator` is equal.
@(private, require_results)
compiled_equal :: proc(a, b: ^Compiled) -> bool {
	if a.success != b.success ||
	   a.is_feature_constant != b.is_feature_constant ||
	   a.is_zoom_constant != b.is_zoom_constant ||
	   a.serialized_type != b.serialized_type ||
	   len(a.errors) != len(b.errors) {
		return false
	}
	for &error, i in a.errors {
		mln_style.feature_value_equal(&error, &b.errors[i]) or_return
	}
	return true
}

@(private)
compiled_destroy :: proc(self: ^Compiled) {
	delete(self.serialized_type, self.allocator)
	support.destroy_list(&self.errors, mln_style.feature_value_destroy, self.allocator)
	self^ = {}
}

// What a test's expression parses, evaluates and serializes to, or what the
// test expects of that. Free it with `test_result_destroy`.
@(private)
Test_Result :: struct {
	compiled:   Compiled, // Owned.
	expression: Maybe(mln_style.Feature_Value), // Owned.
	outputs:    Maybe(mln_style.Feature_Value), // Owned.
	serialized: Maybe(mln_style.Feature_Value), // Owned.
	allocator:  runtime.Allocator, // Of the values above.
}

// An empty result whose values come from `allocator`.
@(private = "file", require_results)
test_result_default :: proc(allocator: runtime.Allocator) -> Test_Result {
	return Test_Result {
		compiled = {errors = make([dynamic]mln_style.Feature_Value, allocator), allocator = allocator},
		allocator = allocator,
	}
}

@(private)
test_result_destroy :: proc(self: ^Test_Result) {
	compiled_destroy(&self.compiled)
	maybe_value_set(&self.expression, nil, self.allocator)
	maybe_value_set(&self.outputs, nil, self.allocator)
	maybe_value_set(&self.serialized, nil, self.allocator)
	self^ = {}
}

// The style property a test's expression is of, from its `propertySpec`. Free
// it with `property_spec_destroy`.
@(private)
Property_Spec :: struct {
	ty:             string, // Owned.
	value:          string, // Owned.
	length:         int,
	is_data_driven: bool,
	interpolated:   bool,
	expression:     Maybe(mln_style.Feature_Value), // Owned.
	allocator:      runtime.Allocator, // Of the strings and `expression`.
}

@(private)
property_spec_destroy :: proc(self: ^Property_Spec) {
	delete(self.ty, self.allocator)
	delete(self.value, self.allocator)
	maybe_value_set(&self.expression, nil, self.allocator)
	self^ = {}
}

// A parsed test, and what running it gives. Free it with `test_data_destroy`.
@(private)
Test_Data :: struct {
	inputs:       [dynamic]Input, // Owned, with its items.
	// The test's `globalState`, which every input evaluates with.
	global_state: mln_style.Value_Object, // Owned.
	expected:     Test_Result, // Owned.
	result:       Test_Result, // Owned.
	recompiled:   Test_Result, // Owned.
	spec:         Maybe(Property_Spec), // Owned.
	document:     serde_json.Value, // Owned.
	allocator:    runtime.Allocator, // Of all of the above.
}

@(private)
test_data_destroy :: proc(self: ^Test_Data) {
	support.destroy_list(&self.inputs, input_destroy)
	mln_style.sorted_map_destroy(&self.global_state)
	test_result_destroy(&self.expected)
	test_result_destroy(&self.result)
	test_result_destroy(&self.recompiled)
	if spec, ok := &self.spec.?; ok {
		property_spec_destroy(spec)
	}
	serde_json.value_destroy(&self.document, self.allocator)
	self^ = {}
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
// The error text lives in temp memory.
@(private = "file", require_results)
read_json :: proc(path: string, allocator := context.allocator) -> (value: serde_json.Value, err: Maybe(string)) {
	text, read_err := common.read_text(path, context.temp_allocator)
	if read_err != nil {
		return nil, fmt.tprintf("Unable to open file %s", path)
	}
	json_err: serde_json.Error
	value, json_err = serde_json.from_str(text, allocator)
	if json_err != nil {
		return nil, serde_json.error_text(json_err)
	}
	return value, nil
}

// Returns memory from `allocator`; free it with
// `mln_style.feature_value_destroy`.
@(private, require_results)
json_to_value :: proc(
	jsvalue: serde_json.Value,
	allocator := context.allocator,
) -> (
	value: mln_style.Feature_Value,
	ok: bool,
) {
	#partial switch v in jsvalue {
	case nil:
		return mln_style.Feature_Value_Null{}, true
	case serde_json.Array:
		array := make([dynamic]mln_style.Feature_Value, 0, len(v), allocator)
		for element in v {
			append(&array, json_to_value(element, allocator) or_continue)
		}
		return array, true
	case serde_json.Object:
		value_map := value_object_make(allocator)
		for member in v {
			member_value := json_to_value(member.value, allocator) or_continue
			entry := mln_style.sorted_map_entry(&value_map, strings.clone(member.key, allocator))
			mln_style.entry_or_insert(entry, member_value)
		}
		return mln_style.feature_value_from_object(value_map, allocator), true
	}
	scalar := jsvalue
	convertible := mln_style.convertible_from_t(&scalar)
	return mln_style.convertible_to_value(&convertible, allocator)
}

// Fails on a name that is no type's; with assertions disabled, that is `null`'s
// type. The error text lives in temp memory. The type owns no memory.
@(private = "file", require_results)
string_to_type :: proc(t: string) -> (ty: mln_style.Type, err: Maybe(string)) {
	switch t {
	case "null":
		return mln_style.Type_Null{}, nil
	case "string", "number-format":
		return mln_style.Type_String{}, nil
	case "number":
		return mln_style.Type_Number{}, nil
	case "boolean", "filter":
		// A layer filter is a boolean.
		return mln_style.Type_Boolean{}, nil
	case "object":
		return mln_style.Type_Object{}, nil
	case "color":
		return mln_style.Type_Color{}, nil
	case "value":
		return mln_style.Type_Value{}, nil
	case "formatted":
		return mln_style.Type_Formatted{}, nil
	case "resolvedImage":
		return mln_style.Type_Image{}, nil
	case "padding":
		return mln_style.Type_Padding{}, nil
	case "projectionDefinition":
		return mln_style.Type_Projection_Definition{}, nil
	case "variableAnchorOffsetCollection":
		return mln_style.Type_Variable_Anchor_Offset_Collection{}, nil
	case "colorArray":
		return mln_style.Type_Color_Array{}, nil
	case "numberArray":
		return mln_style.Type_Number_Array{}, nil
	}
	when ODIN_DISABLE_ASSERT {
		return mln_style.Type_Null{}, nil
	} else {
		return {}, fmt.tprintf("unknown type %s", t)
	}
}

// Not ok when the spec names no type; `err` is `string_to_type`'s. Returns
// memory from `allocator`; free it with `mln_style.type_destroy`.
@(private = "file", require_results)
to_expression_type :: proc(
	spec: ^Property_Spec,
	allocator := context.allocator,
) -> (
	ty: mln_style.Type,
	ok: bool,
	err: Maybe(string),
) {
	switch spec.ty {
	case "array":
		item_type: mln_style.Type = mln_style.Type_Value{}
		if spec.value != "" {
			item_type = string_to_type(spec.value) or_return
		}
		if spec.length != 0 {
			return mln_style.type_array_n(item_type, spec.length, allocator), true, nil
		}
		return mln_style.type_array(item_type, allocator), true, nil
	case "enum":
		return mln_style.Type_String{}, true, nil
	case "":
		return {}, false, nil
	}
	return string_to_type(spec.ty) or_return, true, nil
}

// A copy of the string `v` is, from `allocator`; free it with `delete`. Fails
// when `v` is no string.
@(private = "file", require_results)
as_str :: proc(v: serde_json.Value, allocator := context.allocator) -> (s: string, err: Maybe(string)) {
	text, ok := serde_json.value_as_str(v)
	if !ok {
		return "", "string"
	}
	return strings.clone(text, allocator), nil
}

// Fails when `v` is no boolean.
@(private = "file", require_results)
expect_bool :: proc(v: serde_json.Value) -> (b: bool, err: Maybe(string)) {
	ok: bool
	b, ok = serde_json.value_as_bool(v)
	return b, nil if ok else "bool"
}

// Fails when `v` is no number.
@(private = "file", require_results)
expect_f64 :: proc(v: serde_json.Value) -> (f: f64, err: Maybe(string)) {
	ok: bool
	f, ok = serde_json.value_as_f64(v)
	return f, nil if ok else "number"
}

// The number `context_[key]`, nil when there is none. Fails when it is no
// number.
@(private = "file", require_results)
optional_f64 :: proc(context_: serde_json.Value, key: string) -> (number: Maybe(f64), err: Maybe(string)) {
	if v, ok := serde_json.value_get(context_, key); ok {
		number = expect_f64(v) or_return
	}
	return number, nil
}

// Fills `data.expected.compiled`, from `data.allocator`. Fails on a member of
// another type.
@(private = "file", require_results)
parse_compiled :: proc(compiled: serde_json.Value, data: ^Test_Data) -> (err: Maybe(string)) {
	expected := &data.expected.compiled
	result := as_str(serde_json.value_index(compiled, "result"), context.temp_allocator) or_return
	expected.success = result == "success"

	if v, ok := serde_json.value_get(compiled, "isFeatureConstant"); ok {
		expected.is_feature_constant = expect_bool(v) or_return
	}

	if v, ok := serde_json.value_get(compiled, "isZoomConstant"); ok {
		expected.is_zoom_constant = expect_bool(v) or_return
	}

	if v, ok := serde_json.value_get(compiled, "type"); ok {
		expected.serialized_type = as_str(v, expected.allocator) or_return
	}

	if errors_value, has_errors := serde_json.value_get(compiled, "errors"); has_errors {
		errors, ok := errors_value.(serde_json.Array)
		if !ok {
			return "errors array"
		}
		for error_value in errors {
			key := as_str(serde_json.value_index(error_value, "key"), context.temp_allocator) or_return
			error := as_str(serde_json.value_index(error_value, "error"), context.temp_allocator) or_return
			error_map := value_object_make(expected.allocator)
			value_object_set(&error_map, "key", mln_style.feature_value_from_string(key, expected.allocator))
			value_object_set(&error_map, "error", mln_style.feature_value_from_string(error, expected.allocator))
			append(&expected.errors, mln_style.feature_value_from_object(error_map, expected.allocator))
		}
	}
	return nil
}

// Fills `data.expected`, from `data.allocator`. Fails where `parse_compiled`
// does.
@(private = "file", require_results)
parse_expected :: proc(expected: serde_json.Value, data: ^Test_Data) -> (err: Maybe(string)) {
	allocator := data.expected.allocator
	parse_compiled(serde_json.value_index(expected, "compiled"), data) or_return

	if outputs, has_outputs := serde_json.value_get(expected, "outputs"); has_outputs {
		if value, ok := json_to_value(outputs, allocator); ok {
			maybe_value_set(&data.expected.outputs, without_property_context(value, allocator), allocator)
		}
	}

	if serialized, has_serialized := serde_json.value_get(expected, "serialized"); has_serialized {
		if value, ok := json_to_value(serialized, allocator); ok {
			maybe_value_set(&data.expected.serialized, value, allocator)
		}
	}
	return nil
}

// `outputs` with each evaluation error as an expression of its own reports it:
// only the enclosing property knows its path, such as
// `layers[0].paint.some-property[1]: `, and which color it falls back to.
//
// Takes ownership of `outputs`, whose memory came from `allocator`, and returns
// it changed.
@(private = "file", require_results)
without_property_context :: proc(
	outputs: mln_style.Feature_Value,
	allocator: runtime.Allocator,
) -> mln_style.Feature_Value {
	outputs := outputs
	array, ok := &outputs.([dynamic]mln_style.Feature_Value)
	if !ok {
		return outputs
	}
	for &output in array {
		object := (output.(^mln_style.Value_Object)) or_continue
		member := mln_style.sorted_map_get(object, "error") or_continue
		error := member.(string) or_continue
		if !strings.has_prefix(error, "layers[0].") {
			continue
		}
		if separator := strings.index(error, ": "); separator >= 0 {
			message := strings.trim_suffix(error[separator + len(": "):], " Falling back to rgba(0,0,0,0).")
			member^ = strings.clone(message, allocator)
			delete(error, allocator)
		}
	}
	return outputs
}

// Sets `data.spec`, from `data.allocator`. Fails on a member of another type.
@(private = "file", require_results)
parse_property_spec :: proc(property_spec: serde_json.Value, data: ^Test_Data) -> (err: Maybe(string)) {
	allocator := data.allocator
	spec := Property_Spec {
		allocator = allocator,
	}
	defer if err != nil {
		property_spec_destroy(&spec)
	}

	if v, ok := serde_json.value_get(property_spec, "type"); ok {
		spec.ty = as_str(v, allocator) or_return
	}

	if v, ok := serde_json.value_get(property_spec, "value"); ok {
		spec.value = as_str(v, allocator) or_return
	}

	if v, ok := serde_json.value_get(property_spec, "length"); ok {
		length := expect_f64(v) or_return
		// A negative length is 0.
		spec.length = max(support.saturating_cast(int, length), 0)
	}

	_, spec.is_data_driven = serde_json.value_get(property_spec, "property-type")

	if v, has_expression := serde_json.value_get(property_spec, "expression"); has_expression {
		spec.interpolated, _ = serde_json.value_as_bool(serde_json.value_index(v, "interpolated"))
		if value, ok := json_to_value(v, allocator); ok {
			spec.expression = value
		}
	}

	data.spec = spec
	return nil
}

// Returns memory from `allocator`; free it with
// `mln_style.identifier_destroy`.
@(private = "file", require_results)
convert_identifier :: proc(json_: serde_json.Value, allocator := context.allocator) -> mln_style.Identifier {
	#partial switch n in json_ {
	case u64, i64, f64:
		if u, ok := serde_json.value_as_u64(json_); ok {
			return u
		}
		if i, ok := serde_json.value_as_i64(json_); ok {
			return i
		}
		d, _ := serde_json.value_as_f64(json_)
		return d
	case string:
		return strings.clone(n, allocator)
	}
	return mln_style.Identifier_Null{}
}

// One entry of a test's `inputs`. The input is from `allocator`, also what was
// parsed of it before an error: free it with `input_destroy`.
@(private = "file", require_results)
parse_input :: proc(
	input_value: serde_json.Value,
	allocator: runtime.Allocator,
) -> (
	parsed: Input,
	err: Maybe(string),
) {
	parsed.allocator = allocator
	input, input_ok := input_value.(serde_json.Array)
	if !input_ok {
		return parsed, "input pair"
	}

	if len(input) < 1 {
		return parsed, "index out of bounds: the len is 0 but the index is 0"
	}
	evaluation_context := input[0]
	parsed.zoom = optional_f64(evaluation_context, "zoom") or_return
	parsed.pitch = optional_f64(evaluation_context, "pitch") or_return
	parsed.bearing = optional_f64(evaluation_context, "bearing") or_return
	parsed.distance_from_camera = optional_f64(evaluation_context, "distanceFromCamera") or_return

	parsed.heatmap_density = optional_f64(evaluation_context, "heatmapDensity") or_return
	if elevation, ok := (optional_f64(evaluation_context, "elevation") or_return).?; ok {
		parsed.elevation = f32(elevation)
	}

	if canonical, has_canonical := serde_json.value_get(evaluation_context, "canonicalID"); has_canonical {
		get :: proc(id: serde_json.Value, k: string) -> (number: u32, err: Maybe(string)) {
			value, ok := serde_json.value_as_u64(serde_json.value_index(id, k))
			return u32(value), nil if ok else "uint"
		}
		z := get(canonical, "z") or_return
		x := get(canonical, "x") or_return
		y := get(canonical, "y") or_return
		canonical_, canonical_err := mln_style.canonical_tile_id_make_checked(u8(z), x, y)
		if canonical_err != nil {
			b := strings.builder_make(context.temp_allocator)
			mln_style.error_format(&b, canonical_err)
			return parsed, strings.to_string(b)
		}
		parsed.canonical = canonical_
	}

	parsed.available_images = mln_style.sorted_set_make(string, string_destroy, allocator = allocator)
	if images_value, has_images := serde_json.value_get(evaluation_context, "availableImages"); has_images {
		images, ok := images_value.(serde_json.Array)
		if !ok {
			return parsed, "array"
		}
		for image in images {
			mln_style.sorted_set_insert(&parsed.available_images, as_str(image, allocator) or_return)
		}
	}

	parsed.feature = mln_style.feature_make(
		geo_types.Geometry(f64)(geo_types.point_make(f64(0.0), 0.0)),
		nil,
		properties_destroy,
		allocator,
	)
	feature := &parsed.feature
	if len(input) < 2 {
		return parsed, "index out of bounds: the len is 1 but the index is 1"
	}
	feature_object := input[1]
	if properties, ok := json_to_object(serde_json.value_index(feature_object, "properties"), allocator); ok {
		mln_style.sorted_map_destroy(&feature.properties)
		feature.properties = properties
	}

	if geometry, ok := serde_json.value_get(feature_object, "geometry"); ok {
		if geometry == nil {
			feature.geometry = nil
		} else {
			geometry_, geometry_err := parse_geometry(geometry, allocator)
			if geometry_err != nil {
				b := strings.builder_make(context.temp_allocator)
				geojson.error_format(&b, geometry_err)
				return parsed, strings.to_string(b)
			}
			feature.geometry = geometry_
		}
	}

	if id, ok := serde_json.value_get(feature_object, "id"); ok {
		feature.id = convert_identifier(id, allocator)
	}

	if state, ok := json_to_object(serde_json.value_index(feature_object, "featureState"), allocator); ok {
		parsed.feature_state = state
	}
	return parsed, nil
}

// `json_` as a feature's geometry. Returns memory from `allocator`; free it
// with `geo_types.geometry_destroy`. The error lives in temp memory.
@(private = "file", require_results)
parse_geometry :: proc(
	json_: serde_json.Value,
	allocator: runtime.Allocator,
) -> (
	geometry: geo_types.Geometry(f64),
	err: geojson.Error,
) {
	parsed, json_err := geojson.geometry_from_json(json_, allocator)
	geojson.error_from_serde_json_error(json_err) or_return
	return mln_style.geometry(parsed, allocator)
}

// `json_to_value` of `json_` when that is an object. Returns memory from
// `allocator`; free it with `mln_style.sorted_map_destroy`.
@(private = "file", require_results)
json_to_object :: proc(
	json_: serde_json.Value,
	allocator: runtime.Allocator,
) -> (
	object: mln_style.Value_Object,
	ok: bool,
) {
	if !serde_json.value_is_object(json_) {
		return
	}
	value := json_to_value(json_, allocator) or_return
	return mln_style.feature_value_into_object(value, allocator)
}

// Fills `data.inputs`, from `data.allocator`. Fails on a geometry that doesn't
// parse and on a member of another type; the error text lives in temp memory.
@(private = "file", require_results)
parse_inputs :: proc(inputs_value: serde_json.Value, data: ^Test_Data) -> (err: Maybe(string)) {
	inputs, ok := inputs_value.(serde_json.Array)
	if !ok {
		return "inputs array"
	}
	for input in inputs {
		parsed, input_err := parse_input(input, data.allocator)
		if input_err != nil {
			input_destroy(&parsed)
			return input_err
		}
		append(&data.inputs, parsed)
	}
	return nil
}

// The test of the `test.json` at `path`: its expression, inputs and
// expectations. Returns memory from `allocator`; free it with
// `test_data_destroy`. The error text lives in temp memory.
@(private, require_results)
parse_test_data :: proc(path: string, allocator := context.allocator) -> (data: Test_Data, err: Maybe(string)) {
	document, read_err := read_json(path, allocator)
	if message, failed := read_err.?; failed {
		return {}, fmt.tprintf("Cannot parse test '%s': %s", path, message)
	}
	global_state, has_global_state := json_to_object(serde_json.value_index(document, "globalState"), allocator)
	if !has_global_state {
		global_state = value_object_make(allocator)
	}
	parsed := Test_Data {
		inputs       = make([dynamic]Input, allocator),
		global_state = global_state,
		expected     = test_result_default(allocator),
		result       = test_result_default(allocator),
		recompiled   = test_result_default(allocator),
		document     = document,
		allocator    = allocator,
	}
	defer if err != nil {
		test_data_destroy(&parsed)
	}

	_, has_expression := serde_json.value_get(document, "expression")
	expected, has_expected := serde_json.value_get(document, "expected")
	if !has_expression || !has_expected {
		return {}, fmt.tprintf("Test fixture '%s' does not contain required data.", path)
	}

	if spec, ok := serde_json.value_get(document, "propertySpec"); ok {
		parse_property_spec(spec, &parsed) or_return
	}
	parse_expected(expected, &parsed) or_return
	if inputs, ok := serde_json.value_get(document, "inputs"); ok {
		if message, failed := parse_inputs(inputs, &parsed).?; failed {
			return {}, fmt.tprintf("Cannot load test data from '%s': %s", path, message)
		}
	}
	return parsed, nil
}

// Pretty-printed JSON, for diff output only. Returns memory from `allocator`;
// free it with `delete`.
@(private, require_results)
to_json :: proc(value: ^mln_style.Feature_Value, allocator := context.allocator) -> string {
	return serde_json.to_string_pretty(to_display_json(value, context.temp_allocator), allocator)
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
to_display_json :: proc(value: ^mln_style.Feature_Value, allocator := context.allocator) -> serde_json.Value {
	switch &v in value {
	case mln_style.Feature_Value_Null:
		return nil
	case bool:
		return v
	case u64:
		return v
	case i64:
		return serde_json.value_from_i64(v)
	case f64:
		if number := serde_json.value_from_f64(v); number != nil {
			return number
		}
		b := strings.builder_make(allocator)
		support.write_rust_display_f64(&b, v)
		return strings.to_string(b)
	case string:
		return strings.clone(v, allocator)
	case [dynamic]mln_style.Feature_Value:
		array := make(serde_json.Array, 0, len(v), allocator)
		for &element in v {
			append(&array, to_display_json(&element, allocator))
		}
		return array
	case ^mln_style.Value_Object:
		object := make(serde_json.Object, 0, mln_style.sorted_map_len(v), allocator)
		it := mln_style.sorted_map_iter(v)
		for key, member in mln_style.sorted_map_iter_next(&it) {
			append(
				&object,
				serde_json.Member{key = strings.clone(key, allocator), value = to_display_json(member, allocator)},
			)
		}
		return object
	}
	return nil
}

// The JSON document the round trip re-parses: the serialized expression as a
// style's JSON text writes it (ECMAScript's `JSON.stringify`, so NaN and the
// infinities become null), read back.
//
// Fails when that isn't valid JSON; the error text lives in temp memory.
// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private, require_results)
to_document :: proc(
	value: ^mln_style.Feature_Value,
	allocator := context.allocator,
) -> (
	document: serde_json.Value,
	err: Maybe(string),
) {
	expression_value := mln_style.from_feature_value(value, context.temp_allocator)
	text := mln_style.stringify(&expression_value, context.temp_allocator)
	json_err: serde_json.Error
	document, json_err = serde_json.from_str(text, allocator)
	if json_err != nil {
		return nil, fmt.tprintf("stringify writes valid JSON: %s", serde_json.error_text(json_err))
	}
	return document, nil
}

// Returns memory from `allocator`; free it with
// `mln_style.feature_value_destroy`.
@(private, require_results)
compiled_to_value :: proc(compiled: ^Compiled, allocator := context.allocator) -> mln_style.Feature_Value {
	compiled_object := value_object_make(allocator)
	result := "success" if compiled.success else "error"
	value_object_set(&compiled_object, "result", mln_style.feature_value_from_string(result, allocator))
	if compiled.success {
		value_object_set(&compiled_object, "isFeatureConstant", compiled.is_feature_constant)
		value_object_set(&compiled_object, "isZoomConstant", compiled.is_zoom_constant)
		ty := mln_style.feature_value_from_string(compiled.serialized_type, allocator)
		value_object_set(&compiled_object, "type", ty)
	} else {
		errors := make([dynamic]mln_style.Feature_Value, 0, len(compiled.errors), allocator)
		for &error in compiled.errors {
			append(&errors, mln_style.feature_value_clone(&error, allocator))
		}
		value_object_set(&compiled_object, "errors", errors)
	}
	return mln_style.feature_value_from_object(compiled_object, allocator)
}

// A color as the fixtures hold it: `color`'s premultiplied channels by name.
@(private = "file", require_results)
color_to_object :: proc(color: mln_style.Color, allocator: runtime.Allocator) -> mln_style.Feature_Value {
	channels := mln_style.color_to_premultiplied(color)
	object := value_object_make(allocator)
	for name, i in ([4]string{"r", "g", "b", "a"}) {
		value_object_set(&object, name, f64(channels[i]))
	}
	return mln_style.feature_value_from_object(object, allocator)
}

// `{"values": values}`. Takes ownership of `values`, which came from
// `allocator`.
@(private = "file", require_results)
values_object :: proc(values: mln_style.Feature_Value, allocator: runtime.Allocator) -> mln_style.Feature_Value {
	object := value_object_make(allocator)
	value_object_set(&object, "values", values)
	return mln_style.feature_value_from_object(object, allocator)
}

// A formatted value as the tests expect it, with colors as their premultiplied
// channels. Returns memory from `allocator`; free it with
// `mln_style.feature_value_destroy`.
@(private = "file", require_results)
formatted_to_value :: proc(
	formatted: ^mln_style.Formatted,
	allocator := context.allocator,
) -> mln_style.Feature_Value {
	sections := make([dynamic]mln_style.Feature_Value, 0, len(formatted.sections), allocator)
	for &section in formatted.sections {
		object := value_object_make(allocator)
		value_object_set(&object, "text", mln_style.feature_value_from_string(section.text, allocator))
		scale: mln_style.Feature_Value = mln_style.Feature_Value_Null{}
		if font_scale, ok := section.font_scale.?; ok {
			scale = font_scale
		}
		value_object_set(&object, "scale", scale)
		font_stack: mln_style.Feature_Value = mln_style.Feature_Value_Null{}
		if fonts, ok := section.font_stack.?; ok {
			font_stack = strings.join(fonts[:], ",", allocator)
		}
		value_object_set(&object, "fontStack", font_stack)
		color: mln_style.Feature_Value = mln_style.Feature_Value_Null{}
		if text_color, ok := section.text_color.?; ok {
			color = color_to_object(text_color, allocator)
		}
		value_object_set(&object, "textColor", color)
		image: mln_style.Feature_Value = mln_style.Feature_Value_Null{}
		if section_image, ok := &section.image.?; ok {
			image = mln_style.expression_image_to_value(section_image, allocator)
		}
		value_object_set(&object, "image", image)
		vertical_align: mln_style.Feature_Value = mln_style.Feature_Value_Null{}
		if align, ok := section.vertical_align.?; ok {
			vertical_align = mln_style.feature_value_from_string(mln_style.style_enum_name(align), allocator)
		}
		value_object_set(&object, "verticalAlign", vertical_align)
		append(&sections, mln_style.feature_value_from_object(object, allocator))
	}
	result := value_object_make(allocator)
	value_object_set(&result, "sections", sections)
	return mln_style.feature_value_from_object(result, allocator)
}

// Serializes an expression value to the JS format the tests expect; colors
// and formatted values have their own forms. Returns memory from `allocator`;
// free it with `mln_style.feature_value_destroy`.
@(private, require_results)
expression_value_to_value :: proc(
	expr_value: ^mln_style.Expression_Value,
	allocator := context.allocator,
) -> mln_style.Feature_Value {
	#partial switch &v in expr_value {
	case mln_style.Color:
		channels := mln_style.color_to_premultiplied(v)
		array := make([dynamic]mln_style.Feature_Value, 0, len(channels), allocator)
		for channel in channels {
			append(&array, f64(channel))
		}
		return array
	case mln_style.Formatted:
		return formatted_to_value(&v, allocator)
	// An object, as the fixtures hold it; a single projection is its name.
	case mln_style.Projection_Definition:
		serialized := mln_style.projection_definition_serialize(&v, allocator)
		parts, ok := serialized.([dynamic]mln_style.Feature_Value)
		if !ok || len(parts) != 3 {
			return serialized
		}
		object := value_object_make(allocator)
		for key, i in ([3]string{"from", "to", "transition"}) {
			value_object_set(&object, key, parts[i])
		}
		delete(parts)
		return mln_style.feature_value_from_object(object, allocator)
	case mln_style.Variable_Anchor_Offset_Collection:
		return values_object(mln_style.variable_anchor_offset_collection_serialize(&v, allocator), allocator)
	case mln_style.Number_Array:
		return values_object(mln_style.number_array_serialize(&v, allocator), allocator)
	case mln_style.Color_Array:
		values := make([dynamic]mln_style.Feature_Value, 0, len(v), allocator)
		for color in v {
			append(&values, color_to_object(color, allocator))
		}
		return values_object(values, allocator)
	case [dynamic]mln_style.Expression_Value:
		array := make([dynamic]mln_style.Feature_Value, 0, len(v), allocator)
		for &item in v {
			append(&array, mln_style.to_feature_value(&item, allocator))
		}
		return array
	case ^mln_style.Object_Type:
		object := value_object_make(allocator)
		it := mln_style.sorted_map_iter(v)
		for key, member in mln_style.sorted_map_iter_next(&it) {
			value_object_set(&object, key, mln_style.to_feature_value(member, allocator))
		}
		return mln_style.feature_value_from_object(object, allocator)
	}
	return mln_style.to_feature_value(expr_value, allocator)
}

// The errors of a parse that failed, as the tests expect them, appended to
// `result.compiled.errors` from its allocator.
@(private = "file")
collect_errors :: proc(ctx: ^mln_style.Parsing_Context, result: ^Test_Result) {
	allocator := result.compiled.allocator
	errors := mln_style.parsing_context_errors(ctx, context.temp_allocator)
	for parsing_error in errors {
		error_map := value_object_make(allocator)
		value_object_set(&error_map, "key", mln_style.feature_value_from_string(parsing_error.key, allocator))
		value_object_set(&error_map, "error", mln_style.feature_value_from_string(parsing_error.message, allocator))
		append(&result.compiled.errors, mln_style.feature_value_from_object(error_map, allocator))
	}
}

// `value` parsed as an expression of the property `spec` (nil: none), with what
// that gives in `result`, from `result.allocator`.
//
// Not ok when it doesn't parse. Fails on a spec whose type `string_to_type`
// doesn't know. The expression is a strong reference from
// `allocator`.
@(private, require_results)
parse_expression :: proc(
	value: ^serde_json.Value,
	spec: ^Property_Spec,
	result: ^Test_Result,
	allocator := context.allocator,
) -> (
	expr: ^mln_style.Shared_Expr,
	ok: bool,
	err: Maybe(string),
) {
	expected: mln_style.Type
	has_expected: bool
	if spec != nil {
		expected, has_expected = to_expression_type(spec, allocator) or_return
	}
	defer if has_expected {
		mln_style.type_destroy(&expected, allocator)
	}
	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	ctx: mln_style.Parsing_Context
	if has_expected {
		ctx = mln_style.parsing_context_with_expected(functions, mln_style.type_clone(&expected, allocator), allocator)
	} else {
		ctx = mln_style.parsing_context_make(functions, allocator)
	}
	defer mln_style.parsing_context_destroy(&ctx)
	convertible := mln_style.convertible_from_t(value)
	if spec != nil && spec.ty == "filter" {
		// A layer filter: an expression that may use zoom outside a curve.
		expr, ok = mln_style.parsing_context_parse_expression(&ctx, &convertible, nil)
		collect_errors(&ctx, result)
	} else if serde_json.value_is_object(value^) && has_expected {
		error: mln_style.Convertible_Error
		defer mln_style.convertible_error_destroy(&error)
		interpolated := spec != nil && spec.interpolated
		expr, ok = mln_style.parse_function(&convertible, &expected, interpolated, false, functions, &error, allocator)
		// TODO: should the error message be checked for function conversion?
	} else {
		expr, ok = mln_style.parsing_context_parse_layer_property_expression(&ctx, &convertible)
		collect_errors(&ctx, result)
	}

	if document, converted := json_to_value(value^, result.allocator); converted {
		maybe_value_set(&result.expression, document, result.allocator)
	} else {
		maybe_value_set(&result.expression, nil, result.allocator)
	}
	compiled := &result.compiled
	compiled.success = ok
	if ok {
		compiled.is_feature_constant = !mln_style.expr_has(&expr.expr, .Feature)
		compiled.is_zoom_constant = !mln_style.expr_has(&expr.expr, .Zoom)
		delete(compiled.serialized_type, compiled.allocator)
		ty := mln_style.expr_ty(&expr.expr, context.temp_allocator)
		compiled.serialized_type = mln_style.type_to_string(&ty, compiled.allocator)
		maybe_value_set(&result.serialized, mln_style.expr_serialize(&expr.expr, result.allocator), result.allocator)
	}
	return expr, ok, nil
}
