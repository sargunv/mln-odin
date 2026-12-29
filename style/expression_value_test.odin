#+test
#+private file
package mln_style

import "core:fmt"
import "core:log"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

@(test)
expression__value__tests__safe_integers :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, expression_value_is_safe_integer_f64(9_007_199_254_740_991.0))
	testing.expect(t, !expression_value_is_safe_integer_f64(9_007_199_254_740_992.0))
	testing.expect(t, !expression_value_is_safe_integer_i64(min(i64)))
}

destroy_string :: proc(s: ^string) {
	delete(s^)
}

destroy_value :: proc(v: ^Expression_Value) {
	expression_value_destroy(v)
}

// `to-string` writes a number as ECMAScript's `String(n)`, and an array
// or object as its `JSON.stringify`, as the style spec says.
@(test)
expression__value__tests__to_string_formats_numbers_as_javascript :: proc(t: ^testing.T) {
	testkit.begin(t)
	n :: proc(v: f64) -> Expression_Value {
		return v
	}
	to_string :: proc(v: Expression_Value) -> string {
		v := v
		return value_to_string(&v, context.temp_allocator)
	}
	testing.expect_value(t, to_string(n(1.0)), "1")
	testing.expect_value(t, to_string(n(1e21)), "1e+21")
	testing.expect_value(t, to_string(n(math.nan_f64())), "NaN")
	array: Expression_Value = slice.clone_to_dynamic([]Expression_Value{n(1.0), n(0.5), n(1e10), n(math.inf_f64(1))})
	defer expression_value_destroy(&array)
	testing.expect_value(t, to_string(array), "[1,0.5,10000000000,null]")
	object := expression_value_from_object(
		sorted_map_from_slices(
			[]string{strings.clone("a\n")},
			[]Expression_Value{n(math.copy_sign(0.0, -1.0))}, // -0.0, which a constant would fold to 0.0
			destroy_string,
			destroy_value,
		),
	)
	defer expression_value_destroy(&object)
	testing.expect_value(t, to_string(object), `{"a\n":0}`)
}

// The values of testdata/expression-value-01/values.txt, in its order. Free
// them with `destroy_values`.
golden_values :: proc() -> []Expression_Value {
	string_value :: proc(s: string) -> Expression_Value {
		return strings.clone(s)
	}
	array :: proc(items: ..Expression_Value) -> Expression_Value {
		return slice.clone_to_dynamic(items)
	}
	color := color_rgba(1.0, 0.5, 0.0, 0.25)

	values := make([dynamic]Expression_Value)
	append(&values, Expression_Value_Null{})
	append(&values, true)
	append(&values, math.copy_sign(f64(0.0), -1.0)) // -0.0
	append(&values, 1e21)
	append(&values, 0.1)
	append(&values, transmute(f64)u64(0x7ff8_0000_0000_0000)) // The oracle's NaN.
	append(&values, string_value("é\"\n"))
	append(&values, color)
	append(&values, number_array_make(slice.clone_to_dynamic([]f32{0.1, 2.0})))
	append(&values, color_array_make(slice.clone_to_dynamic([]Color{color, color_rgba(0.0, 0.0, 0.0, 1.0)})))
	append(
		&values,
		Variable_Anchor_Offset_Collection {
			anchor_offsets = slice.clone_to_dynamic(
				[]Anchor_Offset_Pair{Anchor_Offset_Pair{anchor_type = .Top_Left, offset = {1.0, 0.5}}},
			),
		},
	)
	append(&values, Padding{top = 1.0, right = 2.5, bottom = 0.1, left = math.INF_F32})
	append(&values, projection_definition_between("mercator", "globe", 0.5))
	append(&values, projection_definition_make("EPSG:3413"))
	append(&values, array())
	append(&values, array(f64(1.0), f64(2.0)))
	append(&values, array(f64(1.0), string_value("x"), f64(2.0)))
	append(&values, array(array(f64(1.0)), array(f64(2.0))))
	append(&values, array(array(f64(1.0)), array()))
	object := object_type_make()
	sorted_map_insert(&object, strings.clone("b"), 1.0)
	sorted_map_insert(&object, strings.clone("a"), Expression_Value_Null{})
	append(&values, expression_value_from_object(object))

	font_stack := make([dynamic]string)
	append(&font_stack, strings.clone("Noto Sans"), strings.clone("Arial"))
	centered := Formatted_Section {
		text       = strings.clone("a\"b"),
		font_scale = 1.5,
		font_stack = font_stack,
		text_color = color,
	}
	centered.vertical_align = .Center
	top_image := Formatted_Section {
		image = expression_image_make("pin"),
	}
	top_image.vertical_align = .Top
	sections := make([dynamic]Formatted_Section)
	append(&sections, centered)
	append(&sections, Formatted_Section{image = expression_image_make("star")})
	append(&sections, top_image)
	append(
		&sections,
		Formatted_Section{text = strings.clone("plain"), font_scale = nil, font_stack = nil, text_color = nil},
	)
	append(&values, Formatted{sections = sections})
	append(&values, expression_image_make("star"))
	return values[:]
}

