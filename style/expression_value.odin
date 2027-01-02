package mln_style

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "mln:support"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// An expression value.
//
// A value tree owns its strings, arrays, objects and the heap parts of its
// other variants, all from one allocator, which `expression_value_clone` and
// `expression_value_destroy` take. The zero value is null. A collator has no
// wire form.
// derive(Wire)
Expression_Value :: union #no_nil {
	Expression_Value_Null,
	bool,
	f64,
	string,
	Color,
	Number_Array,
	Color_Array,
	Variable_Anchor_Offset_Collection,
	// Only made while evaluating, so never part of an expression's data.
	Locale_Collator, // wire:"with=no_collator"
	Formatted,
	Expression_Image,
	Padding,
	Projection_Definition,
	[dynamic]Expression_Value,
	^Object_Type, // Owned. Never nil. A box, as each value has the size of the largest variant.
}
Expression_Value_Null :: struct {}

// The object alternative of `Expression_Value`, which iterates in key order.
Object_Type :: Sorted_Map(string, Expression_Value)

// An empty object, whose drop procs free its keys and values, which must be
// from `allocator`. Returns memory from `allocator`; free it with
// `sorted_map_destroy`, or as part of an `Expression_Value`.
@(require_results)
object_type_make :: proc(allocator := context.allocator) -> Object_Type {
	return sorted_map_make(
		string,
		Expression_Value,
		object_type_destroy_key,
		object_type_destroy_value,
		allocator = allocator,
	)
}

// The `destroy_k` of an `Object_Type`: frees a key.
@(private = "file")
object_type_destroy_key :: proc(key: ^string) {
	delete(key^)
}

// The `destroy_v` of an `Object_Type`: frees a value.
@(private = "file")
object_type_destroy_value :: proc(value: ^Expression_Value) {
	expression_value_destroy(value)
}

// The value of `object`, which it takes ownership of and whose memory came from
// `allocator`. Free it with `expression_value_destroy`.
@(require_results)
expression_value_from_object :: proc(object: Object_Type, allocator := context.allocator) -> Expression_Value {
	return new_clone(object, allocator)
}

// A deep copy. It has the drop procs that `object_type_make` sets, which an
// object read from the wire lacks. Returns memory from `allocator`; free it
// with `sorted_map_destroy`.
@(private = "file", require_results)
object_type_clone :: proc(self: ^Object_Type, allocator: runtime.Allocator) -> Object_Type {
	clone := sorted_map_clone(
		self,
		proc(key: ^string, allocator: runtime.Allocator) -> string {return strings.clone(key^, allocator)},
		proc(value: ^Expression_Value, allocator: runtime.Allocator) -> Expression_Value {
			return expression_value_clone(value, allocator)
		},
		allocator,
	)
	clone.destroy_k = object_type_destroy_key
	clone.destroy_v = object_type_destroy_value
	return clone
}

// Frees the object, whose keys and values came from `allocator`, without the
// map's drop procs, which an object read from the wire lacks.
@(private = "file")
object_type_destroy :: proc(self: ^Object_Type, allocator: runtime.Allocator) {
	for key in self.keys {
		delete(key, allocator)
	}
	support.destroy_all(self.values[:], expression_value_destroy, allocator)
	self.destroy_k = nil
	self.destroy_v = nil
	sorted_map_destroy(self)
}

// A deep copy of `v`. Returns memory from `allocator`; free it with
// `expression_value_destroy`.
@(require_results)
expression_value_clone :: proc(v: ^Expression_Value, allocator := context.allocator) -> Expression_Value {
	switch &x in v {
	case Expression_Value_Null, bool, f64, Color, Padding:
		return v^
	case string:
		return strings.clone(x, allocator)
	case Number_Array:
		return number_array_clone(&x, allocator)
	case Color_Array:
		return color_array_clone(&x, allocator)
	case Variable_Anchor_Offset_Collection:
		return variable_anchor_offset_collection_clone(&x, allocator)
	case Locale_Collator:
		return locale_collator_clone(&x)
	case Formatted:
		return formatted_clone(&x, allocator)
	case Expression_Image:
		return expression_image_clone(&x, allocator)
	case Projection_Definition:
		return projection_definition_clone(&x)
	case [dynamic]Expression_Value:
		items := make([dynamic]Expression_Value, 0, len(x), allocator)
		for &item in x {
			append(&items, expression_value_clone(&item, allocator))
		}
		return items
	case ^Object_Type:
		return expression_value_from_object(object_type_clone(x, allocator), allocator)
	}
	return {}
}

// Frees everything `v` owns, which came from `allocator`.
expression_value_destroy :: proc(v: ^Expression_Value, allocator := context.allocator) {
	switch &x in v {
	case Expression_Value_Null, bool, f64, Color, Padding:
	case string:
		delete(x, allocator)
	case Number_Array:
		number_array_destroy(&x)
	case Color_Array:
		color_array_destroy(&x)
	case Variable_Anchor_Offset_Collection:
		variable_anchor_offset_collection_destroy(&x)
	case Locale_Collator:
		locale_collator_destroy(&x)
	case Formatted:
		formatted_destroy(&x, allocator)
	case Expression_Image:
		expression_image_destroy(&x, allocator)
	case Projection_Definition:
		projection_definition_destroy(&x)
	case [dynamic]Expression_Value:
		support.destroy_list(&x, expression_value_destroy, allocator)
	case ^Object_Type:
		object_type_destroy(x, allocator)
		free(x, allocator)
	}
	v^ = {}
}

// Whether both are the same variant with equal payloads. NaN equals nothing.
@(require_results)
expression_value_equal :: proc(a, b: ^Expression_Value) -> bool {
	switch &x in a {
	case Expression_Value_Null:
		_, same := b.(Expression_Value_Null)
		return same
	case bool:
		y, ok := b.(bool)
		return ok && x == y
	case f64:
		y, ok := b.(f64)
		return ok && x == y
	case string:
		y, ok := b.(string)
		return ok && x == y
	case Color:
		y, ok := b.(Color)
		return ok && x == y
	case Number_Array:
		y, ok := &b.(Number_Array)
		return ok && number_array_equal(&x, y)
	case Color_Array:
		y, ok := &b.(Color_Array)
		return ok && color_array_equal(&x, y)
	case Variable_Anchor_Offset_Collection:
		y, ok := &b.(Variable_Anchor_Offset_Collection)
		return ok && variable_anchor_offset_collection_equal(&x, y)
	case Locale_Collator:
		y, ok := &b.(Locale_Collator)
		return ok && locale_collator_equal(&x, y)
	case Formatted:
		y, ok := &b.(Formatted)
		return ok && formatted_equal(&x, y)
	case Expression_Image:
		y, ok := &b.(Expression_Image)
		return ok && expression_image_equal(&x, y)
	case Padding:
		y, ok := b.(Padding)
		return ok && x == y
	case Projection_Definition:
		y, ok := &b.(Projection_Definition)
		return ok && projection_definition_equal(&x, y)
	case [dynamic]Expression_Value:
		y := b.([dynamic]Expression_Value) or_return
		if len(x) != len(y) {
			return false
		}
		for &item, i in x {
			expression_value_equal(&item, &y[i]) or_return
		}
		return true
	case ^Object_Type:
		y, ok := b.(^Object_Type)
		return ok && sorted_map_equal(x, y, expression_value_equal)
	}
	return false
}

