#+test
#+private file
package mln_style

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

@(test)
conversion__source__tests__video_urls_must_be_a_nonempty_list_of_strings :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Takes ownership of `urls`.
	rejects :: proc(urls: serde_json.Value) -> bool {
		source := serde_json.json_object(
			{"urls", urls},
			{
				"coordinates",
				serde_json.json_array(
					serde_json.json_array(u64(0), u64(1)),
					serde_json.json_array(u64(1), u64(1)),
					serde_json.json_array(u64(1), u64(0)),
					serde_json.json_array(u64(0), u64(0)),
				),
			},
		)
		defer serde_json.value_destroy(&source)
		convertible := convertible_from_t(&source)
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		converted, ok := convert_video_source(&convertible, &error)
		if ok {
			source_data_destroy(&converted)
		}
		return !ok
	}
	testing.expect(t, rejects("clip.webm"))
	testing.expect(t, rejects(serde_json.json_array()))
	testing.expect(t, rejects(serde_json.json_array("clip.webm", u64(42))))
}

// Whether `value` is the golden's `result`: `{"value": <its style JSON>}`, or
// `{"error": <the converter's message>}` when `ok` is false.
expect_result :: proc(
	t: ^testing.T,
	result: serde_json.Value,
	ok: bool,
	json_: serde_json.Value,
	error: ^Convertible_Error,
	what, name: string,
) {
	if message, failed := serde_json.value_index(result, "error").(string); failed {
		testing.expectf(t, !ok && error.message == message, "%s: %s: %q, want %q", name, what, error.message, message)
		return
	}
	text := serde_json.to_string(json_, context.temp_allocator)
	expected := serde_json.to_string(serde_json.value_index(result, "value"), context.temp_allocator)
	testing.expectf(t, ok && text == expected, "%s: %s: %s (%q), want %s", name, what, text, error.message, expected)
}

// Checks what the row's value converts to as a `T`, as its `make_value` writes
// it.
expect_converted :: proc(t: ^testing.T, row: serde_json.Value, $T: typeid, what: string) {
	source := serde_json.value_index(row, "value")
	result := serde_json.value_index(serde_json.value_index(row, "converted"), what)
	convertible := convertible_from_t(&source)
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	value, ok := conversion_convert(T, &convertible, &error)
	json_: serde_json.Value
	when T == geojson.Geo_Json {
		defer if ok {
			geojson.geo_json_destroy(&value)
		}
		if ok {
			b := strings.builder_make(context.temp_allocator)
			s := serde_json.Serializer {
				b = &b,
			}
			geojson.geo_json_to_json(&s, &value)
			json_, _ = serde_json.from_str(strings.to_string(b), context.temp_allocator)
		}
	} else when T == Sprite {
		defer sprite_destroy(&value)
		if ok {
			json_ = serde_json.json_array(
				value.id,
				value.source.(string) or_else "",
				allocator = context.temp_allocator,
			)
		}
	} else {
		defer converted_value_destroy(&value, context.allocator)
		if ok {
			made := value_factory_make_value(&value, context.temp_allocator)
			json_ = value_to_json(&made, context.temp_allocator)
		}
	}
	name := serde_json.to_string(source, context.temp_allocator)
	expect_result(t, result, ok, json_, &error, what, name)
}

// What style JSON converts to as each type, and the sources it makes, against
// mln-rs's (see the golden's README).
@(test)
port__conversion__style_json_converts_as_in_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/style-conversion-02/conversions.jsonl")
	text, read_err := os.read_entire_file_from_path(path, context.allocator)
	defer delete(text)
	if !testing.expectf(t, read_err == nil, "%s: %v", path, read_err) {
		return
	}
	registry := style_registry_make(
		functions_with_builtins(),
		{},
		{
			style_source_entry(Vector_Source_Type),
			style_source_entry(Raster_Source_Type),
			style_source_entry(Raster_Dem_Source_Type),
			style_source_entry(Geo_Json_Source_Type),
			style_source_entry(Image_Source_Type),
			style_source_entry(Video_Source_Type),
		},
		{},
		{},
	)
	defer style_registry_destroy(&registry)
	rows := 0
	rest := string(text)
	for line in strings.split_lines_iterator(&rest) {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		row, json_err := serde_json.from_str(line, context.temp_allocator)
		if !testing.expect(t, json_err == nil, line) {
			return
		}
		rows += 1
		if source_json := serde_json.value_index(row, "source"); source_json != nil {
			convertible := convertible_from_t(&source_json)
			error: Convertible_Error
			defer convertible_error_destroy(&error)
			source, ok := convert_source(&convertible, &error, "source", &registry)
			serialized: serde_json.Value
			if ok {
				serialized = source_serialize(&source)
				source_destroy(&source)
			}
			defer serde_json.value_destroy(&serialized)
			name := serde_json.to_string(source_json, context.temp_allocator)
			expect_result(t, serde_json.value_index(row, "made"), ok, serialized, &error, "source", name)
			continue
		}
		expect_converted(t, row, bool, "bool")
		expect_converted(t, row, f32, "f32")
		expect_converted(t, row, f64, "f64")
		expect_converted(t, row, string, "string")
		expect_converted(t, row, Color, "color")
		expect_converted(t, row, Color_Array, "colorArray")
		expect_converted(t, row, Number_Array, "numberArray")
		expect_converted(t, row, Projection_Definition, "projectionDefinition")
		expect_converted(t, row, Padding, "padding")
		expect_converted(t, row, Variable_Anchor_Offset_Collection, "variableAnchorOffsetCollection")
		expect_converted(t, row, [2]f32, "[f32; 2]")
		expect_converted(t, row, [3]f32, "[f32; 3]")
		expect_converted(t, row, [2]f64, "[f64; 2]")
		expect_converted(t, row, [dynamic]f32, "Vec<f32>")
		expect_converted(t, row, [dynamic]string, "Vec<String>")
		expect_converted(t, row, [dynamic]Symbol_Anchor_Type, "Vec<SymbolAnchorType>")
		expect_converted(t, row, [dynamic]Text_Writing_Mode_Type, "Vec<TextWritingModeType>")
		expect_converted(t, row, Formatted, "formatted")
		expect_converted(t, row, Expression_Image, "image")
		expect_converted(t, row, Position, "position")
		expect_converted(t, row, Rotation, "rotation")
		expect_converted(t, row, Lat_Lng, "latLng")
		expect_converted(t, row, Sprite, "sprite")
		expect_converted(t, row, geojson.Geo_Json, "geoJson")
	}
	testing.expect_value(t, rows, 298)
}

// GeoJSON that doesn't convert doesn't fail the source, which keeps why.
@(test)
port__conversion__source__inline_geojson_keeps_its_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	json_ := parse_json(`{"type": "geojson", "data": {"type": "Point", "coordinates": [1]}}`)
	defer serde_json.value_destroy(&json_)
	convertible := convertible_from_t(&json_)
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	source, ok := convert_geojson_source(&convertible, functions, &error)
	defer source_data_destroy(&source)
	if !testing.expect(t, ok && error.message == "") {
		return
	}
	inline, is_inline := source.options.input.(^Inline_Geo_Json)
	testing.expect(t, is_inline && inline.err == "A position must contain two or more elements, but got `1`")
}

// A property without a value reads back as undefined.
@(test)
port__conversion__to_value__an_undefined_property_has_no_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	ramp: Color_Ramp_Property_Value
	property := make_color_ramp_style_property(&ramp)
	defer style_property_destroy(&property)
	testing.expect_value(t, property.kind, Kind.Undefined)
}
