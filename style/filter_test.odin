#+test
#+private file
package mln_style

import "core:fmt"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// The filter `json` converts to, or the conversion's error message (temp memory
// or a constant). JSON that doesn't parse fails the test. Free the filter with
// `filter_destroy`.
convert :: proc(t: ^testing.T, json_: string) -> (filter: Filter, err: Maybe(string)) {
	value, parse_err := serde_json.from_str(json_)
	if parse_err != nil {
		b := strings.builder_make(context.temp_allocator)
		serde_json.error_format(&b, parse_err)
		testing.fail_now(t, fmt.tprintf("%s: %s", json_, strings.to_string(b)))
	}
	defer serde_json.value_destroy(&value)
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	convertible := convertible_from_t(&value)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	converted, ok := convert_filter(&convertible, functions, &error)
	if !ok {
		return {}, strings.clone(error.message, context.temp_allocator)
	}
	return converted, nil
}

// A feature with `properties` (copied). Free it with
// `stub_geometry_tile_feature_destroy`.
feature :: proc(properties: []Property_Map_Entry) -> Stub_Geometry_Tile_Feature {
	return stub_geometry_tile_feature_make(property_map(properties))
}

// A point feature with `id`, whose ownership it takes, and no properties.
with_id :: proc(id: Identifier) -> Stub_Geometry_Tile_Feature {
	return stub_geometry_tile_feature_with_id_type(id, .Point, property_map(nil))
}

of_type :: proc(kind: Feature_Type) -> Stub_Geometry_Tile_Feature {
	return stub_geometry_tile_feature_with_id_type(Identifier_Null{}, kind, property_map(nil))
}

// An owned string value. Free it with `feature_value_destroy`.
s :: proc(value: string) -> Feature_Value {
	return strings.clone(value)
}

// A filter's JSON, a feature, and whether the filter selects the feature.
Assert_Selects_Row :: struct {
	json:     string,
	feature:  Stub_Geometry_Tile_Feature, // Owned.
	expected: bool,
}

// Frees the rows' features.
rows_destroy :: proc(rows: []Assert_Selects_Row) {
	for &row in rows {
		stub_geometry_tile_feature_destroy(&row.feature)
	}
}

// Each filter selects the feature, or doesn't, as its row says.
assert_selects :: proc(t: ^testing.T, rows: []Assert_Selects_Row, loc := #caller_location) {
	for &row in rows {
		filter, err := convert(t, row.json)
		if message, failed := err.?; failed {
			testing.fail_now(t, fmt.tprintf("%s: %s", row.json, message), loc)
		}
		defer filter_destroy(&filter)
		context_ := Evaluation_Context {
			zoom    = 0.0,
			feature = &row.feature.geometry_tile_feature,
		}
		testing.expectf(
			t,
			filter_evaluate(&filter, &context_) == row.expected,
			"%s on %v, %v",
			row.json,
			row.feature.properties,
			row.feature.id,
			loc = loc,
		)
	}
}