// Writes the value for a log or a test: `Number(1.0)`, `Array([Null])`.
expression_value_debug_format :: proc(b: ^strings.Builder, v: ^Expression_Value) {
	switch &x in v {
	case Expression_Value_Null:
		strings.write_string(b, "Null")
	case bool:
		strings.write_string(b, "Bool(true)" if x else "Bool(false)")
	case f64:
		strings.write_string(b, "Number(")
		support.write_rust_debug_f64(b, x)
		strings.write_string(b, ")")
	case string:
		strings.write_string(b, "String(")
		support.write_rust_debug_str(b, x)
		strings.write_string(b, ")")
	case Color:
		strings.write_string(b, "Color(")
		write_color_debug(b, x)
		strings.write_string(b, ")")
	case Number_Array:
		strings.write_string(b, "NumberArray(NumberArray { values: ")
		write_list_debug(b, x[:], support.write_rust_debug_f32)
		strings.write_string(b, " })")
	case Color_Array:
		strings.write_string(b, "ColorArray(ColorArray { values: ")
		write_list_debug(b, x[:], write_color_debug)
		strings.write_string(b, " })")
	case Variable_Anchor_Offset_Collection:
		strings.write_string(b, "VariableAnchorOffsetCollection(VariableAnchorOffsetCollection { anchor_offsets: ")
		write_list_debug(b, x.anchor_offsets[:], proc(b: ^strings.Builder, pair: Anchor_Offset_Pair) {
			offset := pair.offset
			strings.write_string(b, "AnchorOffsetPair { anchor_type: ")
			strings.write_string(b, symbol_anchor_type_debug_names[pair.anchor_type])
			strings.write_string(b, ", offset: ")
			write_list_debug(b, offset[:], support.write_rust_debug_f32)
			strings.write_string(b, " }")
		})
		strings.write_string(b, " })")
	case Locale_Collator:
		strings.write_string(b, "Collator(")
		locale_collator_debug_format(b, &x)
		strings.write_string(b, ")")
	case Formatted:
		strings.write_string(b, "Formatted(Formatted { sections: ")
		write_list_debug(b, x.sections[:], write_formatted_section_debug)
		strings.write_string(b, " })")
	case Expression_Image:
		strings.write_string(b, "Image(")
		write_image_debug(b, x)
		strings.write_string(b, ")")
	case Padding:
		strings.write_string(b, "Padding(Padding { top: ")
		support.write_rust_debug_f32(b, x.top)
		strings.write_string(b, ", right: ")
		support.write_rust_debug_f32(b, x.right)
		strings.write_string(b, ", bottom: ")
		support.write_rust_debug_f32(b, x.bottom)
		strings.write_string(b, ", left: ")
		support.write_rust_debug_f32(b, x.left)
		strings.write_string(b, " })")
	case Projection_Definition:
		strings.write_string(b, "ProjectionDefinition(ProjectionDefinition { from: ")
		projection_name_debug_format(b, &x.from)
		strings.write_string(b, ", to: ")
		projection_name_debug_format(b, &x.to)
		strings.write_string(b, ", transition: ")
		support.write_rust_debug_f64(b, x.transition)
		strings.write_string(b, " })")
	case [dynamic]Expression_Value:
		strings.write_string(b, "Array(")
		write_list_debug(b, x[:], write_value_debug)
		strings.write_string(b, ")")
	case ^Object_Type:
		strings.write_string(b, "Object({")
		it := sorted_map_iter(x)
		for key, member in sorted_map_iter_next(&it) {
			if it.index > 1 {
				strings.write_string(b, ", ")
			}
			support.write_rust_debug_str(b, key)
			strings.write_string(b, ": ")
			expression_value_debug_format(b, member)
		}
		strings.write_string(b, "})")
	}
}

// Writes `[a, b]`, each item through `write`.
@(private = "file")
write_list_debug :: proc(b: ^strings.Builder, items: []$T, write: proc(b: ^strings.Builder, item: T)) {
	strings.write_string(b, "[")
	for item, i in items {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		write(b, item)
	}
	strings.write_string(b, "]")
}

@(private = "file")
write_value_debug :: proc(b: ^strings.Builder, value: Expression_Value) {
	value := value
	expression_value_debug_format(b, &value)
}

@(private = "file")
write_color_debug :: proc(b: ^strings.Builder, color: Color) {
	strings.write_string(b, "Color { r: ")
	support.write_rust_debug_f32(b, color.r)
	strings.write_string(b, ", g: ")
	support.write_rust_debug_f32(b, color.g)
	strings.write_string(b, ", b: ")
	support.write_rust_debug_f32(b, color.b)
	strings.write_string(b, ", a: ")
	support.write_rust_debug_f32(b, color.a)
	strings.write_string(b, " }")
}

@(private = "file")
write_image_debug :: proc(b: ^strings.Builder, image: Expression_Image) {
	strings.write_string(b, "Image { image_id: ")
	support.write_rust_debug_str(b, image.image_id)
	strings.write_string(b, ", available: true }" if image.available else ", available: false }")
}

@(private = "file")
write_formatted_section_debug :: proc(b: ^strings.Builder, section: Formatted_Section) {
	strings.write_string(b, "FormattedSection { text: ")
	support.write_rust_debug_str(b, section.text)
	strings.write_string(b, ", image: ")
	support.write_rust_debug_maybe(b, section.image, write_image_debug)
	strings.write_string(b, ", font_scale: ")
	support.write_rust_debug_maybe(b, section.font_scale, support.write_rust_debug_f64)
	strings.write_string(b, ", font_stack: ")
	support.write_rust_debug_maybe(b, section.font_stack, proc(b: ^strings.Builder, names: Formatted_Font_Stack) {
		write_list_debug(b, names[:], support.write_rust_debug_str)
	})
	strings.write_string(b, ", text_color: ")
	support.write_rust_debug_maybe(b, section.text_color, write_color_debug)
	strings.write_string(b, ", override_colors: ")
	if len(section.override_colors) == 0 {
		strings.write_string(b, "None")
	} else {
		strings.write_string(b, "Some({")
		for entry, i in section.override_colors {
			if i > 0 {
				strings.write_string(b, ", ")
			}
			support.write_rust_debug_str(b, entry.key)
			strings.write_string(b, ": ")
			write_color_debug(b, entry.color)
		}
		strings.write_string(b, "})")
	}
	strings.write_string(b, ", vertical_align: ")
	support.write_rust_debug_maybe(b, section.vertical_align, proc(b: ^strings.Builder, align: Vertical_Align) {
		strings.write_string(b, vertical_align_debug_names[align])
	})
	strings.write_string(b, " }")
}