destroy_values :: proc(values: []Expression_Value) {
	support.destroy_all(values[:], expression_value_destroy)
	delete(values, context.allocator)
}

// A value's lines of values.txt (testdata/expression-value-01/README.md).
Golden :: struct {
	type_name:     string,
	type_hash:     string,
	stringified:   string,
	debug:         string,
	hash:          string,
	feature_json:  string,
	feature_debug: string,
}

// Reads values.txt into temp memory; the test fails when it doesn't have a
// record for each value.
goldens :: proc(t: ^testing.T, count: int, loc := #caller_location) -> []Golden {
	path := testkit.package_file("testdata/expression-value-01/values.txt")
	data, err := os.read_entire_file(path, context.temp_allocator)
	testing.expectf(t, err == nil, "%s: %v", path, err, loc = loc)
	lines := strings.split(string(data), "\n", context.temp_allocator)
	records := make([dynamic]Golden, context.temp_allocator)
	for i := 0; i + 7 < len(lines); i += 8 {
		l := lines[i:]
		append(&records, Golden{l[0], l[1], l[2], l[3], l[4], l[5], l[6]})
	}
	if len(records) != count {
		testing.fail_now(t, fmt.tprintf("%d records for %d values", len(records), count), loc)
	}
	return records[:]
}

debug :: proc(v: ^Expression_Value) -> string {
	b := strings.builder_make(context.temp_allocator)
	expression_value_debug_format(&b, v)
	return strings.to_string(b)
}

// The type, text and hash of a value of each kind are the oracle's, and a clone
// is equal to its original.
@(test)
port__expression__value__values_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := golden_values()
	defer destroy_values(values)
	records := goldens(t, len(values))
	for &value, i in values {
		golden := records[i]
		type := type_of_(&value)
		defer type_destroy(&type)
		testing.expect_value(t, type_to_string(&type, context.temp_allocator), golden.type_name)
		type_hasher := support.hasher_make()
		type_hash(&type, &type_hasher)
		testing.expect_value(t, fmt.tprintf("0x%016x", support.hasher_finish(&type_hasher)), golden.type_hash)
		type_copy := type_clone(&type)
		defer type_destroy(&type_copy)
		testing.expect(t, type_equal(&type, &type_copy))

		testing.expect_value(t, debug(&value), golden.debug)
		hasher := support.hasher_make()
		hash_value(&value, &hasher)
		testing.expect_value(t, fmt.tprintf("0x%016x", support.hasher_finish(&hasher)), golden.hash)

		// These stringify through their feature value.
		_, is_formatted := value.(Formatted)
		_, is_image := value.(Expression_Image)
		if !is_formatted && !is_image {
			testing.expect_value(t, stringify(&value, context.temp_allocator), golden.stringified)
		}

		copy_ := expression_value_clone(&value)
		defer expression_value_destroy(&copy_)
		n, is_number := value.(f64)
		is_nan := is_number && math.is_nan(n)
		for &other, j in values {
			testing.expectf(
				t,
				expression_value_equal(&copy_, &other) == (i == j && !is_nan),
				"%s and %s",
				golden.debug,
				records[j].debug,
			)
		}
	}
}

