package mln_style

import "base:runtime"
import "core:strings"

import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

// A `Convertible` is a style value from any front end: a `serde_json.Value`, a
// borrowed JSON tree or a `Feature_Value`. It borrows the value, and what it
// gives of an array or object are views into that.

// The conversion error, which converters write through a pointer
// (`error: ^Convertible_Error`) when they fail. Free it with
// `convertible_error_destroy`; a converter sets the message with
// `convertible_error_set`, which frees the one it replaces.
Convertible_Error :: struct {
	message:   string, // Owned.
	// `message`'s; while it is zero, `message` is empty or borrowed.
	allocator: runtime.Allocator,
}

// An error whose message is a copy of `message`. Returns memory from
// `allocator`; free it with `convertible_error_destroy`.
convertible_error_make :: proc(message: string, allocator := context.allocator) -> Convertible_Error {
	if message == "" {
		return {}
	}
	return {message = strings.clone(message, allocator), allocator = allocator}
}

// Frees the message `e` has and gives it a copy of `message`, from `allocator`,
// for `convertible_error_destroy` to free.
@(private)
convertible_error_set :: proc(e: ^Convertible_Error, message: string, allocator := context.allocator) {
	// The copy comes first: `message` may be part of the message it replaces.
	replacement := convertible_error_make(message, allocator)
	convertible_error_destroy(e)
	e^ = replacement
}

// Returns memory from `allocator`; free it with `convertible_error_destroy`.
convertible_error_clone :: proc(e: Convertible_Error, allocator := context.allocator) -> Convertible_Error {
	return convertible_error_make(e.message, allocator)
}

// Frees the message.
convertible_error_destroy :: proc(e: ^Convertible_Error) {
	if e.allocator.procedure != nil {
		delete(e.message, e.allocator)
	}
	e^ = {}
}

// Whether the messages are equal.
convertible_error_equal :: proc(a, b: Convertible_Error) -> bool {
	return a.message == b.message
}

// A front end's value and the vtable of its operations, from
// `json_conversion_traits`, `value_conversion_traits` or
// `feature_value_conversion_traits`. `array_length` and `array_member` are
// meant for arrays, `object_member` and `members` for objects.
@(private)
Conversion_Traits :: struct {
	vtable: ^Conversion_Traits_VTable,
	// The front end's value (`^serde_json.Value`, `^Json` or
	// `^Feature_Value`). Borrowed: valid while that value lives.
	data:   rawptr,
}

@(private)
Conversion_Traits_VTable :: struct {
	// Whether the value is undefined or a JSON null.
	is_undefined:  proc(value: ^Conversion_Traits) -> bool,
	is_array:      proc(value: ^Conversion_Traits) -> bool,
	array_length:  proc(value: ^Conversion_Traits) -> int,
	array_member:  proc(value: ^Conversion_Traits, i: int) -> Convertible,
	is_object:     proc(value: ^Conversion_Traits) -> bool,
	object_member: proc(value: ^Conversion_Traits, name: string) -> (member: Convertible, ok: bool),
	// The members, each key once; nil: none, as the value is no object.
	members:       proc(value: ^Conversion_Traits) -> Convertible_Members_Cursor,
	to_bool:       proc(value: ^Conversion_Traits) -> (b: bool, ok: bool),
	// A JSON number, rounded to an `f32`.
	to_number:     proc(value: ^Conversion_Traits) -> (n: f32, ok: bool),
	to_double:     proc(value: ^Conversion_Traits) -> (d: f64, ok: bool),
	to_string:     proc(value: ^Conversion_Traits, allocator: runtime.Allocator) -> (s: string, ok: bool),
	// A null, boolean, number or string as a `Feature_Value`; numbers prefer
	// `u64`, then `i64`, then `f64`.
	to_value:      proc(value: ^Conversion_Traits, allocator: runtime.Allocator) -> (v: Feature_Value, ok: bool),
	// The whole value, arrays and objects included, as a `Feature_Value`,
	// undefined as `Feature_Value_Null`.
	clone_value:   proc(value: ^Conversion_Traits, allocator: runtime.Allocator) -> Feature_Value,
	// Converts the value to GeoJSON, or says why it can't be in `error`. nil:
	// the front end has no GeoJSON conversion, which
	// `convertible_to_geojson` reports as an error.
	to_geojson:    proc(
		value: ^Conversion_Traits,
		error: ^Convertible_Error,
		allocator: runtime.Allocator,
	) -> (
		geo_json: geojson.Geo_Json,
		ok: bool,
	),
}

// A type-erased, read-only view of a JSON-like value. Build one with
// `convertible_from_t`; it borrows the value, which must outlive it.
Convertible :: struct {
	value: Conversion_Traits, // Borrowed: valid while the front end's value lives.
}

@(require_results)
convertible_is_undefined :: proc(c_: ^Convertible) -> bool {
	return c_.value.vtable.is_undefined(&c_.value)
}

@(require_results)
convertible_is_array :: proc(c_: ^Convertible) -> bool {
	return c_.value.vtable.is_array(&c_.value)
}