// A collator value has no wire form: collators exist only while an
// expression evaluates.

@(private)
no_collator_write :: proc(_: ^Locale_Collator, w: ^mln_wire.Writer) {
	mln_wire.writer_fail(
		w,
		strings.clone(
			"a collator value doesn't cross",
			w.allocator if w.allocator.procedure != nil else context.allocator,
		),
	)
}

@(private)
no_collator_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Locale_Collator {
	mln_wire.reader_fail(r, "a collator value doesn't cross")
	return
}

// Javascript's `Number.MAX_SAFE_INTEGER`.
@(private)
MAX_SAFE_INTEGER :: u64(9_007_199_254_740_991)

@(private, require_results)
expression_value_is_safe_integer_u64 :: proc(x: u64) -> bool {
	return x <= MAX_SAFE_INTEGER
}

@(private, require_results)
expression_value_is_safe_integer_i64 :: proc(x: i64) -> bool {
	magnitude := u64(x) if x >= 0 else -u64(x) // Wraps: abs(min(i64)) fits in u64.
	return magnitude <= MAX_SAFE_INTEGER
}

@(private, require_results)
expression_value_is_safe_integer_f64 :: proc(x: f64) -> bool {
	return abs(x) <= f64(MAX_SAFE_INTEGER)
}

@(private, require_results)
expression_value_as_number :: proc(self: ^Expression_Value) -> (number: f64, ok: bool) {
	return self.(f64)
}

@(private, require_results)
expression_value_as_bool :: proc(self: ^Expression_Value) -> (boolean: bool, ok: bool) {
	return self.(bool)
}

// The string `self` holds; borrows from `self`.
@(private, require_results)
expression_value_as_str :: proc(self: ^Expression_Value) -> (text: string, ok: bool) {
	return self.(string)
}

// The index of `value`'s variant in `Expression_Value`, which `hash_value`
// hashes.
@(private = "file")
expression_value_variant_index :: proc(value: ^Expression_Value) -> u64 {
	switch _ in value {
	case Expression_Value_Null:
		return 0
	case bool:
		return 1
	case f64:
		return 2
	case string:
		return 3
	case Color:
		return 4
	case Number_Array:
		return 5
	case Color_Array:
		return 6
	case Variable_Anchor_Offset_Collection:
		return 7
	case Locale_Collator:
		return 8
	case Formatted:
		return 9
	case Expression_Image:
		return 10
	case Padding:
		return 11
	case Projection_Definition:
		return 12
	case [dynamic]Expression_Value:
		return 13
	case ^Object_Type:
		return 14
	}
	return 0
}

// Feeds `state` the value, so that values that `==` each other hash alike:
// a null, boolean, number or string in full, an array by its elements, and
// any other value by its variant alone.
@(private)
hash_value :: proc(value: ^Expression_Value, state: ^support.Hasher) {
	support.hasher_write_u64(state, expression_value_variant_index(value))
	#partial switch x in value {
	case bool:
		support.hasher_write_u8(state, u8(x))
	case f64:
		// 0.0 == -0.0.
		support.hasher_write_u64(state, transmute(u64)(0.0 if x == 0.0 else x))
	case string:
		support.hasher_write_string(state, x)
	case [dynamic]Expression_Value:
		support.hasher_write_u64(state, u64(len(x)))
		for &item in x {
			hash_value(&item, state)
		}
	case:
	}
}

// The type of `value`; an array's item type is its items' common type, else
// `Value`. Returns memory from `allocator`; free it with `type_destroy`.
@(require_results)
type_of_ :: proc(value: ^Expression_Value, allocator := context.allocator) -> Type {
	switch x in value {
	case bool:
		return Type_Boolean{}
	case f64:
		return Type_Number{}
	case string:
		return Type_String{}
	case Color:
		return Type_Color{}
	case Number_Array:
		return Type_Number_Array{}
	case Color_Array:
		return Type_Color_Array{}
	case Padding:
		return Type_Padding{}
	case Projection_Definition:
		return Type_Projection_Definition{}
	case Variable_Anchor_Offset_Collection:
		return Type_Variable_Anchor_Offset_Collection{}
	case Locale_Collator:
		return Type_Collator{}
	case Formatted:
		return Type_Formatted{}
	case Expression_Image:
		return Type_Image{}
	case Expression_Value_Null:
		return Type_Null{}
	case ^Object_Type:
		return Type_Object{}
	case [dynamic]Expression_Value:
		item_type: Maybe(Type)
		for &item in x {
			t := type_of_(&item, allocator)
			it, ok := &item_type.?
			if !ok {
				item_type = t
				continue
			}
			same := type_equal(it, &t)
			type_destroy(&t, allocator)
			if !same {
				type_destroy(it, allocator)
				it^ = Type_Value{}
				break
			}
		}

		return type_array_n(item_type.? or_else Type_Value{}, len(x), allocator)
	}
	return {}
}

// Converts a value to a string as the style spec's `to-string` does:
// strings, numbers and booleans as ECMAScript's `String(value)`, colors as
// `rgba(...)`, `null` as `""`, and every other value as `stringify`
// writes it. Returns memory from `allocator`.
@(private, require_results)
value_to_string :: proc(value: ^Expression_Value, allocator := context.allocator) -> string {
	#partial switch &x in value {
	case Expression_Value_Null:
		return strings.clone("", allocator)
	case bool:
		return strings.clone("true" if x else "false", allocator)
	case f64:
		return to_string_double(x, allocator)
	case Color:
		return color_stringify(x, allocator) // avoid quoting
	case Variable_Anchor_Offset_Collection:
		b := strings.builder_make(allocator)
		variable_anchor_offset_collection_format(&b, &x) // avoid quoting
		return strings.to_string(b)
	case Formatted:
		b := strings.builder_make(allocator)
		formatted_format(&b, &x)
		return strings.to_string(b)
	case Expression_Image:
		return strings.clone(x.image_id, allocator)
	case string:
		return strings.clone(x, allocator) // avoid quoting
	}
	return stringify(value, allocator)
}