// The feature values that values convert to, and convert back from, are the
// oracle's.
@(test)
port__expression__value__feature_values_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := golden_values()
	defer destroy_values(values)
	records := goldens(t, len(values))
	for &value, i in values {
		golden := records[i]
		testing.expect_value(t, stringify(&value, context.temp_allocator), golden.stringified)
		feature_value := to_feature_value(&value)
		defer feature_value_destroy(&feature_value)
		json := value_to_json(&feature_value, context.temp_allocator)
		testing.expect_value(t, serde_json.to_string(json, context.temp_allocator), golden.feature_json)
		back := from_feature_value(&feature_value)
		defer expression_value_destroy(&back)
		testing.expect_value(t, debug(&back), golden.feature_debug)
	}
}

// A value of the wrong type, a NaN, an array of another length and a
// coordinate out of range don't convert, and what an array converted before
// the item that fails is freed.
@(test)
port__expression__value__converts_to_style_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	nan: Expression_Value = math.nan_f64()
	number: Expression_Value = 2.5
	text: Expression_Value = "text"
	{
		_, ok := from_expression_value(f64, &nan)
		testing.expect(t, !ok)
		_, ok = from_expression_value(f32, &nan)
		testing.expect(t, !ok)
		_, ok = from_expression_value(bool, &number)
		testing.expect(t, !ok)
		n, n_ok := from_expression_value(f32, &number)
		testing.expect(t, n_ok && n == 2.5)
		rotation, rotation_ok := from_expression_value(Rotation, &number)
		testing.expect(t, rotation_ok && rotation.angle == 2.5)
	}
	{
		mixed: Expression_Value = slice.clone_to_dynamic([]Expression_Value{text, text, number})
		defer delete(mixed.([dynamic]Expression_Value))
		_, ok := from_expression_value([dynamic]string, &mixed)
		testing.expect(t, !ok)
		_, ok = from_expression_value([3]string, &mixed)
		testing.expect(t, !ok)
	}
	{
		names: [2]string = {"a", "b"}
		value := array_to_expression_value(&names)
		defer expression_value_destroy(&value)
		_, short := from_expression_value([1]string, &value)
		testing.expect(t, !short)
		list, ok := from_expression_value([dynamic]string, &value)
		defer converted_value_destroy(&list)
		testing.expect(t, ok && slice.equal(list[:], names[:]))
		type := value_converter_expression_type([2]string)
		defer type_destroy(&type)
		testing.expect_value(t, type_to_string(&type, context.temp_allocator), "array<string, 2>")
	}
	{
		position := position_make({1.0, 2.0, 3.0})
		value := position_to_expression_value(&position)
		defer expression_value_destroy(&value)
		back, ok := from_expression_value(Position, &value)
		testing.expect(t, ok && back == position)
	}
	{
		lat_lng, err := lat_lng_make(60.2, 24.9)
		testing.expect(t, err == nil)
		value := lat_lng_to_expression_value(&lat_lng)
		defer expression_value_destroy(&value)
		testing.expect_value(t, stringify(&value, context.temp_allocator), "[24.9,60.2]")
		back, ok := from_expression_value(Lat_Lng, &value)
		testing.expect(t, ok && back == lat_lng)
		swapped := [2]f64{60.2, 124.9}
		out_of_range := array_to_expression_value(&swapped)
		defer expression_value_destroy(&out_of_range)
		_, ok = from_expression_value(Lat_Lng, &out_of_range)
		testing.expect(t, !ok)
	}
	{
		items := from_expression_values(f64, []Maybe(Expression_Value){number, nil, text})
		defer delete(items, context.allocator)
		testing.expect(t, len(items) == 3 && items[0] == 2.5 && items[1] == nil && items[2] == nil)
	}
}

