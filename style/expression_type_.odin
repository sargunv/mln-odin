package mln_style

import "core:reflect"
import "core:strings"
import "mln:support"

// The type of an expression's value.
//
// An array type is behind a pointer that the `Type` owns: compare with
// `type_equal`, since `==` compares the pointer, and free with `type_destroy`.
// A tree of types is built from one allocator, which `type_clone` and
// `type_destroy` take. On the wire the pointer is the `Array` that it points
// at, read into memory from `context.allocator`.
// derive(Wire)
Type :: union #no_nil {
	Type_Null,
	Type_Number,
	Type_Boolean,
	Type_String,
	Type_Color,
	Type_Number_Array,
	Type_Color_Array,
	Type_Padding,
	Type_Projection_Definition,
	Type_Variable_Anchor_Offset_Collection,
	Type_Object,
	Type_Value,
	^Array, // Owned.
	Type_Collator,
	Type_Formatted,
	Type_Error,
	Type_Image,
}
Type_Null :: struct {}
Type_Number :: struct {}
Type_Boolean :: struct {}
Type_String :: struct {}
Type_Color :: struct {}
Type_Number_Array :: struct {}
Type_Color_Array :: struct {}
Type_Padding :: struct {}
Type_Projection_Definition :: struct {}
Type_Variable_Anchor_Offset_Collection :: struct {}
Type_Object :: struct {}
Type_Value :: struct {}
Type_Collator :: struct {}
Type_Formatted :: struct {}
Type_Error :: struct {}
Type_Image :: struct {}

// A deep copy of `t`. Returns memory from `allocator`; free it with
// `type_destroy`.
@(require_results)
type_clone :: proc(t: ^Type, allocator := context.allocator) -> Type {
	if a, ok := t.(^Array); ok {
		return type_from_array(array_clone(a, allocator), allocator)
	}
	return t^
}

// Frees an array type and its item type, which came from `allocator`.
type_destroy :: proc(t: ^Type, allocator := context.allocator) {
	if a, ok := t.(^Array); ok && a != nil {
		array_destroy(a, allocator)
		free(a, allocator)
	}
	t^ = {}
}

// Whether both are the same type, arrays by their item type and length.
@(require_results)
type_equal :: proc(a, b: ^Type) -> bool {
	if x, ok := a.(^Array); ok {
		y := b.(^Array) or_return
		return array_equal(x, y)
	}
	return a^ == b^
}

// Hashes the variant's index, then an array's fields.
type_hash :: proc(t: ^Type, h: ^support.Hasher) {
	support.hasher_write_u64(h, u64(reflect.get_union_variant_raw_tag(t^)))
	if a, ok := t.(^Array); ok {
		array_hash(a, h)
	}
}

// An array type: its items' type, and its length when it has a fixed one.
//
// Free it with `array_destroy`.
// derive(Wire)
Array :: struct {
	item_type: Type, // Owned.
	n:         Maybe(int),
}

// Returns memory from `allocator`; free it with `array_destroy`.
@(require_results)
array_clone :: proc(a: ^Array, allocator := context.allocator) -> Array {
	return Array{item_type = type_clone(&a.item_type, allocator), n = a.n}
}

// Frees the item type, which came from `allocator`.
array_destroy :: proc(a: ^Array, allocator := context.allocator) {
	type_destroy(&a.item_type, allocator)
	a^ = {}
}

@(require_results)
array_equal :: proc(a, b: ^Array) -> bool {
	return type_equal(&a.item_type, &b.item_type) && a.n == b.n
}

// Hashes the item type, then whether there is a length, then the length.
array_hash :: proc(a: ^Array, h: ^support.Hasher) {
	type_hash(&a.item_type, h)
	n, has_n := a.n.?
	support.hasher_write_u64(h, u64(has_n))
	if has_n {
		support.hasher_write_u64(h, u64(n))
	}
}

// The array type's name: `array<T, N>`, `array<T>`, or `array` for an
// array of values of any length. Returns memory from `allocator`.
@(private, require_results)
array_name :: proc(a: ^Array, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	if n, ok := a.n.?; ok {
		strings.write_string(&b, "array<")
		type_format(&b, &a.item_type)
		strings.write_string(&b, ", ")
		strings.write_int(&b, n)
		strings.write_string(&b, ">")
	} else if type_is(&a.item_type, Type_Value) {
		strings.write_string(&b, "array")
	} else {
		strings.write_string(&b, "array<")
		type_format(&b, &a.item_type)
		strings.write_string(&b, ">")
	}
	return strings.to_string(b)
}

// The type of the array `a`, of which it takes ownership. Returns memory from
// `allocator`; free it with `type_destroy`.
@(require_results)
type_from_array :: proc(a: Array, allocator := context.allocator) -> Type {
	return new_clone(a, allocator)
}

// An array of any length of `item_type`. Takes ownership of `item_type`;
// returns memory from `allocator`, free it with `type_destroy`.
@(require_results)
type_array :: proc(item_type: Type, allocator := context.allocator) -> Type {
	return type_from_array(Array{item_type = item_type}, allocator)
}

// An array of `n` items of `item_type`. Takes ownership of `item_type`;
// returns memory from `allocator`, free it with `type_destroy`.
@(require_results)
type_array_n :: proc(item_type: Type, n: int, allocator := context.allocator) -> Type {
	return type_from_array(Array{item_type = item_type, n = n}, allocator)
}

@(private, require_results)
type_is_array :: proc(t: ^Type) -> bool {
	_, ok := t.(^Array)
	return ok
}

