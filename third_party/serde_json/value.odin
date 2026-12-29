// Package serde_json reads and writes JSON, with the results, the error texts
// and the float text of the serde_json crate 1.0.157 and the messages of serde
// 1.0.229 (MIT or Apache-2.0).
//
// `from_str` reads a text into a `Value`, `document_parse` into a `Document`,
// which borrows its strings from the text as the serde_json_borrow crate 0.9.0
// does. `to_string` and `write` write a `Value`. The readers of read.odin read
// into a caller's own types, and a `Serializer` writes them.
package mln_third_party_serde_json

import "base:runtime"
import "core:strings"
import "mln:support"

// A JSON value; nil is JSON null. A number is one of three variants: `u64` for
// an integer from 0 up, `i64` for a negative integer, and `f64` for any other
// number, which is always finite (`value_from_f64` turns NaN and infinities
// into null).
//
// A tree owns its strings, arrays and objects, all from one allocator, which
// `value_destroy` and `value_clone` take; a `Document`'s tree is the exception
// (document.odin).
Value :: union {
	bool,
	u64,
	i64,
	f64,
	string,
	Array,
	Object,
}

// A number as it is read, which `number_value` makes a `Value`.
Number :: union #no_nil {
	u64, // from 0 up
	i64, // negative
	f64, // any other, always finite
}

// A JSON array.
Array :: distinct [dynamic]Value

// One member of a JSON object.
Member :: struct {
	key:   string,
	value: Value,
}

// A JSON object: its members in insertion (document) order. The procs of
// map.odin keep each key once; a `Document` keeps every member as written.
Object :: distinct [dynamic]Member

// Frees everything `v` owns, which came from `allocator`, and leaves null.
// Never call it on a `Document`'s tree.
value_destroy :: proc(v: ^Value, allocator := context.allocator) {
	switch &x in v {
	case bool, u64, i64, f64:
	case string:
		delete(x, allocator)
	case Array:
		support.destroy_all(x[:], value_destroy, allocator)
		delete(x)
	case Object:
		object_destroy(&x, allocator)
	}
	v^ = nil
}

// A deep copy of `v` from `allocator`. Returns memory from `allocator`; free
// it with `value_destroy`.
value_clone :: proc(v: Value, allocator := context.allocator) -> Value {
	switch x in v {
	case bool, u64, i64, f64:
		return x
	case string:
		return strings.clone(x, allocator)
	case Array:
		array := make(Array, len(x), len(x), allocator)
		for element, i in x {
			array[i] = value_clone(element, allocator)
		}
		return array
	case Object:
		object := make(Object, len(x), len(x), allocator)
		for m, i in x {
			object[i] = Member{strings.clone(m.key, allocator), value_clone(m.value, allocator)}
		}
		return object
	}
	return nil
}

// Numbers are equal when both are the same kind of number (unsigned, negative
// or float) with the same value, objects when they have the same keys with
// equal values, in any order.
value_equal :: proc(a, b: Value) -> bool {
	switch x in a {
	case nil:
		return b == nil
	case bool:
		y, ok := b.(bool)
		return ok && x == y
	case u64, i64, f64:
		return number_equal(a, b)
	case string:
		y, ok := b.(string)
		return ok && x == y
	case Array:
		y, ok := b.(Array)
		if !ok || len(x) != len(y) {
			return false
		}
		for element, i in x {
			if !value_equal(element, y[i]) {
				return false
			}
		}
		return true
	case Object:
		y, ok := b.(Object)
		if !ok || len(x) != len(y) {
			return false
		}
		for m in x {
			other, found := object_get(y, m.key)
			if !found || !value_equal(m.value, other) {
				return false
			}
		}
		return true
	}
	return false
}

// A non-negative `i64` is read as the `u64` that the reader would have made of
// it.
@(private = "file")
number_equal :: proc(a, b: Value) -> bool {
	normal :: proc(v: Value) -> Value {
		if i, ok := v.(i64); ok && i >= 0 {
			return u64(i)
		}
		return v
	}
	x_, y_ := normal(a), normal(b)
	switch x in x_ {
	case u64:
		y, ok := y_.(u64)
		return ok && x == y
	case i64:
		y, ok := y_.(i64)
		return ok && x == y
	case f64:
		y, ok := y_.(f64)
		return ok && x == y
	case nil, bool, string, Array, Object:
	}
	return false
}

// Whether `v` is null.
value_is_null :: proc(v: Value) -> bool {
	return v == nil
}

// Whether `v` is a number of any kind.
value_is_number :: proc(v: Value) -> bool {
	switch _ in v {
	case u64, i64, f64:
		return true
	case nil, bool, string, Array, Object:
	}
	return false
}

// Whether `v` is a string.
value_is_string :: proc(v: Value) -> bool {
	_, ok := v.(string)
	return ok
}

// Whether `v` is an array.
value_is_array :: proc(v: Value) -> bool {
	_, ok := v.(Array)
	return ok
}

// Whether `v` is an object.
value_is_object :: proc(v: Value) -> bool {
	_, ok := v.(Object)
	return ok
}

// Whether `v` is an integer that fits an `i64`.
value_is_i64 :: proc(v: Value) -> bool {
	_, ok := value_as_i64(v)
	return ok
}

// Whether `v` is an integer from 0 up.
value_is_u64 :: proc(v: Value) -> bool {
	_, ok := value_as_u64(v)
	return ok
}

// Whether `v` is a number that is not an integer (or an integer too large
// for `u64` and `i64`, which the reader reads as a float).
value_is_f64 :: proc(v: Value) -> bool {
	_, ok := v.(f64)
	return ok
}

// `v`'s boolean.
value_as_bool :: proc(v: Value) -> (b: bool, ok: bool) {
	return v.(bool)
}

