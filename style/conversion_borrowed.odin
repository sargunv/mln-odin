package mln_style

import "base:runtime"
import "core:strings"

import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

// The front end over the tree of a `serde_json.Document`, which the style
// parser reads a style's text into. A string that needs no unescaping borrows
// from the text, and an object is a `[dynamic]` of its members in document
// order, so building the tree allocates little and hashes nothing.
//
// An object can name a key twice. It reads as `JSON.parse` reads it: each key
// once, at its first member's position, with its last member's value.

// A node of a `serde_json.Document`'s tree. It is `serde_json.Value` under a
// name of its own so that `convertible_from_t` picks this front end for it;
// cast a document's `^serde_json.Value` to `^Json` (`(^Json)(&doc.root)`).
@(private)
Json :: distinct serde_json.Value

// What a member past the end of an array reads as, as in the other front
// ends. Convertibles take its address.
@(private = "file", rodata)
null: Json

// The value of `object`'s member `key`; of members with that key, the last.
// The result borrows `object`; nil when it has no member `key`.
@(private, require_results)
borrowed_member :: proc(object: ^serde_json.Object, key: string) -> ^Json {
	return (^Json)(serde_json.object_member(object, key))
}

// The members of `object` in document order, each key once: at its first
// member's position, with its last member's value. The cursor borrows
// `object`; when a key repeats, its deduplicated list lives in temp memory.
@(private)
members :: proc(object: ^serde_json.Object) -> Members_Iter {
	if !has_duplicate_keys(object) {
		return {unique = object[:]}
	}
	seen := make(map[string]struct{}, context.temp_allocator)
	deduplicated := make([dynamic]Members_Iter_Deduplicated, context.temp_allocator)
	for m in object {
		if m.key in seen {
			continue
		}
		seen[m.key] = {}
		append(&deduplicated, Members_Iter_Deduplicated{m.key, borrowed_member(object, m.key)})
	}
	return {deduplicated = deduplicated}
}

// The cursor of `members`.
@(private)
Members_Iter :: struct {
	// `object`'s members when no key repeats, else nil. Borrowed: valid while
	// the object lives.
	unique:       []serde_json.Member,
	// `object`'s members, each key once, when a key repeats. Temp memory; the
	// names and values borrow the object.
	deduplicated: [dynamic]Members_Iter_Deduplicated,
	index:        int,
}

// One member of `Members_Iter.deduplicated`: its name and value.
@(private = "file")
Members_Iter_Deduplicated :: struct {
	name: string, // Borrowed: valid while the object lives.
	json: ^Json, // Borrowed: valid while the object lives.
}

// The next member's name and value, which borrow the object.
@(private)
members_next :: proc(it: ^Members_Iter) -> (name: string, value: ^Json, ok: bool) {
	i := it.index
	if i < len(it.unique) {
		it.index += 1
		return it.unique[i].key, (^Json)(&it.unique[i].value), true
	}
	if i < len(it.deduplicated) {
		it.index += 1
		return it.deduplicated[i].name, it.deduplicated[i].json, true
	}
	return
}

@(private = "file")
has_duplicate_keys :: proc(object: ^serde_json.Object) -> bool {
	entries := object[:]
	// Comparing each pair is faster than hashing for the small objects of a
	// style.
	if len(entries) <= 16 {
		for m, i in entries {
			for earlier in entries[:i] {
				if earlier.key == m.key {
					return true
				}
			}
		}
		return false
	}
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	seen := make(map[string]struct{}, len(entries), context.temp_allocator)
	for m in entries {
		if m.key in seen {
			return true
		}
		seen[m.key] = {}
	}
	return false
}

// The operations of `json_`, which the result borrows, for
// `convertible_from_t`.
@(private)
json_conversion_traits :: proc(json_: ^Json) -> Conversion_Traits {
	return {vtable = &conversion_traits_vtable, data = json_}
}

@(private = "file", rodata)
conversion_traits_vtable := Conversion_Traits_VTable {
	is_undefined  = json_is_undefined,
	is_array      = json_is_array,
	array_length  = json_array_length,
	array_member  = json_array_member,
	is_object     = json_is_object,
	object_member = json_object_member,
	members       = json_members,
	to_bool       = json_to_bool,
	to_number     = json_to_number,
	to_double     = json_to_double,
	to_string     = json_to_string,
	to_value      = json_to_value,
	clone_value   = json_clone_value,
	to_geojson    = json_to_geojson,
}

@(private = "file")
json_is_undefined :: proc(value: ^Conversion_Traits) -> bool {
	return serde_json.value_is_null((^serde_json.Value)(value.data)^)
}

@(private = "file")
json_is_array :: proc(value: ^Conversion_Traits) -> bool {
	return serde_json.value_is_array((^serde_json.Value)(value.data)^)
}

@(private = "file")
json_array_length :: proc(value: ^Conversion_Traits) -> int {
	array, _ := (^Json)(value.data).(serde_json.Array)
	return len(array)
}

@(private = "file")
json_array_member :: proc(value: ^Conversion_Traits, i: int) -> Convertible {
	array, ok := &(^Json)(value.data).(serde_json.Array)
	if !ok || i < 0 || i >= len(array) {
		return convertible_from_t(&null)
	}
	return convertible_from_t((^Json)(&array[i]))
}