// The array `t` is, or nil when it is not an array. Borrows from `t`.
@(private, require_results)
type_as_array :: proc(t: ^Type) -> ^Array {
	return t.(^Array) or_else nil
}

// The type's name in the style spec (`number`, `resolvedImage`,
// `array<string, 2>`). Returns memory from `allocator`.
@(private, require_results)
type_name :: proc(t: ^Type, allocator := context.allocator) -> string {
	name: string
	switch a in t {
	case Type_Null:
		name = "null"
	case Type_Number:
		name = "number"
	case Type_Boolean:
		name = "boolean"
	case Type_String:
		name = "string"
	case Type_Color:
		name = "color"
	case Type_Number_Array:
		name = "numberArray"
	case Type_Color_Array:
		name = "colorArray"
	case Type_Padding:
		name = "padding"
	case Type_Projection_Definition:
		name = "projectionDefinition"
	case Type_Variable_Anchor_Offset_Collection:
		name = "variableAnchorOffsetCollection"
	case Type_Object:
		name = "object"
	case Type_Value:
		name = "value"
	case ^Array:
		return array_name(a, allocator)
	case Type_Collator:
		name = "collator"
	case Type_Formatted:
		name = "formatted"
	case Type_Error:
		name = "error"
	case Type_Image:
		name = "resolvedImage"
	}
	return strings.clone(name, allocator)
}

// The type's name, as `type_name` gives it. Returns memory from `allocator`.
@(require_results)
type_to_string :: proc(t: ^Type, allocator := context.allocator) -> string {
	return type_name(t, allocator)
}

// Writes the type's name.
type_format :: proc(b: ^strings.Builder, t: ^Type) {
	strings.write_string(b, type_name(t, context.temp_allocator))
}

// A type that isn't a subtype of the type expected of it.
//
// nil is no mismatch. The data lives in temp memory; a keeper clones it with
// `type_mismatch_clone`.
@(private)
Type_Mismatch :: distinct ^Type_Mismatch_Data

// What a `Type_Mismatch` points at.
@(private)
Type_Mismatch_Data :: struct {
	expected: Type, // Owned.
	found:    Type, // Owned.
}

// A copy of `m` and its types. Returns memory from `allocator`; free it with
// `type_mismatch_destroy`.
@(private, require_results)
type_mismatch_clone :: proc(m: Type_Mismatch, allocator := context.allocator) -> Type_Mismatch {
	if m == nil {
		return nil
	}
	return Type_Mismatch(
		new_clone(
			Type_Mismatch_Data{expected = type_clone(&m.expected, allocator), found = type_clone(&m.found, allocator)},
			allocator,
		),
	)
}

// Frees a kept mismatch (a `type_mismatch_clone`) and its types, which came
// from `allocator`.
@(private)
type_mismatch_destroy :: proc(m: ^Type_Mismatch, allocator := context.allocator) {
	if m^ == nil {
		return
	}
	data := (^Type_Mismatch_Data)(m^)
	type_destroy(&data.expected, allocator)
	type_destroy(&data.found, allocator)
	free(data, allocator)
	m^ = nil
}

// Whether both are nil, or the expected and found types are equal.
@(private, require_results)
type_mismatch_equal :: proc(a, b: Type_Mismatch) -> bool {
	if a == nil || b == nil {
		return a == b
	}
	return type_equal(&a.expected, &b.expected) && type_equal(&a.found, &b.found)
}

// Writes `Expected <expected> but found <found> instead.`
@(private)
type_mismatch_format :: proc(b: ^strings.Builder, m: Type_Mismatch) {
	strings.write_string(b, "Expected ")
	type_format(b, &m.expected)
	strings.write_string(b, " but found ")
	type_format(b, &m.found)
	strings.write_string(b, " instead.")
}

// Whether `t` may stand where `expected` is expected: nil when it may, else
// the mismatch, in temp memory, naming both types whole. `Error` is a
// subtype of everything; `Value` holds every type but collators and
// variable anchor offset collections.
@(private, require_results)
check_subtype :: proc(expected, t: ^Type) -> Type_Mismatch {
	mismatch :: proc(expected, t: ^Type) -> Type_Mismatch {
		return Type_Mismatch(
			new_clone(
				Type_Mismatch_Data {
					expected = type_clone(expected, context.temp_allocator),
					found = type_clone(t, context.temp_allocator),
				},
				context.temp_allocator,
			),
		)
	}
	if type_is(t, Type_Error) {
		return nil
	}

	#partial switch expected_array in expected {
	case ^Array:
		actual_array, ok := t.(^Array)
		if !ok {
			return mismatch(expected, t)
		}
		if (actual_array.n != 0 || !type_is(&actual_array.item_type, Type_Value)) &&
		   check_subtype(&expected_array.item_type, &actual_array.item_type) != nil {
			return mismatch(expected, t)
		}
		if expected_array.n != nil && expected_array.n != actual_array.n {
			return mismatch(expected, t)
		}
	case Type_Value:
		switch actual_array in t {
		case Type_Null,
		     Type_Boolean,
		     Type_Number,
		     Type_String,
		     Type_Object,
		     Type_Color,
		     Type_Number_Array,
		     Type_Color_Array,
		     Type_Padding,
		     Type_Projection_Definition,
		     Type_Formatted,
		     Type_Image,
		     Type_Value,
		     Type_Error:
		case ^Array:
			if check_subtype(expected, &actual_array.item_type) != nil {
				return mismatch(expected, t)
			}
		case Type_Collator, Type_Variable_Anchor_Offset_Collection:
			return mismatch(expected, t)
		}
	case:
		if !type_equal(expected, t) {
			return mismatch(expected, t)
		}
	}
	return nil
}