// `value` as a JSON tree. Returns memory from `allocator`; free it with
// `serde_json.value_destroy`.
@(private = "file", require_results)
to_json :: proc(value: ^Expression_Value, allocator := context.allocator) -> serde_json.Value {
	switch &x in value {
	case Expression_Value_Null:
		return nil
	case bool:
		return x
	case f64:
		return serde_json.value_from_f64(x)
	case string:
		return serde_json.value_from_str(x, allocator)
	case Color:
		return color_stringify(x, allocator)
	case Number_Array:
		serialized := number_array_serialize(&x, context.temp_allocator)
		return value_to_json(&serialized, allocator)
	case Color_Array:
		array := make(serde_json.Array, 0, len(x), allocator)
		for c in x {
			append(&array, serde_json.Value(color_stringify(c, allocator)))
		}
		return array
	case Padding:
		// `toArray()`: top, right, bottom, left.
		array := make(serde_json.Array, 0, 4, allocator)
		for v in ([4]f32{x.top, x.right, x.bottom, x.left}) {
			append(&array, serde_json.value_from_f64(f64(v)))
		}
		return array
	case Projection_Definition:
		serialized := projection_definition_serialize(&x, context.temp_allocator)
		return value_to_json(&serialized, allocator)
	case Variable_Anchor_Offset_Collection:
		serialized := variable_anchor_offset_collection_serialize(&x, context.temp_allocator)
		return value_to_json(&serialized, allocator)
	case Locale_Collator:
		// Collators are excluded from constant folding and there's no
		// Literal parser for them so there shouldn't be any way to
		// serialize this value.
		assert(false, "stringify of a Collator")
		return nil
	// Serialization strategy for Formatted objects is to return the
	// constant expression that would generate them.
	case Formatted, Expression_Image:
		feature_value := to_feature_value(value, context.temp_allocator)
		return value_to_json(&feature_value, allocator)
	case [dynamic]Expression_Value:
		array := make(serde_json.Array, 0, len(x), allocator)
		for &item in x {
			append(&array, to_json(&item, allocator))
		}
		return array
	case ^Object_Type:
		object := make(serde_json.Object, 0, sorted_map_len(x), allocator)
		it := sorted_map_iter(x)
		for k, v in sorted_map_iter_next(&it) {
			// The map has each key once, so no member replaces another.
			append(&object, serde_json.Member{strings.clone(k, allocator), to_json(v, allocator)})
		}
		return object
	}
	return {}
}

// Writes `value` as `to_string_double` does.
@(private = "file")
js_numbers_write_f64 :: proc(b: ^strings.Builder, value: f64) {
	strings.write_string(b, to_string_double(value, context.temp_allocator))
}

// `value` as ECMAScript's `JSON.stringify(value)` writes it, which the style
// spec's `to-string` names: compact, with ECMAScript's number formatting,
// and `null` for NaN and infinities. Returns memory from `allocator`.
@(require_results)
stringify :: proc(value: ^Expression_Value, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	serializer := serde_json.Serializer {
		b         = &b,
		write_f64 = js_numbers_write_f64,
	}
	serde_json.serializer_value(&serializer, to_json(value, context.temp_allocator))
	return strings.to_string(b)
}

// Returns memory from `allocator`; free it with `expression_value_destroy`.
@(require_results)
from_feature_value :: proc(value: ^Feature_Value, allocator := context.allocator) -> Expression_Value {
	return from_feature_value_ref(value_ref_from_value(value), allocator)
}

// `from_feature_value` for a borrowed value. Returns memory from
// `allocator`; free it with `expression_value_destroy`.
@(private, require_results)
from_feature_value_ref :: proc(value: Value_Ref, allocator := context.allocator) -> Expression_Value {
	switch v in value {
	case []Feature_Value:
		items := make([dynamic]Expression_Value, 0, len(v), allocator)
		for &item in v {
			append(&items, from_feature_value(&item, allocator))
		}
		return items
	case ^Value_Object:
		object := object_type_make(allocator)
		it := sorted_map_iter(v)
		for key, member in sorted_map_iter_next(&it) {
			sorted_map_insert(&object, strings.clone(key, allocator), from_feature_value(member, allocator))
		}
		return expression_value_from_object(object, allocator)
	case string:
		return strings.clone(v, allocator)
	case bool:
		return v
	case Value_Ref_Null:
		return Expression_Value_Null{}
	case f64:
		return v
	case u64:
		return f64(v)
	case i64:
		return f64(v)
	}
	return {}
}

// Returns memory from `allocator`; free it with `feature_value_destroy`.
@(require_results)
to_feature_value :: proc(value: ^Expression_Value, allocator := context.allocator) -> Feature_Value {
	switch &x in value {
	case Color:
		return color_serialize(x, allocator)
	case Number_Array:
		return number_array_serialize(&x, allocator)
	case Color_Array:
		return color_array_serialize(&x, allocator)
	case Padding:
		return padding_serialize(x, allocator)
	case Projection_Definition:
		return projection_definition_serialize(&x, allocator)
	case Variable_Anchor_Offset_Collection:
		return variable_anchor_offset_collection_serialize(&x, allocator)
	case Locale_Collator:
		// A collator has no feature value form.
		assert(false, "to_feature_value of a Collator")
		return Feature_Value_Null{}
	case Formatted:
		// Serialization strategy for Formatted objects is to return the
		// constant expression that would generate them.
		serialized := make([dynamic]Feature_Value, allocator)
		append(&serialized, feature_value_from_string("format", allocator))
		for &section in x.sections {
			options := value_object_make(allocator)
			if vertical_align, ok := section.vertical_align.?; ok {
				sorted_map_insert(
					&options,
					strings.clone(K_FORMATTED_SECTION_VERTICAL_ALIGN, allocator),
					feature_value_from_string(style_enum_name(vertical_align), allocator),
				)
			}

			if image, ok := &section.image.?; ok {
				parts := make([dynamic]Feature_Value, 0, 2, allocator)
				append(&parts, feature_value_from_string("image", allocator))
				append(&parts, feature_value_from_string(image.image_id, allocator))
				append(&serialized, parts)
				if sorted_map_is_empty(&options) {
					sorted_map_destroy(&options)
				} else {
					append(&serialized, feature_value_from_object(options, allocator))
				}
				continue
			}

			append(&serialized, feature_value_from_string(section.text, allocator))

			if font_scale, ok := section.font_scale.?; ok {
				sorted_map_insert(
					&options,
					strings.clone(K_FORMATTED_SECTION_FONT_SCALE, allocator),
					Feature_Value(font_scale),
				)
			}

			if names, ok := section.font_stack.?; ok {
				font_stack := make([dynamic]Feature_Value, 0, len(names), allocator)
				for f in names {
					append(&font_stack, feature_value_from_string(f, allocator))
				}
				literal := make([dynamic]Feature_Value, 0, 2, allocator)
				append(&literal, feature_value_from_string("literal", allocator))
				append(&literal, font_stack)
				sorted_map_insert(
					&options,
					strings.clone(K_FORMATTED_SECTION_TEXT_FONT, allocator),
					Feature_Value(literal),
				)
			}

			if text_color, ok := section.text_color.?; ok {
				sorted_map_insert(
					&options,
					strings.clone(K_FORMATTED_SECTION_TEXT_COLOR, allocator),
					color_serialize(text_color, allocator),
				)
			}

			if len(section.override_colors) > 0 {
				colors := value_object_make(allocator)
				for entry in section.override_colors {
					sorted_map_insert(
						&colors,
						strings.clone(entry.key, allocator),
						color_serialize(entry.color, allocator),
					)
				}
				sorted_map_insert(
					&options,
					strings.clone(TEXT_OVERRIDE_COLORS, allocator),
					feature_value_from_object(colors, allocator),
				)
			}

			append(&serialized, feature_value_from_object(options, allocator))
		}
		return serialized
	case Expression_Image:
		return expression_image_to_value(&x, allocator)
	case [dynamic]Expression_Value:
		items := make([dynamic]Feature_Value, 0, len(x), allocator)
		for &item in x {
			append(&items, to_feature_value(&item, allocator))
		}
		return items
	case ^Object_Type:
		object := value_object_make(allocator)
		it := sorted_map_iter(x)
		for k, v in sorted_map_iter_next(&it) {
			sorted_map_insert(&object, strings.clone(k, allocator), to_feature_value(v, allocator))
		}
		return feature_value_from_object(object, allocator)
	case Expression_Value_Null:
		return Feature_Value_Null{}
	case bool:
		return x
	case f64:
		return x
	case string:
		return feature_value_from_string(x, allocator)
	}
	return {}
}

