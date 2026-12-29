package mln_style

import "base:runtime"
import "core:strings"

import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

// The front end over `Feature_Value` itself, so that what `layer_serialize`
// returns converts back without a detour through JSON text. A tile worker in
// another wasm instance gets its layers this way (wire.odin). It reads a value
// as the JSON front end reads the JSON that the value stringifies to, except
// that a non-finite number stays a number (JSON has no form for it).

// What a missing member reads as, as in the JSON front end. Convertibles take
// its address.
@(private = "file", rodata)
null: Feature_Value // Feature_Value_Null, the zero value.

// The operations of `value`, which the result borrows, for
// `convertible_from_t`.
@(private)
feature_value_conversion_traits :: proc(value: ^Feature_Value) -> Conversion_Traits {
	return {vtable = &conversion_traits_vtable, data = value}
}

@(private = "file", rodata)
conversion_traits_vtable := Conversion_Traits_VTable {
	is_undefined  = feature_value_is_undefined,
	is_array      = feature_value_is_array,
	array_length  = feature_value_array_length,
	array_member  = feature_value_array_member,
	is_object     = feature_value_is_object,
	object_member = feature_value_object_member,
	members       = feature_value_members,
	to_bool       = feature_value_to_bool,
	to_number     = feature_value_to_number,
	to_double     = feature_value_to_double,
	to_string     = feature_value_to_string,
	to_value      = feature_value_to_value,
	clone_value   = feature_value_clone_value,
	to_geojson    = feature_value_to_geojson,
}

@(private = "file")
feature_value_is_undefined :: proc(value: ^Conversion_Traits) -> bool {
	_, ok := (^Feature_Value)(value.data).(Feature_Value_Null)
	return ok
}

@(private = "file")
feature_value_is_array :: proc(value: ^Conversion_Traits) -> bool {
	_, ok := (^Feature_Value)(value.data).([dynamic]Feature_Value)
	return ok
}

@(private = "file")
feature_value_array_length :: proc(value: ^Conversion_Traits) -> int {
	array, _ := (^Feature_Value)(value.data).([dynamic]Feature_Value)
	return len(array)
}

@(private = "file")
feature_value_array_member :: proc(value: ^Conversion_Traits, i: int) -> Convertible {
	array, ok := &(^Feature_Value)(value.data).([dynamic]Feature_Value)
	if !ok || i < 0 || i >= len(array) {
		return convertible_from_t(&null)
	}
	return convertible_from_t(&array[i])
}

@(private = "file")
feature_value_is_object :: proc(value: ^Conversion_Traits) -> bool {
	_, ok := (^Feature_Value)(value.data).(^Value_Object)
	return ok
}

@(private = "file")
feature_value_object_member :: proc(value: ^Conversion_Traits, name: string) -> (member: Convertible, ok: bool) {
	object, is_object := (^Feature_Value)(value.data).(^Value_Object)
	if !is_object {
		return
	}
	found := sorted_map_get(object, name) or_return
	return convertible_from_t(found), true
}

@(private = "file")
feature_value_members :: proc(value: ^Conversion_Traits) -> Convertible_Members_Cursor {
	object, ok := (^Feature_Value)(value.data).(^Value_Object)
	if !ok {
		return nil
	}
	return sorted_map_iter(object)
}

@(private = "file")
feature_value_to_bool :: proc(value: ^Conversion_Traits) -> (b: bool, ok: bool) {
	return (^Feature_Value)(value.data).(bool)
}

@(private = "file")
feature_value_to_number :: proc(value: ^Conversion_Traits) -> (n: f32, ok: bool) {
	d := feature_value_to_double(value) or_return
	return f32(d), true
}

@(private = "file")
feature_value_to_double :: proc(value: ^Conversion_Traits) -> (d: f64, ok: bool) {
	#partial switch x in (^Feature_Value)(value.data) {
	case u64:
		return f64(x), true
	case i64:
		return f64(x), true
	case f64:
		return x, true
	}
	return
}

