package mln_style

import "base:runtime"
import "core:strings"
import "mln:support"

// A JSON-like value that, unlike serde_json.Value, distinguishes
// u64/i64/f64: the expression and conversion code depends on that
// distinction.

// A feature property's or a style value's JSON-like value.
//
// A tree owns its strings, arrays and objects, all from one allocator: free it
// with `feature_value_destroy`.
// derive(Wire)
Feature_Value :: union #no_nil {
	Feature_Value_Null,
	bool,
	u64,
	i64,
	f64,
	string,
	[dynamic]Feature_Value,
	^Value_Object, // Owned. Never nil. A box, as each value has the size of the largest variant.
}

Feature_Value_Null :: struct {}

// An object's members, iterated in key order, so that serializing one is
// deterministic.
//
// A map that `value_object_make` makes owns its keys and values.
Value_Object :: Sorted_Map(string, Feature_Value)

// A `Feature_Value` that borrows its string, array or object from the
// feature or map that holds it.
//
// The string, array and object are borrowed: valid while the value they came
// from lives unchanged.
Value_Ref :: union #no_nil {
	Value_Ref_Null,
	bool,
	u64,
	i64,
	f64,
	string,
	[]Feature_Value,
	^Value_Object,
}

Value_Ref_Null :: struct {}

// Borrows `value`'s string, array or object.
@(require_results)
value_ref_from_value :: proc(value: ^Feature_Value) -> Value_Ref {
	switch &v in value {
	case Feature_Value_Null:
		return Value_Ref_Null{}
	case bool:
		return v
	case u64:
		return v
	case i64:
		return v
	case f64:
		return v
	case string:
		return v
	case [dynamic]Feature_Value:
		return v[:]
	case ^Value_Object:
		return v
	}
	return {}
}

// A copy of what `value` borrows. Returns memory from `allocator`; free it with
// `feature_value_destroy`.
@(require_results)
feature_value_from_value_ref :: proc(value: Value_Ref, allocator := context.allocator) -> Feature_Value {
	switch v in value {
	case Value_Ref_Null:
		return Feature_Value_Null{}
	case bool:
		return v
	case u64:
		return v
	case i64:
		return v
	case f64:
		return v
	case string:
		return strings.clone(v, allocator)
	case []Feature_Value:
		return array_clone(v, allocator)
	case ^Value_Object:
		return feature_value_from_object(value_object_clone(v, allocator), allocator)
	}
	return {}
}

// A string value of a copy of `v`. To give a string away instead, convert it:
// `Feature_Value(s)`. Returns memory from `allocator`; free it with
// `feature_value_destroy`.
@(require_results)
feature_value_from_string :: proc(v: string, allocator := context.allocator) -> Feature_Value {
	return strings.clone(v, allocator)
}

// The value of `object`, which it takes ownership of and whose memory came from
// `allocator`. Free it with `feature_value_destroy`.
@(require_results)
feature_value_from_object :: proc(object: Value_Object, allocator := context.allocator) -> Feature_Value {
	return new_clone(object, allocator)
}

// The object that `value` is, for the caller to free with `sorted_map_destroy`;
// not ok, and `value` the caller's still, when it is something else. Takes
// ownership of `value`, whose memory came from `allocator`.
@(require_results)
feature_value_into_object :: proc(
	value: Feature_Value,
	allocator := context.allocator,
) -> (
	object: Value_Object,
	ok: bool,
) {
	box := value.(^Value_Object) or_return
	defer free(box, allocator)
	return box^, true
}

// A deep copy of `v`. Returns memory from `allocator`; free it with
// `feature_value_destroy`.
@(require_results)
feature_value_clone :: proc(v: ^Feature_Value, allocator := context.allocator) -> Feature_Value {
	switch &x in v {
	case Feature_Value_Null, bool, u64, i64, f64:
		return v^
	case string:
		return strings.clone(x, allocator)
	case [dynamic]Feature_Value:
		return array_clone(x[:], allocator)
	case ^Value_Object:
		return feature_value_from_object(value_object_clone(x, allocator), allocator)
	}
	return {}
}