// The conversions between a style value type and expression values, and the
// type's expression type. Each type `t` has a proc in these `value_converter_*`
// groups:
//
// - `<t>_expression_type($T, allocator) -> Type`
// - `<t>_to_expression_value(self: ^T, allocator) -> Expression_Value`
// - `<t>_from_expression_value($T, value, allocator) -> (T, ok)`
// - `<t>_interpolated($T) -> bool`: whether values of this type can
//   interpolate between stops, used as the default for properties declared
//   with `derive(PropertySet)`.
// - `<t>_evaluate($T, expression, context_, allocator) -> (T, ok)`: evaluates
//   `expression`, of this type, to a `T`; not ok when it fails or gives
//   another type. The types that typed evaluation covers skip building an
//   `Expression_Value`; the others go through `evaluate_as_value`.

// Frees what a value of a type that `value_converter_from_expression_value`
// gives owns, which came from `allocator`; nothing for a `T` that owns nothing.
converted_value_destroy :: proc(value: ^$T, allocator := context.allocator) {
	when T == string {
		delete(value^, allocator)
		value^ = {}
	} else when T == Expression_Value {
		expression_value_destroy(value, allocator)
	} else when T == Feature_Value {
		feature_value_destroy(value, allocator)
	} else when T == Number_Array {
		number_array_destroy(value)
	} else when T == Color_Array {
		color_array_destroy(value)
	} else when T == Projection_Definition {
		projection_definition_destroy(value)
	} else when T == Variable_Anchor_Offset_Collection {
		variable_anchor_offset_collection_destroy(value)
	} else when T == Locale_Collator {
		locale_collator_destroy(value)
	} else when T == Formatted {
		formatted_destroy(value, allocator)
	} else when T == Expression_Image {
		expression_image_destroy(value, allocator)
	} else when T == Object_Type {
		object_type_destroy(value, allocator)
	} else when intrinsics.type_is_dynamic_array(T) {
		for &item in value {
			converted_value_destroy(&item, allocator)
		}
		delete(value^)
		value^ = {}
	} else when intrinsics.type_is_array(T) && !intrinsics.type_is_numeric(intrinsics.type_elem_type(T)) {
		for &item in value {
			converted_value_destroy(&item, allocator)
		}
	}
}

// The replacement for an experimental value in a style without experimental
// features; nil for every other value.
@(private)
@(require_results)
value_converter_experimental_fallback :: proc(value: ^$T) -> Maybe(T) {
	when T == Fill_Extrusion_Roof_Shape_Type {
		if value^ in EXPERIMENTAL_ROOF_SHAPES {
			return .Flat
		}
	}
	return nil
}

// The `T` that `value` converts to. Returns memory from `allocator`.
@(require_results)
from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) {
	return value_converter_from_expression_value(T, value, allocator)
}

// `from_expression_value` of each value, nil where a value is absent or
// doesn't convert. Returns memory from `allocator`.
@(require_results)
from_expression_values :: proc(
	$T: typeid,
	values: []Maybe(Expression_Value),
	allocator := context.allocator,
) -> []Maybe(T) {
	results := make([dynamic]Maybe(T), 0, len(values), allocator)
	for &maybe_value in values {
		result: Maybe(T)
		if value, present := &maybe_value.?; present {
			if converted, ok := from_expression_value(T, value, allocator); ok {
				result = converted
			}
		}
		append(&results, result)
	}
	return results[:]
}

// impl(ValueConverter)
expression_value_interpolated :: proc($T: typeid) -> bool where T == Expression_Value {
	return false
}

// impl(ValueConverter)
expression_value_expression_type :: proc(
	$T: typeid,
	allocator := context.allocator,
) -> Type where T ==
	Expression_Value {
	return Type_Value{}
}

// impl(ValueConverter)
expression_value_to_expression_value :: proc(
	self: ^Expression_Value,
	allocator := context.allocator,
) -> Expression_Value {
	return expression_value_clone(self, allocator)
}

// impl(ValueConverter)
expression_value_from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Expression_Value {
	return expression_value_clone(value, allocator), true
}

// Returns memory from `allocator`.
// impl(ValueConverter)
@(require_results)
expression_value_evaluate :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Expression_Value {
	return evaluate_as_value(T, expression, context_, allocator)
}

// A feature value can hold any expression value but a collator.
// impl(ValueConverter)
feature_value_interpolated :: proc($T: typeid) -> bool where T == Feature_Value {
	return false
}

// impl(ValueConverter)
feature_value_expression_type :: proc($T: typeid, allocator := context.allocator) -> Type where T == Feature_Value {
	return Type_Value{}
}