// `v`'s string. Result borrows `v`.
value_as_str :: proc(v: Value) -> (s: string, ok: bool) {
	return v.(string)
}

// `v` as an `i64`, when it is an integer that fits one.
value_as_i64 :: proc(v: Value) -> (i: i64, ok: bool) {
	switch x in v {
	case u64:
		if x <= u64(max(i64)) {
			return i64(x), true
		}
	case i64:
		return x, true
	case nil, bool, f64, string, Array, Object:
	}
	return 0, false
}

// `v` as a `u64`, when it is an integer from 0 up.
value_as_u64 :: proc(v: Value) -> (u: u64, ok: bool) {
	switch x in v {
	case u64:
		return x, true
	case i64:
		if x >= 0 {
			return u64(x), true
		}
	case nil, bool, f64, string, Array, Object:
	}
	return 0, false
}

// `v` as an `f64`, when it is a number; a large integer rounds to the
// nearest `f64`.
value_as_f64 :: proc(v: Value) -> (f: f64, ok: bool) {
	switch x in v {
	case u64:
		return f64(x), true
	case i64:
		return f64(x), true
	case f64:
		return x, true
	case nil, bool, string, Array, Object:
	}
	return 0, false
}

// The member `key` of `v` when `v` is an object (of members named twice, the
// last). Result borrows `v`.
value_get :: proc(v: Value, key: string) -> (member: Value, ok: bool) {
	object := v.(Object) or_return
	return object_get(object, key)
}

// The member `key` of the object `v` points at, for changing it in place, or
// nil. Result borrows `v` until the object changes.
value_member :: proc(v: ^Value, key: string) -> ^Value {
	object, ok := &v.(Object)
	if !ok {
		return nil
	}
	return object_member(object, key)
}

// Element `index` of `v` when `v` is an array. Result borrows `v`.
value_get_index :: proc(v: Value, index: int) -> (element: Value, ok: bool) {
	array := v.(Array) or_return
	if index < 0 || index >= len(array) {
		return nil, false
	}
	return array[index], true
}

// The member `key` of an object, or null. Result borrows `v`.
value_index :: proc(v: Value, key: string) -> Value {
	member, _ := value_get(v, key)
	return member
}

// Element `index` of an array, or null. Result borrows `v`.
value_index_array :: proc(v: Value, index: int) -> Value {
	element, _ := value_get_index(v, index)
	return element
}

// Takes `v`'s value out, leaving null.
value_take :: proc(v: ^Value) -> Value {
	taken := v^
	v^ = nil
	return taken
}

// What `v` is, for the errors of a reader that refuses it. Result borrows `v`.
value_unexpected :: proc(v: Value) -> Unexpected {
	switch x in v {
	case nil:
		return Unexpected_Unit{}
	case bool:
		return x
	case u64:
		return x
	case i64:
		return x
	case f64:
		return x
	case string:
		return Unexpected_Str(x)
	case Array:
		return Unexpected_Seq{}
	case Object:
		return Unexpected_Map{}
	}
	return Unexpected_Unit{}
}

number_value :: proc(n: Number) -> Value {
	switch x in n {
	case u64:
		return x
	case i64:
		return x
	case f64:
		return x
	}
	return nil
}

// Rounded to the nearest `f64`.
number_as_f64 :: proc(n: Number) -> f64 {
	switch x in n {
	case u64:
		return f64(x)
	case i64:
		return f64(x)
	case f64:
		return x
	}
	return 0
}

// The number, or null when it is NaN or infinite.
value_from_f64 :: proc(f: f64) -> Value {
	if f - f != 0 {
		return nil
	}
	return f
}

// The number widened to `f64` (so `0.1` writes as `0.10000000149011612`), or
// null when it is NaN or infinite.
value_from_f32 :: proc(f: f32) -> Value {
	return value_from_f64(f64(f))
}

// A number from 0 up is the `u64` variant.
value_from_i64 :: proc(i: i64) -> Value {
	if i >= 0 {
		return u64(i)
	}
	return i
}

// A copy of `s`. Returns memory from `allocator`.
value_from_str :: proc(s: string, allocator := context.allocator) -> Value {
	return strings.clone(s, allocator)
}

// Writes `v` as JSON: compact, or pretty with two-space indents.
value_format :: proc(b: ^strings.Builder, v: Value, pretty := false) {
	s := Serializer {
		b      = b,
		pretty = pretty,
	}
	serializer_value(&s, v)
}

// An object of `members`, in order; a key named twice keeps its first position
// and its last value. Copies each key and each string value; takes ownership of
// the arrays and objects among the values. Returns memory from `allocator`;
// free it with `value_destroy`.
//
//	serde_json.json_object({"type", "Feature"}, {"id", u64(1)}, {"tags", serde_json.json_array("a", "b")})
json_object :: proc(members: ..Member, allocator := context.allocator) -> Value {
	object := make(Object, 0, len(members), allocator)
	for m in members {
		object_insert(&object, strings.clone(m.key, allocator), copy_string_value(m.value, allocator))
	}
	return object
}

// An array of `elements`, in order. Copies each string element; takes ownership
// of the arrays and objects among them. Returns memory from `allocator`; free
// it with `value_destroy`.
json_array :: proc(elements: ..Value, allocator := context.allocator) -> Value {
	array := make(Array, len(elements), len(elements), allocator)
	for element, i in elements {
		array[i] = copy_string_value(element, allocator)
	}
	return array
}

@(private = "file")
copy_string_value :: proc(v: Value, allocator: runtime.Allocator) -> Value {
	if s, ok := v.(string); ok {
		return strings.clone(s, allocator)
	}
	return v
}
