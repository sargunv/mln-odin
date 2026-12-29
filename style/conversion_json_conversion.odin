package mln_style

import "base:runtime"
import "core:strings"

import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

// The array and object accessors take any value: a non-array has length 0,
// a member past the end or of a non-array is null (undefined), and a
// non-object has no members. So a converter that skips a check gets an
// error or a default, not a panic.

// What a missing member reads as. Convertibles take its address.
@(private = "file", rodata)
null: serde_json.Value

// The operations of `value`, which the result borrows, for
// `convertible_from_t`.
@(private)
value_conversion_traits :: proc(value: ^serde_json.Value) -> Conversion_Traits {
	return {vtable = &conversion_traits_vtable, data = value}
}

@(private = "file", rodata)
conversion_traits_vtable := Conversion_Traits_VTable {
	is_undefined  = value_is_undefined,
	is_array      = value_is_array,
	array_length  = value_array_length,
	array_member  = value_array_member,
	is_object     = value_is_object,
	object_member = value_object_member,
	members       = value_members,
	to_bool       = value_to_bool,
	to_number     = value_to_number,
	to_double     = value_to_double,
	to_string     = value_to_string,
	to_value      = value_to_value,
	clone_value   = value_clone_value,
	to_geojson    = value_to_geojson,
}

@(private = "file")
value_is_undefined :: proc(value: ^Conversion_Traits) -> bool {
	return serde_json.value_is_null((^serde_json.Value)(value.data)^)
}

@(private = "file")
value_is_array :: proc(value: ^Conversion_Traits) -> bool {
	return serde_json.value_is_array((^serde_json.Value)(value.data)^)
}

@(private = "file")
value_array_length :: proc(value: ^Conversion_Traits) -> int {
	array, _ := (^serde_json.Value)(value.data).(serde_json.Array)
	return len(array)
}

@(private = "file")
value_array_member :: proc(value: ^Conversion_Traits, i: int) -> Convertible {
	array, ok := &(^serde_json.Value)(value.data).(serde_json.Array)
	if !ok || i < 0 || i >= len(array) {
		return convertible_from_t(&null)
	}
	return convertible_from_t(&array[i])
}

@(private = "file")
value_is_object :: proc(value: ^Conversion_Traits) -> bool {
	return serde_json.value_is_object((^serde_json.Value)(value.data)^)
}

@(private = "file")
value_object_member :: proc(value: ^Conversion_Traits, name: string) -> (member: Convertible, ok: bool) {
	object, is_object := &(^serde_json.Value)(value.data).(serde_json.Object)
	if !is_object {
		return
	}
	found := serde_json.object_member(object, name)
	if found == nil {
		return
	}
	return convertible_from_t(found), true
}

@(private = "file")
value_members :: proc(value: ^Conversion_Traits) -> Convertible_Members_Cursor {
	object, ok := &(^serde_json.Value)(value.data).(serde_json.Object)
	if !ok {
		return nil
	}
	return object[:]
}

@(private = "file")
value_to_bool :: proc(value: ^Conversion_Traits) -> (b: bool, ok: bool) {
	return serde_json.value_as_bool((^serde_json.Value)(value.data)^)
}

@(private = "file")
value_to_number :: proc(value: ^Conversion_Traits) -> (n: f32, ok: bool) {
	d := serde_json.value_as_f64((^serde_json.Value)(value.data)^) or_return
	return f32(d), true
}

@(private = "file")
value_to_double :: proc(value: ^Conversion_Traits) -> (d: f64, ok: bool) {
	return serde_json.value_as_f64((^serde_json.Value)(value.data)^)
}

@(private = "file")
value_to_string :: proc(value: ^Conversion_Traits, allocator: runtime.Allocator) -> (s: string, ok: bool) {
	text := serde_json.value_as_str((^serde_json.Value)(value.data)^) or_return
	return strings.clone(text, allocator), true
}

@(private = "file")
value_to_value :: proc(value: ^Conversion_Traits, allocator: runtime.Allocator) -> (v: Feature_Value, ok: bool) {
	json_ := (^serde_json.Value)(value.data)^
	switch x in json_ {
	case nil:
		return Feature_Value_Null{}, true
	case bool:
		return x, true
	case string:
		return strings.clone(x, allocator), true
	case u64, i64, f64:
		return number_value(json_), true
	case serde_json.Array, serde_json.Object:
	}
	return
}

@(private = "file")
value_clone_value :: proc(value: ^Conversion_Traits, allocator: runtime.Allocator) -> Feature_Value {
	return json_to_value((^serde_json.Value)(value.data), allocator)
}

@(private = "file")
value_to_geojson :: proc(
	value: ^Conversion_Traits,
	error: ^Convertible_Error,
	allocator: runtime.Allocator,
) -> (
	geo_json: geojson.Geo_Json,
	ok: bool,
) {
	return json_conversion_to_geojson((^serde_json.Value)(value.data), error, allocator)
}

// Converts `value` to GeoJSON, storing the conversion's error message in
// `error` when it fails. Returns memory from `allocator`; free it with
// `geojson.geo_json_destroy`.
@(private)
json_conversion_to_geojson :: proc(
	value: ^serde_json.Value,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	geo_json: geojson.Geo_Json,
	ok: bool,
) {
	err: serde_json.Error
	geo_json, err = geojson.geo_json_from_json(value^, allocator)
	if err != nil {
		convertible_error_set(error, serde_json.error_text(err))
		return {}, false
	}
	return geo_json, true
}