// impl(ValueConverter)
feature_value_to_expression_value :: proc(self: ^Feature_Value, allocator := context.allocator) -> Expression_Value {
	return from_feature_value(self, allocator)
}

// impl(ValueConverter)
feature_value_from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Feature_Value {
	return to_feature_value(value, allocator), true
}

// Returns memory from `allocator`.
// impl(ValueConverter)
@(require_results)
feature_value_evaluate :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Feature_Value {
	return evaluate_as_value(T, expression, context_, allocator)
}

// A number property takes non-finite values (NaN and infinity) as no value,
// so that it falls back to its default.
// impl(ValueConverter)
f32_interpolated :: proc($T: typeid) -> bool where T == f32 {
	return true
}

// impl(ValueConverter)
f32_expression_type :: proc($T: typeid, allocator := context.allocator) -> Type where T == f32 {
	return Type_Number{}
}

// impl(ValueConverter)
f32_evaluate :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	f32 {
	n := f32(f64_evaluate(f64, expression, context_, allocator) or_return)
	if !support.is_finite(n) {
		return
	}
	return n, true
}

// impl(ValueConverter)
f32_to_expression_value :: proc(self: ^f32, allocator := context.allocator) -> Expression_Value {
	return f64(self^)
}

// impl(ValueConverter)
f32_from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	f32 {
	n := f32(f64_from_expression_value(f64, value, allocator) or_return)
	if !support.is_finite(n) {
		return
	}
	return n, true
}

// A number property takes non-finite values (NaN and infinity) as no value,
// so that it falls back to its default.
// impl(ValueConverter)
f64_interpolated :: proc($T: typeid) -> bool where T == f64 {
	return true
}

// impl(ValueConverter)
f64_expression_type :: proc($T: typeid, allocator := context.allocator) -> Type where T == f64 {
	return Type_Number{}
}

// impl(ValueConverter)
f64_evaluate :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	f64 {
	number: Type = Type_Number{}
	if !expr_has_type(expression, &number) {
		return evaluate_as_value(T, expression, context_, allocator)
	}
	n, err := expr_eval_num(expression, context_)
	if err != nil || !support.is_finite(n) {
		return
	}
	return n, true
}

// impl(ValueConverter)
f64_to_expression_value :: proc(self: ^f64, allocator := context.allocator) -> Expression_Value {
	return self^
}

// impl(ValueConverter)
f64_from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	f64 {
	n := expression_value_as_number(value) or_return
	if !support.is_finite(n) {
		return
	}
	return n, true
}

// The `T` that the expression's evaluated value converts to. Returns memory
// from `allocator`.
@(private = "file", require_results)
evaluate_as_value :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) {
	value, err := expr_evaluate(expression, context_, allocator)
	if err != nil {
		return
	}
	defer expression_value_destroy(&value, allocator)
	return value_converter_from_expression_value(T, &value, allocator)
}

@(private = "file", require_results)
evaluate_bool :: proc(expression: ^Expr, context_: ^Evaluation_Context) -> (value: bool, ok: bool) {
	b, err := expr_eval_bool(expression, context_)
	if err != nil {
		return {}, false
	}
	return b, true
}

// Returns memory from `allocator`.
@(private = "file", require_results)
evaluate_string :: proc(
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	text: string,
	ok: bool,
) {
	s, err := expr_eval_str(expression, context_)
	if err != nil {
		return {}, false
	}
	return strings.clone(s, allocator), true
}

// impl(ValueConverter)
bool_interpolated :: proc($T: typeid) -> bool where T == bool {
	return false
}

// impl(ValueConverter)
bool_expression_type :: proc($T: typeid, allocator := context.allocator) -> Type where T == bool {
	return Type_Boolean{}
}

// impl(ValueConverter)
bool_evaluate :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	bool {
	boolean: Type = Type_Boolean{}
	if !expr_has_type(expression, &boolean) {
		return evaluate_as_value(T, expression, context_, allocator)
	}
	return evaluate_bool(expression, context_)
}

// impl(ValueConverter)
bool_to_expression_value :: proc(self: ^bool, allocator := context.allocator) -> Expression_Value {
	return self^
}

// impl(ValueConverter)
bool_from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	bool {
	return value.(bool)
}

// impl(ValueConverter)
string_interpolated :: proc($T: typeid) -> bool where T == string {
	return false
}

// impl(ValueConverter)
string_expression_type :: proc($T: typeid, allocator := context.allocator) -> Type where T == string {
	return Type_String{}
}

// impl(ValueConverter)
string_evaluate :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	string {
	string_type: Type = Type_String{}
	if !expr_has_type(expression, &string_type) {
		return evaluate_as_value(T, expression, context_, allocator)
	}
	return evaluate_string(expression, context_, allocator)
}

// impl(ValueConverter)
string_to_expression_value :: proc(self: ^string, allocator := context.allocator) -> Expression_Value {
	return strings.clone(self^, allocator)
}

// impl(ValueConverter)
string_from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	string {
	v := value.(string) or_return
	return strings.clone(v, allocator), true
}

// impl(ValueConverter)
color_interpolated :: proc($T: typeid) -> bool where T == Color {
	return true
}

// impl(ValueConverter)
color_expression_type :: proc($T: typeid, allocator := context.allocator) -> Type where T == Color {
	return Type_Color{}
}

// impl(ValueConverter)
color_evaluate :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Color {
	color: Type = Type_Color{}
	if !expr_has_type(expression, &color) {
		return evaluate_as_value(T, expression, context_, allocator)
	}
	c, err := expr_eval_color(expression, context_)
	if err != nil {
		return
	}
	return c, true
}

// impl(ValueConverter)
color_to_expression_value :: proc(self: ^Color, allocator := context.allocator) -> Expression_Value {
	return self^
}

// impl(ValueConverter)
color_from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Color {
	return value.(Color)
}

// impl(ValueConverter)
number_array_interpolated :: proc($T: typeid) -> bool where T == Number_Array {
	return true
}

// impl(ValueConverter)
number_array_expression_type :: proc($T: typeid, allocator := context.allocator) -> Type where T == Number_Array {
	return Type_Number_Array{}
}

// impl(ValueConverter)
number_array_evaluate :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Number_Array {
	return evaluate_as_value(T, expression, context_, allocator)
}

// impl(ValueConverter)
number_array_to_expression_value :: proc(self: ^Number_Array, allocator := context.allocator) -> Expression_Value {
	return number_array_clone(self, allocator)
}

// impl(ValueConverter)
number_array_from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Number_Array {
	v := value.(Number_Array) or_return
	return number_array_clone(&v, allocator), true
}