// A legacy filter's equality, membership and presence tests compare values
// of one type only, and read `$type` and `$id` from the feature itself.
@(test)
filter__tests__legacy_filters_test_properties_types_and_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	foo :: proc(value: Feature_Value) -> Stub_Geometry_Tile_Feature {
		value := value
		defer feature_value_destroy(&value)
		return feature([]Property_Map_Entry{{"foo", value}})
	}
	rows := [?]Assert_Selects_Row {
		// A property equals null only where the feature has it.
		{`["==", "foo", null]`, foo(Feature_Value_Null{}), true},
		{`["==", "foo", null]`, foo(i64(0)), false},
		{`["==", "foo", null]`, foo(false), false},
		{`["==", "foo", null]`, feature(nil), false},
		{`["==", "foo", "bar"]`, foo(s("bar")), true},
		{`["==", "foo", "bar"]`, foo(s("baz")), false},
		// Any number type equals the number; nothing else does.
		{`["==", "foo", 0]`, foo(i64(0)), true},
		{`["==", "foo", 0]`, foo(u64(0)), true},
		{`["==", "foo", 0]`, foo(f64(0.0)), true},
		{`["==", "foo", 0]`, foo(i64(1)), false},
		{`["==", "foo", 0]`, foo(s("0")), false},
		{`["==", "foo", 0]`, foo(false), false},
		{`["==", "foo", 0]`, foo(Feature_Value_Null{}), false},
		{`["==", "foo", 0]`, feature(nil), false},
		{`["==", "foo", "0"]`, foo(i64(0)), false},
		{`["==", "foo", true]`, foo(true), true},
		{`["==", "foo", false]`, foo(true), false},
		{`["==", "bar", true]`, foo(true), false},
		{`["==", "$type", "LineString"]`, of_type(.Point), false},
		{`["==", "$type", "LineString"]`, of_type(.Line_String), true},
		{`["in", "$type", "LineString", "Polygon"]`, of_type(.Point), false},
		{`["in", "$type", "LineString", "Polygon"]`, of_type(.Polygon), true},
		{`["==", "$id", 1234]`, with_id(u64(1234)), true},
		{`["==", "$id", "1234"]`, with_id(u64(1234)), false},
		{`["==", "$id", 1234]`, feature([]Property_Map_Entry{{"id", u64(1234)}}), false},
		{`["in", "$id", "123", "1234", 1234]`, with_id(u64(1234)), true},
		{`["in", "$id", "123", "1234", 1234]`, with_id(strings.clone("1234")), true},
		{`["in", "$id", "123", "1234", 1234]`, with_id(strings.clone("4321")), false},
		{`["in", "$id", "123", "1234", 1234]`, feature(nil), false},
		// A legacy `in` of one scalar tests the property, not a substring.
		{`["in", "foo", "bar"]`, foo(s("bar")), true},
		{`["in", "foo", "bar"]`, foo(s("barn")), false},
		// `in` without operands passes, as any one-member legacy filter but
		// `any` does.
		{`["in"]`, feature(nil), true},
		{`["any", ["in"]]`, feature(nil), true},
		{`["has", "foo"]`, foo(i64(0)), true},
		{`["has", "foo"]`, foo(false), true},
		{`["has", "foo"]`, feature(nil), false},
		{`["has", "$id"]`, feature(nil), false},
		{`["!has", "foo"]`, foo(i64(1)), false},
		{`["!has", "foo"]`, feature(nil), true},
		{`["any"]`, feature(nil), false},
		{`["all"]`, feature(nil), true},
		{`["none"]`, feature(nil), true},
		{`["any", ["==", "foo", 0], ["==", "foo", 1]]`, foo(i64(1)), true},
		{`["all", ["==", "foo", 0], ["==", "foo", 1]]`, foo(i64(1)), false},
		{`["none", ["==", "foo", 0], ["==", "foo", 1]]`, foo(i64(1)), false},
		{`["none", ["==", "foo", 0]]`, foo(i64(1)), true},
	}
	defer rows_destroy(rows[:])
	assert_selects(t, rows[:])
}