// An object read from the wire frees its keys and values, and so does a copy
// of it that is freed as a map.
@(test)
port__expression__value__an_object_crosses_the_wire :: proc(t: ^testing.T) {
	testkit.begin(t)
	object := object_type_make()
	sorted_map_insert(&object, strings.clone("a"), strings.clone("x"))
	value := expression_value_from_object(object)
	defer expression_value_destroy(&value)
	w := mln_wire.writer_make()
	expression_value_write(&value, &w)
	bytes_, err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	testing.expect(t, err == nil)
	r := mln_wire.Reader {
		bytes = bytes_[:],
	}
	read, ok := expression_value_read(Expression_Value, &r)
	defer expression_value_destroy(&read)
	testing.expect(t, ok && expression_value_equal(&read, &value))
	copy_, converts := from_expression_value(Object_Type, &read)
	defer sorted_map_destroy(&copy_)
	testing.expect(t, converts && sorted_map_len(&copy_) == 1)
}

// `Number_Array` and `Color_Array`, each a `distinct [dynamic]` type, convert
// as themselves, not as a list of their items.
@(test)
port__expression__value__distinct_arrays_convert_as_themselves :: proc(t: ^testing.T) {
	testkit.begin(t)
	number_type := value_converter_expression_type(Number_Array)
	defer type_destroy(&number_type)
	testing.expect(t, type_is(&number_type, Type_Number_Array))
	testing.expect(t, value_converter_interpolated(Number_Array))
	color_type := value_converter_expression_type(Color_Array)
	defer type_destroy(&color_type)
	testing.expect(t, type_is(&color_type, Type_Color_Array))
	testing.expect(t, value_converter_interpolated(Color_Array))

	numbers := number_array_make(slice.clone_to_dynamic([]f32{1, 2}))
	defer number_array_destroy(&numbers)
	number_value := value_converter_to_expression_value(&numbers)
	defer expression_value_destroy(&number_value)
	numbers_back, numbers_ok := from_expression_value(Number_Array, &number_value)
	defer number_array_destroy(&numbers_back)
	testing.expect(t, numbers_ok && number_array_equal(&numbers_back, &numbers))
	colors := color_array_make(slice.clone_to_dynamic([]Color{color_rgba(0.1, 0.2, 0.3, 0.4)}))
	defer color_array_destroy(&colors)
	color_value := value_converter_to_expression_value(&colors)
	defer expression_value_destroy(&color_value)
	colors_back, colors_ok := from_expression_value(Color_Array, &color_value)
	defer color_array_destroy(&colors_back)
	testing.expect(t, colors_ok && color_array_equal(&colors_back, &colors))
}