// impl(ValueConverter)
color_array_interpolated :: proc($T: typeid) -> bool where T == Color_Array {
	return true
}

// impl(ValueConverter)
color_array_expression_type :: proc($T: typeid, allocator := context.allocator) -> Type where T == Color_Array {
	return Type_Color_Array{}
}

// impl(ValueConverter)
color_array_evaluate :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Color_Array {
	return evaluate_as_value(T, expression, context_, allocator)
}

// impl(ValueConverter)
color_array_to_expression_value :: proc(self: ^Color_Array, allocator := context.allocator) -> Expression_Value {
	return color_array_clone(self, allocator)
}

// impl(ValueConverter)
color_array_from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Color_Array {
	v := value.(Color_Array) or_return
	return color_array_clone(&v, allocator), true
}

// impl(ValueConverter)
padding_interpolated :: proc($T: typeid) -> bool where T == Padding {
	return true
}

// impl(ValueConverter)
padding_expression_type :: proc($T: typeid, allocator := context.allocator) -> Type where T == Padding {
	return Type_Padding{}
}

// impl(ValueConverter)
padding_evaluate :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Padding {
	return evaluate_as_value(T, expression, context_, allocator)
}

// impl(ValueConverter)
padding_to_expression_value :: proc(self: ^Padding, allocator := context.allocator) -> Expression_Value {
	return self^
}

// impl(ValueConverter)
padding_from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Padding {
	return value.(Padding)
}

// impl(ValueConverter)
projection_definition_interpolated :: proc($T: typeid) -> bool where T == Projection_Definition {
	return true
}

// impl(ValueConverter)
projection_definition_expression_type :: proc(
	$T: typeid,
	allocator := context.allocator,
) -> Type where T ==
	Projection_Definition {
	return Type_Projection_Definition{}
}

// impl(ValueConverter)
projection_definition_evaluate :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Projection_Definition {
	return evaluate_as_value(T, expression, context_, allocator)
}

// impl(ValueConverter)
projection_definition_to_expression_value :: proc(
	self: ^Projection_Definition,
	allocator := context.allocator,
) -> Expression_Value {
	return projection_definition_clone(self)
}

// impl(ValueConverter)
projection_definition_from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Projection_Definition {
	v := value.(Projection_Definition) or_return
	return projection_definition_clone(&v), true
}

// impl(ValueConverter)
variable_anchor_offset_collection_interpolated :: proc(
	$T: typeid,
) -> bool where T ==
	Variable_Anchor_Offset_Collection {
	return true
}

// impl(ValueConverter)
variable_anchor_offset_collection_expression_type :: proc(
	$T: typeid,
	allocator := context.allocator,
) -> Type where T ==
	Variable_Anchor_Offset_Collection {
	return Type_Variable_Anchor_Offset_Collection{}
}

// impl(ValueConverter)
variable_anchor_offset_collection_evaluate :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Variable_Anchor_Offset_Collection {
	return evaluate_as_value(T, expression, context_, allocator)
}

// impl(ValueConverter)
variable_anchor_offset_collection_to_expression_value :: proc(
	self: ^Variable_Anchor_Offset_Collection,
	allocator := context.allocator,
) -> Expression_Value {
	return variable_anchor_offset_collection_clone(self, allocator)
}

// impl(ValueConverter)
variable_anchor_offset_collection_from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Variable_Anchor_Offset_Collection {
	v := value.(Variable_Anchor_Offset_Collection) or_return
	return variable_anchor_offset_collection_clone(&v, allocator), true
}

// impl(ValueConverter, interpolated)
locale_collator_interpolated :: proc($T: typeid) -> bool where T == Locale_Collator {
	return false
}

// impl(ValueConverter, expression_type)
locale_collator_expression_type :: proc(
	$T: typeid,
	allocator := context.allocator,
) -> Type where T ==
	Locale_Collator {
	return Type_Collator{}
}

// impl(ValueConverter, evaluate)
locale_collator_evaluate :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Locale_Collator {
	return evaluate_as_value(T, expression, context_, allocator)
}

// impl(ValueConverter, to_expression_value)
locale_collator_to_expression_value :: proc(
	self: ^Locale_Collator,
	allocator := context.allocator,
) -> Expression_Value {
	return locale_collator_clone(self)
}

// impl(ValueConverter, from_expression_value)
locale_collator_from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Locale_Collator {
	v := value.(Locale_Collator) or_return
	return locale_collator_clone(&v), true
}

// impl(ValueConverter)
formatted_interpolated :: proc($T: typeid) -> bool where T == Formatted {
	return false
}

// impl(ValueConverter)
formatted_expression_type :: proc($T: typeid, allocator := context.allocator) -> Type where T == Formatted {
	return Type_Formatted{}
}

// impl(ValueConverter)
formatted_evaluate :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Formatted {
	return evaluate_as_value(T, expression, context_, allocator)
}

// impl(ValueConverter)
formatted_to_expression_value :: proc(self: ^Formatted, allocator := context.allocator) -> Expression_Value {
	return formatted_clone(self, allocator)
}

// impl(ValueConverter)
formatted_from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Formatted {
	v := value.(Formatted) or_return
	return formatted_clone(&v, allocator), true
}

// impl(ValueConverter)
expression_image_interpolated :: proc($T: typeid) -> bool where T == Expression_Image {
	return false
}

// impl(ValueConverter)
expression_image_expression_type :: proc(
	$T: typeid,
	allocator := context.allocator,
) -> Type where T ==
	Expression_Image {
	return Type_Image{}
}

// impl(ValueConverter)
expression_image_evaluate :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Expression_Image {
	return evaluate_as_value(T, expression, context_, allocator)
}

// impl(ValueConverter)
expression_image_to_expression_value :: proc(
	self: ^Expression_Image,
	allocator := context.allocator,
) -> Expression_Value {
	return expression_image_clone(self, allocator)
}

// impl(ValueConverter)
expression_image_from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Expression_Image {
	v := value.(Expression_Image) or_return
	return expression_image_clone(&v, allocator), true
}

// impl(ValueConverter)
object_type_interpolated :: proc($T: typeid) -> bool where T == Object_Type {
	return false
}

// impl(ValueConverter)
object_type_expression_type :: proc($T: typeid, allocator := context.allocator) -> Type where T == Object_Type {
	return Type_Object{}
}

// impl(ValueConverter)
object_type_evaluate :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Object_Type {
	return evaluate_as_value(T, expression, context_, allocator)
}

// impl(ValueConverter)
object_type_to_expression_value :: proc(self: ^Object_Type, allocator := context.allocator) -> Expression_Value {
	return expression_value_from_object(object_type_clone(self, allocator), allocator)
}