// A legacy ordering holds only between two numbers or two strings, and
// strings order by their characters.
@(test)
filter__tests__legacy_orderings_compare_two_numbers_or_two_strings :: proc(t: ^testing.T) {
	testkit.begin(t)
	two :: proc(value: Feature_Value) -> Stub_Geometry_Tile_Feature {
		value := value
		defer feature_value_destroy(&value)
		return feature([]Property_Map_Entry{{"two", value}})
	}
	id :: proc(id: Identifier) -> Stub_Geometry_Tile_Feature {
		return with_id(id)
	}
	string_id :: proc() -> Identifier {
		return strings.clone("1")
	}
	rows := [?]Assert_Selects_Row {
		{`["<", "two", 2]`, two(i64(1)), true},
		{`["<", "two", 2]`, two(i64(2)), false},
		{`["<", "two", "2"]`, two(s("1")), true},
		{`["<", "two", "2"]`, two(i64(1)), false},
		{`["<", "two", 2]`, two(s("1")), false},
		{`["<=", "two", 2]`, two(i64(2)), true},
		{`["<=", "two", 2]`, two(i64(3)), false},
		{`["<=", "two", "2"]`, two(s("2")), true},
		{`["<=", "two", "2"]`, two(i64(2)), false},
		{`[">", "two", 2]`, two(i64(3)), true},
		{`[">", "two", 2]`, two(i64(2)), false},
		{`[">", "two", "2"]`, two(s("3")), true},
		{`[">", "two", "2"]`, two(i64(3)), false},
		{`[">=", "two", 2]`, two(i64(2)), true},
		{`[">=", "two", 2]`, two(i64(1)), false},
		{`[">=", "two", "2"]`, two(s("2")), true},
		{`[">=", "two", 2]`, two(s("3")), false},
		{`["<", "$id", 1234]`, id(u64(1234)), false},
		{`["<=", "$id", 1234]`, id(u64(1234)), true},
		{`[">", "$id", 123]`, id(u64(1234)), true},
		{`[">", "$id", "1"]`, id(u64(1234)), false},
		{`["<", "$id", "1234"]`, id(string_id()), true},
		{`["<", "$id", "012"]`, id(string_id()), false},
		{`[">", "$id", "234"]`, id(string_id()), false},
		{`[">=", "$id", "012"]`, id(string_id()), true},
		{`[">", "$id", 1]`, id(string_id()), false},
	}
	defer rows_destroy(rows[:])
	assert_selects(t, rows[:])
}

// One expression child of `any` or `all` makes the whole filter an
// expression, in which a legacy-looking comparison compares its literals.
// A boolean or a two-member `has` reads alike in both syntaxes, so it
// leaves the filter it sits in to its other children.
@(test)
filter__tests__a_filter_is_an_expression_when_any_child_is :: proc(t: ^testing.T) {
	testkit.begin(t)
	position :: proc(value: string) -> Stub_Geometry_Tile_Feature {
		v := s(value)
		defer feature_value_destroy(&v)
		return feature([]Property_Map_Entry{{"position", v}})
	}
	foo :: proc(value: i64) -> Stub_Geometry_Tile_Feature {
		return feature([]Property_Map_Entry{{"foo", value}})
	}
	rows := [?]Assert_Selects_Row {
		{`["any", ["==", ["get", "position"], "left"], ["==", "position", "left"]]`, position("left"), true},
		{`["any", ["==", ["get", "position"], "left"], ["==", "position", "left"]]`, position("right"), false},
		{`["all", ["==", "position", "position"], ["==", ["get", "position"], "left"]]`, position("left"), true},
		{`["all", ["==", "position", "position"], ["==", ["get", "position"], "left"]]`, position("right"), false},
		{
			`["any", ["==", "position", "position"], ["all", ["==", ["get", "position"], "left"]]]`,
			position("right"),
			true,
		},
		{`["all", true, ["has", "foo"], ["!in", "foo", 2]]`, foo(1), true},
		{`["all", true, ["has", "foo"], ["!in", "foo", 2]]`, foo(2), false},
		{`["all", true, ["has", "foo"], ["!in", "foo", 2]]`, feature(nil), false},
		{`["all", true, ["has", "foo"], ["!", ["in", ["get", "foo"], ["literal", [2]]]]]`, foo(1), true},
		{`["all", true, ["has", "foo"], ["!", ["in", ["get", "foo"], ["literal", [2]]]]]`, foo(2), false},
		{`["any", false, ["has", "foo"]]`, foo(1), true},
	}
	defer rows_destroy(rows[:])
	assert_selects(t, rows[:])
}