@(private = "file")
json_is_object :: proc(value: ^Conversion_Traits) -> bool {
	return serde_json.value_is_object((^serde_json.Value)(value.data)^)
}

@(private = "file")
json_object_member :: proc(value: ^Conversion_Traits, name: string) -> (member: Convertible, ok: bool) {
	object, is_object := &(^Json)(value.data).(serde_json.Object)
	if !is_object {
		return
	}
	found := borrowed_member(object, name)
	if found == nil {
		return
	}
	return convertible_from_t(found), true
}

@(private = "file")
json_members :: proc(value: ^Conversion_Traits) -> Convertible_Members_Cursor {
	object, ok := &(^Json)(value.data).(serde_json.Object)
	if !ok {
		return nil
	}
	return members(object)
}

@(private = "file")
json_to_bool :: proc(value: ^Conversion_Traits) -> (b: bool, ok: bool) {
	return serde_json.value_as_bool((^serde_json.Value)(value.data)^)
}

@(private = "file")
json_to_number :: proc(value: ^Conversion_Traits) -> (n: f32, ok: bool) {
	d := serde_json.value_as_f64((^serde_json.Value)(value.data)^) or_return
	return f32(d), true
}

@(private = "file")
json_to_double :: proc(value: ^Conversion_Traits) -> (d: f64, ok: bool) {
	return serde_json.value_as_f64((^serde_json.Value)(value.data)^)
}

@(private = "file")
json_to_string :: proc(value: ^Conversion_Traits, allocator: runtime.Allocator) -> (s: string, ok: bool) {
	text := serde_json.value_as_str((^serde_json.Value)(value.data)^) or_return
	return strings.clone(text, allocator), true
}

@(private = "file")
json_to_value :: proc(value: ^Conversion_Traits, allocator: runtime.Allocator) -> (v: Feature_Value, ok: bool) {
	json_ := (^Json)(value.data)
	switch x in json_ {
	case nil:
		return Feature_Value_Null{}, true
	case bool:
		return x, true
	case string:
		return strings.clone(x, allocator), true
	case u64, i64, f64:
		return number_value(serde_json.Value(json_^)), true
	case serde_json.Array, serde_json.Object:
	}
	return
}

@(private = "file")
json_clone_value :: proc(value: ^Conversion_Traits, allocator: runtime.Allocator) -> Feature_Value {
	return borrowed_json_to_value((^Json)(value.data), allocator)
}

// The `serde_json` front end's conversion, of an owned copy.
@(private = "file")
json_to_geojson :: proc(
	value: ^Conversion_Traits,
	error: ^Convertible_Error,
	allocator: runtime.Allocator,
) -> (
	geo_json: geojson.Geo_Json,
	ok: bool,
) {
	json_ := value_from_json((^Json)(value.data), allocator)
	defer serde_json.value_destroy(&json_, allocator)
	return json_conversion_to_geojson(&json_, error, allocator)
}

// A copy of `json_` whose objects name each key once, at its first member's
// position, with its last member's value. Returns memory from `allocator`; free
// it with `serde_json.value_destroy`.
@(private = "file")
value_from_json :: proc(json_: ^Json, allocator: runtime.Allocator) -> serde_json.Value {
	switch &x in json_ {
	case nil:
		return nil
	case bool:
		return x
	case u64:
		return x
	case i64:
		return x
	case f64:
		return x
	case string:
		return serde_json.value_from_str(x, allocator)
	case serde_json.Array:
		array := make(serde_json.Array, 0, len(x), allocator)
		for &element in x {
			append(&array, value_from_json((^Json)(&element), allocator))
		}
		return array
	case serde_json.Object:
		object := make(serde_json.Object, 0, len(x), allocator)
		it := members(&x)
		for key, member in members_next(&it) {
			append(&object, serde_json.Member{strings.clone(key, allocator), value_from_json(member, allocator)})
		}
		return object
	}
	return nil
}

// The value of a JSON value, arrays and objects included, as `json_to_value`
// reads `serde_json`'s. Returns memory from `allocator`; free it with
// `feature_value_destroy`.
@(private, require_results)
borrowed_json_to_value :: proc(json_: ^Json, allocator := context.allocator) -> Feature_Value {
	switch &x in json_ {
	case nil:
		return Feature_Value_Null{}
	case bool:
		return x
	case string:
		return strings.clone(x, allocator)
	case u64, i64, f64:
		return number_value(serde_json.Value(json_^))
	case serde_json.Array:
		array := make([dynamic]Feature_Value, 0, len(x), allocator)
		for &element in x {
			append(&array, borrowed_json_to_value((^Json)(&element), allocator))
		}
		return array
	case serde_json.Object:
		object := value_object_make(allocator)
		it := members(&x)
		for key, member in members_next(&it) {
			// `members` names each key once, so this replaces nothing.
			_, _ = sorted_map_insert(&object, strings.clone(key, allocator), borrowed_json_to_value(member, allocator))
		}
		return feature_value_from_object(object, allocator)
	}
	return Feature_Value_Null{}
}