// A deep copy of `values`, from `allocator`.
@(private = "file")
array_clone :: proc(values: []Feature_Value, allocator: runtime.Allocator) -> [dynamic]Feature_Value {
	array := make([dynamic]Feature_Value, 0, len(values), allocator)
	for &value in values {
		append(&array, feature_value_clone(&value, allocator))
	}
	return array
}

// A deep copy of `object`, from `allocator`. It owns its keys and values,
// whether or not `object` does.
@(require_results)
value_object_clone :: proc(object: ^Value_Object, allocator: runtime.Allocator) -> Value_Object {
	copied := sorted_map_clone(object, value_object_clone_key, value_object_clone_value, allocator)
	copied.destroy_k = value_object_destroy_key
	copied.destroy_v = value_object_destroy_value
	return copied
}

// Frees the object's keys and values, which came from `allocator`, also those of
// a map without destroy procs, as one read from the wire.
value_object_destroy :: proc(object: ^Value_Object, allocator := context.allocator) {
	object.destroy_k = value_object_destroy_key
	object.destroy_v = value_object_destroy_value
	sorted_map_destroy(object, allocator)
}

// Frees what `v` owns, which came from `allocator`. Nil is allowed.
feature_value_destroy :: proc(v: ^Feature_Value, allocator := context.allocator) {
	if v == nil {
		return
	}
	switch &x in v {
	case Feature_Value_Null, bool, u64, i64, f64:
	case string:
		delete(x, allocator)
	case [dynamic]Feature_Value:
		support.destroy_list(&x, feature_value_destroy, allocator)
	case ^Value_Object:
		value_object_destroy(x, allocator)
		free(x, allocator)
	}
	v^ = Feature_Value_Null{}
}

// Whether both are the same variant with equal contents. Numbers of different
// kinds are unequal, and so is NaN to itself.
@(require_results)
feature_value_equal :: proc(a, b: ^Feature_Value) -> bool {
	switch &x in a {
	case Feature_Value_Null:
		_, ok := b.(Feature_Value_Null)
		return ok
	case bool:
		y, ok := b.(bool)
		return ok && x == y
	case u64:
		y, ok := b.(u64)
		return ok && x == y
	case i64:
		y, ok := b.(i64)
		return ok && x == y
	case f64:
		y, ok := b.(f64)
		return ok && x == y
	case string:
		y, ok := b.(string)
		return ok && x == y
	case [dynamic]Feature_Value:
		y, ok := &b.([dynamic]Feature_Value)
		if !ok || len(x) != len(y) {
			return false
		}
		for &element, i in x {
			feature_value_equal(&element, &y[i]) or_return
		}
		return true
	case ^Value_Object:
		y, ok := b.(^Value_Object)
		return ok && sorted_map_equal(x, y, feature_value_equal)
	}
	return false
}

// An empty object, from `allocator`. It owns the keys and values that go into
// it, which must come from `allocator` too; free it with `sorted_map_destroy`.
@(require_results)
value_object_make :: proc(allocator := context.allocator) -> Value_Object {
	return sorted_map_make(
		string,
		Feature_Value,
		value_object_destroy_key,
		value_object_destroy_value,
		allocator = allocator,
	)
}

// The `destroy_k` of a `Value_Object`: frees a key.
value_object_destroy_key :: proc(key: ^string) {
	delete(key^)
}

// The `destroy_v` of a `Value_Object`: frees a value.
value_object_destroy_value :: proc(value: ^Feature_Value) {
	feature_value_destroy(value)
}

// The `clone_k` of a `Value_Object` for `sorted_map_clone`.
value_object_clone_key :: proc(key: ^string, allocator: runtime.Allocator) -> string {
	return strings.clone(key^, allocator)
}

// The `clone_v` of a `Value_Object` for `sorted_map_clone`.
value_object_clone_value :: proc(value: ^Feature_Value, allocator: runtime.Allocator) -> Feature_Value {
	return feature_value_clone(value, allocator)
}