@(private = "file")
feature_value_to_string :: proc(value: ^Conversion_Traits, allocator: runtime.Allocator) -> (s: string, ok: bool) {
	text := (^Feature_Value)(value.data).(string) or_return
	return strings.clone(text, allocator), true
}

@(private = "file")
feature_value_to_value :: proc(
	value: ^Conversion_Traits,
	allocator: runtime.Allocator,
) -> (
	v: Feature_Value,
	ok: bool,
) {
	feature_value := (^Feature_Value)(value.data)
	switch _ in feature_value {
	case Feature_Value_Null, bool, u64, i64, f64, string:
		return feature_value_clone(feature_value, allocator), true
	case [dynamic]Feature_Value, ^Value_Object:
	}
	return
}

@(private = "file")
feature_value_clone_value :: proc(value: ^Conversion_Traits, allocator: runtime.Allocator) -> Feature_Value {
	return feature_value_clone((^Feature_Value)(value.data), allocator)
}

// The JSON front end's conversion of the JSON the value stringifies to (the
// GeoJSON argument of "within" and "distance").
@(private = "file")
feature_value_to_geojson :: proc(
	value: ^Conversion_Traits,
	error: ^Convertible_Error,
	allocator: runtime.Allocator,
) -> (
	geo_json: geojson.Geo_Json,
	ok: bool,
) {
	json_ := value_to_json((^Feature_Value)(value.data), allocator)
	defer serde_json.value_destroy(&json_, allocator)
	return json_conversion_to_geojson(&json_, error, allocator)
}

// The JSON form of a value. A non-finite double has no JSON form and becomes
// `null`. Returns memory from `allocator`; free it with
// `serde_json.value_destroy`.
value_to_json :: proc(value: ^Feature_Value, allocator := context.allocator) -> serde_json.Value {
	switch &x in value {
	case Feature_Value_Null:
		return nil
	case bool:
		return x
	case u64:
		return x
	case i64:
		return serde_json.value_from_i64(x)
	case f64:
		return serde_json.value_from_f64(x)
	case string:
		return serde_json.value_from_str(x, allocator)
	case [dynamic]Feature_Value:
		array := make(serde_json.Array, 0, len(x), allocator)
		for &element in x {
			append(&array, value_to_json(&element, allocator))
		}
		return array
	case ^Value_Object:
		object := make(serde_json.Object, 0, sorted_map_len(x), allocator)
		it := sorted_map_iter(x)
		for key, member in sorted_map_iter_next(&it) {
			// The map has each key once, so no member replaces another.
			append(&object, serde_json.Member{strings.clone(key, allocator), value_to_json(member, allocator)})
		}
		return object
	}
	return nil
}

// A JSON number's value: the first of an unsigned integer, a signed one and
// a double that holds it.
@(private)
number_value :: proc(number: serde_json.Value) -> Feature_Value {
	if u, ok := serde_json.value_as_u64(number); ok {
		return u
	}
	if i, ok := serde_json.value_as_i64(number); ok {
		return i
	}
	d, _ := serde_json.value_as_f64(number)
	return d
}

// The value of a JSON value, arrays and objects included. A number is the
// first of an unsigned integer, a signed one and a double that holds it.
// Returns memory from `allocator`; free it with `feature_value_destroy`.
json_to_value :: proc(json_: ^serde_json.Value, allocator := context.allocator) -> Feature_Value {
	switch &x in json_ {
	case nil:
		return Feature_Value_Null{}
	case bool:
		return x
	case string:
		return strings.clone(x, allocator)
	case u64, i64, f64:
		return number_value(json_^)
	case serde_json.Array:
		array := make([dynamic]Feature_Value, 0, len(x), allocator)
		for &element in x {
			append(&array, json_to_value(&element, allocator))
		}
		return array
	case serde_json.Object:
		object := value_object_make(allocator)
		for &m in x {
			key, member := strings.clone(m.key, allocator), json_to_value(&m.value, allocator)
			if old, replaced := sorted_map_insert(&object, key, member); replaced {
				feature_value_destroy(&old, allocator)
			}
		}
		return feature_value_from_object(object, allocator)
	}
	return Feature_Value_Null{}
}
