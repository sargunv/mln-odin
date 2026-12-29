#+test
#+private file
package mln_style

import "core:fmt"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

// Reads `text` into `doc` (which the caller destroys, and which `text` must
// outlive) and returns its root.
parse :: proc(t: ^testing.T, doc: ^serde_json.Document, text: string) -> ^Json {
	err := serde_json.document_parse(doc, text)
	testing.expect(t, err == nil)
	return (^Json)(&doc.root)
}

// Each accessor reads as it reads the same text through `serde_json`.
@(test)
conversion__borrowed__tests__reads_as_serde_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	text := `{"a": [1, -2, 3.5, "s", "e\"s", true, null, -0, 18446744073709551615, -9223372036854775808, 1e-320],
                       "b": {"c": 1}}`
	json, json_err := serde_json.from_str(text)
	defer serde_json.value_destroy(&json)
	testing.expect(t, json_err == nil)
	doc: serde_json.Document
	defer serde_json.document_destroy(&doc)
	borrowed := parse(t, &doc, text)
	j, b := convertible_from_t(&json), convertible_from_t(borrowed)
	testing.expect(t, convertible_is_object(&b) && !convertible_is_array(&b))
	_, missing := convertible_object_member(&b, "missing")
	testing.expect(t, !missing)
	ja, ja_ok := convertible_object_member(&j, "a")
	ba, ba_ok := convertible_object_member(&b, "a")
	if !testing.expect(t, ja_ok && ba_ok) {
		return
	}
	testing.expect_value(t, convertible_array_length(&ja), convertible_array_length(&ba))
	for i in 0 ..= convertible_array_length(&ja) {
		jm, bm := convertible_array_member(&ja, i), convertible_array_member(&ba, i)
		testing.expectf(t, convertible_is_undefined(&jm) == convertible_is_undefined(&bm), "%d", i)
		jv, jv_ok := convertible_to_value(&jm, context.temp_allocator)
		bv, bv_ok := convertible_to_value(&bm, context.temp_allocator)
		testing.expectf(t, jv_ok == bv_ok && (!jv_ok || feature_value_equal(&jv, &bv)), "%d", i)
		jn, jn_ok := convertible_to_number(&jm)
		bn, bn_ok := convertible_to_number(&bm)
		testing.expectf(t, jn_ok == bn_ok && transmute(u32)jn == transmute(u32)bn, "%d", i)
		jd, jd_ok := convertible_to_double(&jm)
		bd, bd_ok := convertible_to_double(&bm)
		testing.expectf(t, jd_ok == bd_ok && transmute(u64)jd == transmute(u64)bd, "%d", i)
		js, js_ok := convertible_to_string(&jm, context.temp_allocator)
		bs, bs_ok := convertible_to_string(&bm, context.temp_allocator)
		testing.expectf(t, js_ok == bs_ok && js == bs, "%d", i)
		jb, jb_ok := convertible_to_bool(&jm)
		bb, bb_ok := convertible_to_bool(&bm)
		testing.expectf(t, jb_ok == bb_ok && jb == bb, "%d", i)
	}
	j_owned := convertible_clone_value(&j, context.temp_allocator)
	b_owned := convertible_clone_value(&b, context.temp_allocator)
	testing.expect(t, feature_value_equal(&j_owned, &b_owned))
}

// One member `convertible_members_next` gave: its name and `to_value`.
Named_Value :: struct {
	name:  string,
	value: Feature_Value,
	ok:    bool,
}

// A key named twice reads once, at its first position, with its last value.
@(test)
conversion__borrowed__tests__duplicate_keys_read_as_serde_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	for count in ([?]int{3, 20}) {
		fillers := make([dynamic]string, context.temp_allocator)
		for i in 0 ..< count {
			append(&fillers, fmt.tprintf("\"k%d\": %d", i, i))
		}
		text := fmt.tprintf(
			"{{\"a\": 1, \"b\": 2, %s, \"a\": 3}}",
			strings.join(fillers[:], ", ", context.temp_allocator),
		)
		json, json_err := serde_json.from_str(text)
		defer serde_json.value_destroy(&json)
		testing.expect(t, json_err == nil)
		doc: serde_json.Document
		defer serde_json.document_destroy(&doc)
		borrowed := parse(t, &doc, text)
		names := make([dynamic]Named_Value, context.temp_allocator)
		borrowed_c := convertible_from_t(borrowed)
		members := convertible_members(&borrowed_c)
		for name, value in convertible_members_next(&members) {
			v, ok := convertible_to_value(value, context.temp_allocator)
			append(&names, Named_Value{strings.clone(name, context.temp_allocator), v, ok})
		}
		expected := make([dynamic]Named_Value, context.temp_allocator)
		object, is_object := json.(serde_json.Object)
		testing.expect(t, is_object)
		for &m in object {
			c := convertible_from_t(&m.value)
			v, ok := convertible_to_value(&c, context.temp_allocator)
			append(&expected, Named_Value{strings.clone(m.key, context.temp_allocator), v, ok})
		}
		same := len(names) == len(expected)
		for i in 0 ..< min(len(names), len(expected)) {
			n, e := &names[i], &expected[i]
			same &&= n.name == e.name && n.ok == e.ok && (!n.ok || feature_value_equal(&n.value, &e.value))
		}
		testing.expectf(t, same, "%v != %v", names, expected)
		a, a_ok := convertible_object_member(&borrowed_c, "a")
		testing.expect(t, a_ok)
		a_value, a_value_ok := convertible_to_value(&a, context.temp_allocator)
		three := Feature_Value(u64(3))
		testing.expect(t, a_value_ok && feature_value_equal(&a_value, &three))
		json_c := convertible_from_t(&json)
		json_owned := convertible_clone_value(&json_c, context.temp_allocator)
		borrowed_owned := convertible_clone_value(&borrowed_c, context.temp_allocator)
		testing.expect(t, feature_value_equal(&json_owned, &borrowed_owned))
	}
}