@(test)
filter__tests__invalid_filters_fail_with_a_message :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?]struct {
		json, message: string,
	} {
		{`"string"`, "filter value must be a non empty array"},
		{`[">", ["pitch"], 30]`, "camera expressions are only supported in symbol layer filters"},
		{`["<", ["distance-from-camera"], 2]`, "camera expressions are only supported in symbol layer filters"},
		{`["none", [1]]`, "filter operator must be a string"},
		{`["!has", 1]`, "filter property must be a string"},
		{`["==", 1, 2]`, "filter property must be a string"},
		{`[">", "$type", "Point"]`, "a geometry type can only be compared for equality"},
		{`["==", "$type", null]`, "Cannot compare types 'string' and 'null'."},
		// With more or fewer than three members, a comparison is an
		// expression.
		{`["==", "$type"]`, "Expected two or three arguments."},
		{`["==", "$type", "foo", "Point"]`, "[3]: Expected collator but found string instead."},
		// A mixed filter's legacy child must type check as an expression.
		{
			`["any", ["all", ["==", ["geometry-type"], "LineString"]], ["==", "x", 1]]`,
			"[2]: Cannot compare types 'string' and 'number'.",
		},
	}
	for c in cases {
		filter, err := convert(t, c.json)
		filter_destroy(&filter)
		message, failed := err.?
		testing.expectf(t, failed && message == c.message, "%s: got %v, expected %s", c.json, err, c.message)
	}
}

// A legacy filter serializes as written; an expression serializes as
// parsed, so a constant one folds.
@(test)
filter__tests__serializes_a_legacy_filter_as_written_and_an_expression_as_parsed :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?]struct {
		json, serialized: string,
	} {
		{`["any",["==","foo",0],["==","foo",1]]`, `["any",["==","foo",0],["==","foo",1]]`},
		{`["<=","two",2]`, `["<=","two",2]`},
		{`["==",["+",1,1],2]`, "true"},
		{
			`["all",["==",["get","foo"],0],["==",["get","foo"],1]]`,
			`["all",["==",["get","foo"],0],["==",["get","foo"],1]]`,
		},
	}
	for c in cases {
		filter, err := convert(t, c.json)
		if message, failed := err.?; failed {
			testing.fail_now(t, fmt.tprintf("%s: %s", c.json, message))
		}
		defer filter_destroy(&filter)
		serialized := filter_serialize(&filter, context.temp_allocator)
		value := from_feature_value(&serialized, context.temp_allocator)
		got := stringify(&value, context.temp_allocator)
		testing.expectf(t, got == c.serialized, "%s: got %s", c.json, got)
	}
}

// A filter that reads the camera splits at a top-level `all`: a tile
// evaluates the operands that don't read it, and placement the rest. One
// that reads it otherwise is placement's alone, and the tile selects every
// feature.
@(test)
filter__tests__a_filter_that_reads_the_camera_leaves_tiles_what_doesnt :: proc(t: ^testing.T) {
	testkit.begin(t)
	// In temp memory.
	stringify_filter :: proc(filter: ^Filter) -> string {
		serialized := filter_serialize(filter, context.temp_allocator)
		value := from_feature_value(&serialized, context.temp_allocator)
		return stringify(&value, context.temp_allocator)
	}
	// In temp memory.
	stringify_expression :: proc(expression: ^Expr) -> string {
		serialized := expr_serialize(expression, context.temp_allocator)
		value := from_feature_value(&serialized, context.temp_allocator)
		return stringify(&value, context.temp_allocator)
	}
	cases := [?]struct {
		json, tile: string,
		camera:     Maybe(string),
	} {
		{`["has","a"]`, `["has","a"]`, nil},
		{`[">",["pitch"],30]`, "null", `[">",["pitch"],30]`},
		{`["any",["has","a"],[">",["pitch"],30]]`, "null", `["any",["has","a"],[">",["pitch"],30]]`},
		{
			`["all",["has","a"],[">",["pitch"],30],["has","b"],["<",["bearing"],90]]`,
			`["all",["has","a"],["has","b"]]`,
			`["all",[">",["pitch"],30],["<",["bearing"],90]]`,
		},
		{`["all",["has","a"],[">",["pitch"],["get","p"]]]`, `["has","a"]`, `[">",["pitch"],["number",["get","p"]]]`},
		{`["all",["has","a"],["<",["distance-from-camera"],2]]`, `["has","a"]`, `["<",["distance-from-camera"],2]`},
	}
	for c in cases {
		value, parse_err := serde_json.from_str(c.json)
		if parse_err != nil {
			testing.fail_now(t, c.json)
		}
		defer serde_json.value_destroy(&value)
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		convertible := convertible_from_t(&value)
		functions := functions_with_builtins()
		defer support.arc_release(functions)
		filter, ok := convert_filter_reading_camera(&convertible, functions, true, &error)
		if !ok {
			testing.fail_now(t, fmt.tprintf("%s: %s", c.json, error.message))
		}
		defer filter_destroy(&filter)
		_, has_camera := c.camera.?
		testing.expectf(t, filter_reads_camera(&filter) == has_camera, "%s", c.json)
		testing.expectf(t, stringify_filter(filter_tile_filter(&filter)) == c.tile, "%s", c.json)
		camera: Maybe(string)
		if expression := filter_camera_expression(&filter); expression != nil {
			camera = stringify_expression(&expression.expr)
		}
		testing.expectf(t, camera == c.camera, "%s: got %v", c.json, camera)
	}
}