@(require_results)
convertible_array_length :: proc(c_: ^Convertible) -> int {
	return c_.value.vtable.array_length(&c_.value)
}

// The result borrows what `c` borrows.
@(require_results)
convertible_array_member :: proc(c_: ^Convertible, i: int) -> Convertible {
	return c_.value.vtable.array_member(&c_.value, i)
}

@(require_results)
convertible_is_object :: proc(c_: ^Convertible) -> bool {
	return c_.value.vtable.is_object(&c_.value)
}

// The result borrows what `c` borrows.
@(require_results)
convertible_object_member :: proc(c_: ^Convertible, name: string) -> (member: Convertible, ok: bool) {
	return c_.value.vtable.object_member(&c_.value, name)
}

// The members of an object: iterate with `convertible_members_next`.
Convertible_Members :: struct {
	cursor: Convertible_Members_Cursor,
	member: Convertible, // The value that `convertible_members_next` last gave.
}

// The place in the members of each front end's object.
@(private)
Convertible_Members_Cursor :: union {
	Members_Iter, // A `Json`'s.
	[]serde_json.Member, // A `serde_json.Value`'s: those that are left.
	Sorted_Map_Iter(string, Feature_Value), // A `Feature_Value`'s.
}

// The members of an object, each key once; none for any other value. Borrows
// what `c_` borrows.
@(require_results)
convertible_members :: proc(c_: ^Convertible) -> Convertible_Members {
	return {cursor = c_.value.vtable.members(&c_.value)}
}

// The next member's name, which borrows the object, and its value, which is
// valid until the next call; `ok = false` after the last.
convertible_members_next :: proc(it: ^Convertible_Members) -> (name: string, value: ^Convertible, ok: bool) {
	switch &cursor in it.cursor {
	case Members_Iter:
		member: ^Json
		name, member = members_next(&cursor) or_return
		it.member = convertible_from_t(member)
	case []serde_json.Member:
		if len(cursor) == 0 {
			return
		}
		name = cursor[0].key
		it.member = convertible_from_t(&cursor[0].value)
		cursor = cursor[1:]
	case Sorted_Map_Iter(string, Feature_Value):
		member: ^Feature_Value
		name, member = sorted_map_iter_next(&cursor) or_return
		it.member = convertible_from_t(member)
	case:
		return
	}
	return name, &it.member, true
}

@(require_results)
convertible_to_bool :: proc(c_: ^Convertible) -> (b: bool, ok: bool) {
	return c_.value.vtable.to_bool(&c_.value)
}

@(require_results)
convertible_to_number :: proc(c_: ^Convertible) -> (n: f32, ok: bool) {
	return c_.value.vtable.to_number(&c_.value)
}

@(require_results)
convertible_to_double :: proc(c_: ^Convertible) -> (d: f64, ok: bool) {
	return c_.value.vtable.to_double(&c_.value)
}

// Returns memory from `allocator`; free it with `delete`.
@(require_results)
convertible_to_string :: proc(c_: ^Convertible, allocator := context.allocator) -> (s: string, ok: bool) {
	return c_.value.vtable.to_string(&c_.value, allocator)
}

// Returns memory from `allocator`; free it with `feature_value_destroy`.
@(require_results)
convertible_to_value :: proc(c_: ^Convertible, allocator := context.allocator) -> (v: Feature_Value, ok: bool) {
	return c_.value.vtable.to_value(&c_.value, allocator)
}

// The whole value, arrays and objects included, as a `Feature_Value`,
// undefined as null. Returns memory from `allocator`; free it with
// `feature_value_destroy`.
@(require_results)
convertible_clone_value :: proc(c_: ^Convertible, allocator := context.allocator) -> Feature_Value {
	return c_.value.vtable.clone_value(&c_.value, allocator)
}

// Converts the value to GeoJSON, or says why it can't be in `error`. Returns
// memory from `allocator`; free it with `geojson.geo_json_destroy`.
convertible_to_geojson :: proc(
	c_: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	geo_json: geojson.Geo_Json,
	ok: bool,
) {
	if c_.value.vtable.to_geojson == nil {
		convertible_error_set(error, "GeoJSON conversion is not supported by this value type")
		return
	}
	return c_.value.vtable.to_geojson(&c_.value, error, allocator)
}

// A view of `value` through its front end: that of `serde_json.Value`, of
// `Json` (the style parser's borrowed tree) or of `Feature_Value`. The result
// borrows `value`.
convertible_from_t :: proc(value: ^$T) -> Convertible where T == serde_json.Value || T == Json || T == Feature_Value {
	when T == serde_json.Value {
		return {value = value_conversion_traits(value)}
	} else when T == Json {
		return {value = json_conversion_traits(value)}
	} else {
		return {value = feature_value_conversion_traits(value)}
	}
}

// `v`'s front end's GeoJSON conversion, as `convertible_to_geojson`. Returns
// memory from `allocator`; free it with `geojson.geo_json_destroy`.
conversion_convertible_to_geojson :: proc(
	v: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	geo_json: geojson.Geo_Json,
	ok: bool,
) {
	return convertible_to_geojson(v, error, allocator)
}