// impl(ValueConverter)
object_type_from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Object_Type {
	v := value.(^Object_Type) or_return
	return object_type_clone(v, allocator), true
}

// Lists.
//
// The `where` clause keeps a `distinct [dynamic]E` (`Number_Array`,
// `Color_Array`) to its own procs: a proc group prefers a `T` specialized as
// `[dynamic]$E`, which matches it too.

// impl(ValueConverter, interpolated)
dynamic_interpolated :: proc($T: typeid/[dynamic]$E) -> bool where !intrinsics.type_is_named(T) {
	return false
}

// impl(ValueConverter, expression_type)
dynamic_expression_type :: proc(
	$T: typeid/[dynamic]$E,
	allocator := context.allocator,
) -> Type where !intrinsics.type_is_named(T) {
	return type_array(value_converter_expression_type(E, allocator), allocator)
}

// impl(ValueConverter, to_expression_value)
dynamic_to_expression_value :: proc(self: ^[dynamic]$E, allocator := context.allocator) -> Expression_Value {
	items := make([dynamic]Expression_Value, 0, len(self), allocator)
	for &item in self {
		append(&items, value_converter_to_expression_value(&item, allocator))
	}
	return items
}

// Not ok unless `value` is an array whose every item converts.
// impl(ValueConverter, from_expression_value)
dynamic_from_expression_value :: proc(
	$T: typeid/[dynamic]$E,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where !intrinsics.type_is_named(T) {
	v := value.([dynamic]Expression_Value) or_return
	items := make([dynamic]E, 0, len(v), allocator)
	for &item in v {
		converted, converts := value_converter_from_expression_value(E, &item, allocator)
		if !converts {
			converted_value_destroy(&items, allocator)
			return
		}
		append(&items, converted)
	}
	return items, true
}

// Returns memory from `allocator`.
// impl(ValueConverter, evaluate)
@(require_results)
dynamic_evaluate :: proc(
	$T: typeid/[dynamic]$E,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where !intrinsics.type_is_named(T) {
	return evaluate_as_value(T, expression, context_, allocator)
}

// Fixed arrays.

// As the element type does.
// impl(ValueConverter, interpolated)
array_interpolated :: proc($T: typeid/[$N]$E) -> bool {
	return value_converter_interpolated(E)
}

// impl(ValueConverter, expression_type)
array_expression_type :: proc($T: typeid/[$N]$E, allocator := context.allocator) -> Type {
	return type_array_n(value_converter_expression_type(E, allocator), N, allocator)
}

// impl(ValueConverter, to_expression_value)
array_to_expression_value :: proc(self: ^[$N]$E, allocator := context.allocator) -> Expression_Value {
	items := make([dynamic]Expression_Value, 0, N, allocator)
	for &item in self {
		append(&items, value_converter_to_expression_value(&item, allocator))
	}
	return items
}

// Not ok unless `value` is an array of `N` items that all convert.
// impl(ValueConverter, from_expression_value)
array_from_expression_value :: proc(
	$T: typeid/[$N]$E,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) {
	v := value.([dynamic]Expression_Value) or_return
	if len(v) != N {
		return
	}
	items: T
	for &item, i in v {
		converted, converts := value_converter_from_expression_value(E, &item, allocator)
		if !converts {
			for &made in items[:i] {
				converted_value_destroy(&made, allocator)
			}
			return
		}
		items[i] = converted
	}
	return items, true
}

// Returns memory from `allocator`.
// impl(ValueConverter, evaluate)
@(require_results)
array_evaluate :: proc(
	$T: typeid/[$N]$E,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) {
	return evaluate_as_value(T, expression, context_, allocator)
}

// impl(ValueConverter)
position_interpolated :: proc($T: typeid) -> bool where T == Position {
	return true
}

// impl(ValueConverter)
position_expression_type :: proc($T: typeid, allocator := context.allocator) -> Type where T == Position {
	return type_array_n(Type_Number{}, 3, allocator)
}

// impl(ValueConverter)
position_to_expression_value :: proc(self: ^Position, allocator := context.allocator) -> Expression_Value {
	spherical := position_spherical(self^)
	return array_to_expression_value(&spherical, allocator)
}

// impl(ValueConverter)
position_from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Position {
	position := array_from_expression_value([3]f32, value, allocator) or_return
	return position_make(position), true
}

// impl(ValueConverter)
@(require_results)
position_evaluate :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Position {
	return evaluate_as_value(T, expression, context_, allocator)
}

// impl(ValueConverter)
rotation_interpolated :: proc($T: typeid) -> bool where T == Rotation {
	return true
}

// impl(ValueConverter)
rotation_expression_type :: proc($T: typeid, allocator := context.allocator) -> Type where T == Rotation {
	return Type_Number{}
}

// impl(ValueConverter)
rotation_evaluate :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Rotation {
	angle := f64_evaluate(f64, expression, context_, allocator) or_return
	return rotation_make(angle), true
}

// impl(ValueConverter)
rotation_to_expression_value :: proc(self: ^Rotation, allocator := context.allocator) -> Expression_Value {
	angle := self^.angle
	return f64_to_expression_value(&angle, allocator)
}

// impl(ValueConverter)
rotation_from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Rotation {
	angle := f64_from_expression_value(f64, value, allocator) or_return
	return rotation_make(angle), true
}

// `[longitude, latitude]`, as the style spec writes a coordinate.
// impl(ValueConverter)
lat_lng_interpolated :: proc($T: typeid) -> bool where T == Lat_Lng {
	return true
}

// impl(ValueConverter)
lat_lng_expression_type :: proc($T: typeid, allocator := context.allocator) -> Type where T == Lat_Lng {
	return type_array_n(Type_Number{}, 2, allocator)
}

// impl(ValueConverter)
lat_lng_to_expression_value :: proc(self: ^Lat_Lng, allocator := context.allocator) -> Expression_Value {
	items := make([dynamic]Expression_Value, 0, 2, allocator)
	append(&items, self^.lon)
	append(&items, self^.lat)
	return items
}

// Not ok for an out-of-range latitude or longitude.
// impl(ValueConverter)
lat_lng_from_expression_value :: proc(
	$T: typeid,
	value: ^Expression_Value,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Lat_Lng {
	coordinate := array_from_expression_value([2]f64, value, allocator) or_return
	longitude, latitude := coordinate[0], coordinate[1]
	lat_lng, err := lat_lng_make(latitude, longitude)
	if err != nil {
		return
	}
	return lat_lng, true
}

// impl(ValueConverter)
@(require_results)
lat_lng_evaluate :: proc(
	$T: typeid,
	expression: ^Expr,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Lat_Lng {
	return evaluate_as_value(T, expression, context_, allocator)
}