// A clone copies the caches that are filled, and each filter frees its own. A
// clone outlives the filter it came from, and answers as it did.
@(test)
port__filter__a_clone_owns_its_legacy_filter_and_filled_caches :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?]struct {
		json:         string,
		keys:         Maybe(string), // Joined by commas.
		is_equality:  bool,
		reads_camera: bool,
	} {
		{`["==", ["get", "a"], 1]`, "a", true, false},
		{`["==", "b", "x"]`, "b", true, false},
		{`["any", ["has", "b"], ["==", ["geometry-type"], "Point"], ["has", "a"]]`, "a,b", false, false},
		// Reads the geometry type alone: no keys, which isn't nil.
		{`["==", ["geometry-type"], "Point"]`, "", true, false},
		{`["==", ["id"], 1]`, nil, true, false},
		{`["all", ["has", "a"], [">", ["pitch"], 30]]`, "a", false, true},
	}
	for c in cases {
		value, parse_err := serde_json.from_str(c.json)
		if parse_err != nil {
			testing.fail_now(t, c.json)
		}
		defer serde_json.value_destroy(&value)
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		convertible := convertible_from_t(&value)
		functions := functions_with_builtins()
		defer support.arc_release(functions)
		filter, ok := convert_filter_reading_camera(&convertible, functions, true, &error)
		if !ok {
			testing.fail_now(t, fmt.tprintf("%s: %s", c.json, error.message))
		}

		unread := filter_clone(&filter)
		defer filter_destroy(&unread)
		hash := filter_expression_hash(&filter)
		equality, is_equality := filter_equality(&filter)
		operand_hash := equality.operand_hash
		_, _ = filter_property_keys(&filter)
		testing.expectf(t, (filter_camera_expression(&filter) != nil) == c.reads_camera, "%s", c.json)
		testing.expectf(t, is_equality == c.is_equality, "%s", c.json)
		read := filter_clone(&filter)
		defer filter_destroy(&read)
		testing.expectf(t, filter_equal(&filter, &unread) && filter_equal(&filter, &read), "%s", c.json)
		filter_destroy(&filter)
		testing.expectf(t, !filter_is_set(&filter) && !filter_equal(&filter, &read), "%s", c.json)

		for clone in ([]^Filter{&unread, &read}) {
			testing.expectf(t, filter_expression_hash(clone) == hash, "%s", c.json)
			again, _ := filter_equality(clone)
			testing.expectf(t, again.operand_hash == operand_hash, "%s", c.json)
			keys: Maybe(string)
			if found, has_keys := filter_property_keys(clone); has_keys {
				keys = strings.join(found, ",", context.temp_allocator)
			}
			testing.expectf(t, keys == c.keys, "%s: got %v", c.json, keys)
			testing.expectf(t, filter_reads_camera(clone) == c.reads_camera, "%s", c.json)
			testing.expectf(t, (filter_tile_filter(clone) != clone) == c.reads_camera, "%s", c.json)
			first := filter_serialize(clone, context.temp_allocator)
			second := filter_serialize(&read, context.temp_allocator)
			testing.expectf(t, feature_value_equal(&first, &second), "%s", c.json)
		}
	}
}