// Each type's `ValueConverter`: whether it interpolates, the type an
// expression for it has, and that a value converts to an expression value of
// that type and back, also as what a literal evaluates to.
@(test)
port__expression__value__each_type_converts_as_its_own_expression_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Takes ownership of `value`; `text` is its `JSON.stringify`.
	check :: proc(
		t: ^testing.T,
		$T: typeid,
		interpolated: bool,
		type_name: string,
		value: T,
		text: string,
		loc := #caller_location,
	) {
		value := value
		defer converted_value_destroy(&value)
		testing.expect_value(t, value_converter_interpolated(T), interpolated, loc)
		type := value_converter_expression_type(T)
		defer type_destroy(&type)
		testing.expect_value(t, type_to_string(&type, context.temp_allocator), type_name, loc)
		converted := value_converter_to_expression_value(&value)
		defer expression_value_destroy(&converted)
		when T != Locale_Collator { 	// It has no text.
			testing.expect_value(t, stringify(&converted, context.temp_allocator), text, loc)
		}
		actual := type_of_(&converted)
		defer type_destroy(&actual)
		testing.expect(t, check_subtype(&type, &actual) == nil, loc = loc)

		back, ok := from_expression_value(T, &converted)
		defer converted_value_destroy(&back)
		literal := expr_literal(converted)
		evaluated, evaluates := value_converter_evaluate(T, &literal, &Evaluation_Context{})
		defer converted_value_destroy(&evaluated)
		testing.expect(t, ok && evaluates, loc = loc)
		for result in ([]^T{&back, &evaluated}) {
			again := value_converter_to_expression_value(result)
			defer expression_value_destroy(&again)
			testing.expect(t, expression_value_equal(&again, &converted), loc = loc)
		}
	}
	check(t, bool, false, "boolean", true, "true")
	check(t, string, false, "string", strings.clone("a"), `"a"`)
	check(t, f64, true, "number", 2.5, "2.5")
	check(t, f32, true, "number", 0.5, "0.5")
	check(t, Rotation, true, "number", rotation_make(30), "30")
	check(t, Color, true, "color", color_rgba(1, 0, 0, 1), `"rgba(255,0,0,1)"`)
	check(t, Padding, true, "padding", Padding{top = 1, right = 2, bottom = 3, left = 4}, "[1,2,3,4]")
	check(t, Number_Array, true, "numberArray", number_array_make(slice.clone_to_dynamic([]f32{1, 2})), "[1,2]")
	check(
		t,
		Color_Array,
		true,
		"colorArray",
		color_array_make(slice.clone_to_dynamic([]Color{color_rgba(0, 0, 1, 1)})),
		`["rgba(0,0,255,1)"]`,
	)
	check(
		t,
		Projection_Definition,
		true,
		"projectionDefinition",
		projection_definition_make("test:planar"),
		`"test:planar"`,
	)
	check(
		t,
		Variable_Anchor_Offset_Collection,
		true,
		"variableAnchorOffsetCollection",
		Variable_Anchor_Offset_Collection {
			anchor_offsets = slice.clone_to_dynamic([]Anchor_Offset_Pair{{anchor_type = .Top, offset = {1, 2}}}),
		},
		`["top",[1,2]]`,
	)
	if HAS_LOCALE_SERVICES {
		collator, collator_err := locale_collator_make(true, true, nil)
		testing.expect(t, collator_err == nil)
		check(t, Locale_Collator, false, "collator", collator, "")
	} else {
		log.info("skipping the collator: no locale services on this system")
	}
	check(t, Formatted, false, "formatted", formatted_from_plain("a"), `["format","a",{}]`)
	check(t, Expression_Image, false, "resolvedImage", expression_image_make("a"), `{"available":false,"name":"a"}`)
	object := object_type_make()
	sorted_map_insert(&object, strings.clone("k"), Expression_Value(1.0))
	check(t, Object_Type, false, "object", object, `{"k":1}`)
	check(t, Expression_Value, false, "value", Expression_Value(2.0), "2")
	check(t, Feature_Value, false, "value", feature_value_from_string("a"), `"a"`)
	check(t, [dynamic]f64, false, "array<number>", slice.clone_to_dynamic([]f64{1, 2, 3}), "[1,2,3]")
	check(t, [2]f64, true, "array<number, 2>", [2]f64{1, 2}, "[1,2]")
	check(t, [2]string, false, "array<string, 2>", [2]string{strings.clone("a"), strings.clone("b")}, `["a","b"]`)
	check(t, Position, true, "array<number, 3>", position_make({1, 2, 3}), "[1,2,3]")
	lat_lng, lat_lng_err := lat_lng_make(60, 25)
	testing.expect(t, lat_lng_err == nil)
	check(t, Lat_Lng, true, "array<number, 2>", lat_lng, "[25,60]")
}