@(test)
conversion__borrowed__tests__each_member_short_circuits :: proc(t: ^testing.T) {
	testkit.begin(t)
	doc: serde_json.Document
	defer serde_json.document_destroy(&doc)
	json := parse(t, &doc, `{"a": 1, "b": 2, "c": 3}`)
	seen := 0
	c := convertible_from_t(json)
	result: Maybe(Convertible_Error)
	members := convertible_members(&c)
	for name in convertible_members_next(&members) {
		seen += 1
		if name == "b" {
			result = convertible_error_make("stop", context.temp_allocator)
			break
		}
	}
	error, stopped := result.?
	defer convertible_error_destroy(&error)
	testing.expect(
		t,
		stopped && convertible_error_equal(error, convertible_error_make("stop", context.temp_allocator)),
	)
	testing.expect_value(t, seen, 2)
}

@(test)
conversion__borrowed__tests__strings_borrow_from_the_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	text := `{"key": "value", "escaped": "a\"b"}`
	doc: serde_json.Document
	defer serde_json.document_destroy(&doc)
	json := parse(t, &doc, text)
	object, is_object := &json.(serde_json.Object)
	if !testing.expect(t, is_object) {
		return
	}
	// The string borrows from the text.
	key := borrowed_member(object, "key")
	key_str: string
	key_is_str := false
	if key != nil {
		key_str, key_is_str = key.(string)
	}
	text_start := uintptr(raw_data(text))
	key_start := uintptr(raw_data(key_str))
	testing.expect(
		t,
		key_is_str &&
		key_str == "value" &&
		key_start >= text_start &&
		key_start + uintptr(len(key_str)) <= text_start + uintptr(len(text)),
	)
	escaped := borrowed_member(object, "escaped")
	escaped_str: string
	escaped_is_str := false
	if escaped != nil {
		escaped_str, escaped_is_str = escaped.(string)
	}
	testing.expect(t, escaped_is_str && escaped_str == "a\"b")
}

@(test)
conversion__borrowed__tests__reads_geojson :: proc(t: ^testing.T) {
	testkit.begin(t)
	text := `{"type": "FeatureCollection", "features": [
            {"type": "Feature", "id": 1, "properties": {"a": [1, {"b": null}]},
             "geometry": {"type": "Point", "coordinates": [1, 2]}}]}`
	{
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		doc: serde_json.Document
		defer serde_json.document_destroy(&doc)
		c := convertible_from_t(parse(t, &doc, text))
		borrowed, ok := convertible_to_geojson(&c, &error)
		defer geojson.geo_json_destroy(&borrowed)
		if !testing.expectf(t, ok, "%s", error.message) {
			return
		}
		expected, expected_err := geojson.geo_json_from_str(text)
		defer geojson.geo_json_destroy(&expected)
		testing.expect(t, expected_err == nil)
		testing.expect(t, geojson.geo_json_equal(&borrowed, &expected))
	}

	error: Convertible_Error
	defer convertible_error_destroy(&error)
	doc: serde_json.Document
	defer serde_json.document_destroy(&doc)
	c := convertible_from_t(parse(t, &doc, `{"type": "Pointy"}`))
	pointy, ok := convertible_to_geojson(&c, &error)
	defer geojson.geo_json_destroy(&pointy)
	testing.expect(t, !ok)
	testing.expect(t, error.message != "")
}

// A key named twice reads once in the GeoJSON conversion too, with its last
// value: the conversion itself refuses a member that repeats.
@(test)
port__conversion__borrowed__geojson_reads_a_repeated_key_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	doc: serde_json.Document
	defer serde_json.document_destroy(&doc)
	root := parse(
		t,
		&doc,
		`{"type": "Point", "type": "Feature", "geometry": null, "properties": {"a": 1, "b": [1.5], "a": 2}}`,
	)
	c := convertible_from_t(root)
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	read, ok := convertible_to_geojson(&c, &error)
	defer geojson.geo_json_destroy(&read)
	testing.expectf(t, ok, "%s", error.message)
	expected, expected_err := geojson.geo_json_from_str(
		`{"type": "Feature", "geometry": null, "properties": {"a": 2, "b": [1.5]}}`,
	)
	defer geojson.geo_json_destroy(&expected)
	testing.expect(t, expected_err == nil)
	testing.expect(t, geojson.geo_json_equal(&read, &expected))
}

// A front end without a GeoJSON conversion reports an error that says so, in
// place of the message the error had.
@(test)
port__conversion__convertible__a_front_end_without_geojson_reports_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	vtable: Conversion_Traits_VTable
	c := Convertible {
		value = Conversion_Traits{vtable = &vtable},
	}
	error := convertible_error_make("an earlier error")
	defer convertible_error_destroy(&error)
	_, ok := conversion_convertible_to_geojson(&c, &error)
	testing.expect(t, !ok)
	testing.expect_value(t, error.message, "GeoJSON conversion is not supported by this value type")
}
