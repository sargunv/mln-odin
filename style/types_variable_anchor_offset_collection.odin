package mln_style

import "core:fmt"
import "core:slice"
import "core:strings"

// derive(Wire)
Anchor_Offset_Pair :: struct {
	anchor_type: Symbol_Anchor_Type,
	offset:      [2]f32,
}

// Owns its array; free it with `variable_anchor_offset_collection_destroy`.
// derive(Wire)
Variable_Anchor_Offset_Collection :: struct {
	anchor_offsets: [dynamic]Anchor_Offset_Pair, // Owned.
}

// The offset of the first pair with `anchor_type`, else `{0, 0}`.
@(require_results)
variable_anchor_offset_collection_offset_by_anchor :: proc(
	self: ^Variable_Anchor_Offset_Collection,
	anchor_type: Symbol_Anchor_Type,
) -> [2]f32 {
	for entry in self.anchor_offsets {
		if anchor_type == entry.anchor_type {
			return entry.offset
		}
	}

	return {0.0, 0.0}
}

// An array of each anchor's name followed by its offset. Returns memory from
// `allocator`; free it with `feature_value_destroy`.
@(require_results)
variable_anchor_offset_collection_serialize :: proc(
	self: ^Variable_Anchor_Offset_Collection,
	allocator := context.allocator,
) -> Feature_Value {
	serialized := make([dynamic]Feature_Value, allocator)
	for entry in self.anchor_offsets {
		append(&serialized, strings.clone(style_enum_name(entry.anchor_type), allocator))
		offset := make([dynamic]Feature_Value, 0, 2, allocator)
		append(&offset, f64(entry.offset[0]), f64(entry.offset[1]))
		append(&serialized, offset)
	}
	return serialized
}

@(require_results)
variable_anchor_offset_collection_is_empty :: proc(self: ^Variable_Anchor_Offset_Collection) -> bool {
	return len(self.anchor_offsets) == 0
}

@(require_results)
variable_anchor_offset_collection_len :: proc(self: ^Variable_Anchor_Offset_Collection) -> int {
	return len(self.anchor_offsets)
}

// The pairs, borrowed from `self`.
variable_anchor_offset_collection_iter :: proc(self: ^Variable_Anchor_Offset_Collection) -> []Anchor_Offset_Pair {
	return self.anchor_offsets[:]
}

// Interpolates the offsets of matching anchors. Fails when the
// collections' lengths or anchors differ. Returns memory from `allocator`;
// free it with `variable_anchor_offset_collection_destroy`. The error's text
// lives in temp memory.
variable_anchor_offset_collection_interpolate :: proc(
	a, b: ^Variable_Anchor_Offset_Collection,
	t: f64,
	allocator := context.allocator,
) -> (
	result: Variable_Anchor_Offset_Collection,
	err: Maybe(string),
) {
	if variable_anchor_offset_collection_len(a) != variable_anchor_offset_collection_len(b) {
		message := strings.builder_make(context.temp_allocator)
		strings.write_string(&message, "Cannot interpolate values of different length. from: ")
		variable_anchor_offset_collection_format(&message, a)
		strings.write_string(&message, ", to: ")
		variable_anchor_offset_collection_format(&message, b)
		return {}, strings.to_string(message)
	}
	len_ := variable_anchor_offset_collection_len(a)
	offset_map := make([dynamic]Anchor_Offset_Pair, 0, len_, allocator)
	for index in 0 ..< len_ {
		a_pair := &a.anchor_offsets[index]
		b_pair := &b.anchor_offsets[index]
		if a_pair.anchor_type != b_pair.anchor_type {
			delete(offset_map)
			message := fmt.tprintf(
				"Cannot interpolate values containing mismatched anchors. index: %d, from: %s, to: %s",
				index,
				style_enum_name(a_pair.anchor_type),
				style_enum_name(b_pair.anchor_type),
			)
			return {}, message
		}
		offset := array_interpolate(a_pair.offset, b_pair.offset, t)
		append(&offset_map, Anchor_Offset_Pair{anchor_type = a_pair.anchor_type, offset = offset})
	}

	return Variable_Anchor_Offset_Collection{anchor_offsets = offset_map}, nil
}

// The collection as JSON, an array of anchor names each followed by its
// offset, with ECMAScript's number formatting, as `to-string` writes it.
variable_anchor_offset_collection_format :: proc(b: ^strings.Builder, self: ^Variable_Anchor_Offset_Collection) {
	strings.write_string(b, "[")
	for entry, i in self.anchor_offsets {
		separator := "" if i == 0 else ","
		x := to_string_double(f64(entry.offset[0]), context.temp_allocator)
		y := to_string_double(f64(entry.offset[1]), context.temp_allocator)
		fmt.sbprintf(b, `%s"%s",[%s,%s]`, separator, style_enum_name(entry.anchor_type), x, y)
	}
	strings.write_string(b, "]")
}

// The pairs, borrowed from `self`.
variable_anchor_offset_collection_into_iter :: proc(self: ^Variable_Anchor_Offset_Collection) -> []Anchor_Offset_Pair {
	return self.anchor_offsets[:]
}

// Returns memory from `allocator`; free it with
// `variable_anchor_offset_collection_destroy`.
@(require_results)
variable_anchor_offset_collection_clone :: proc(
	self: ^Variable_Anchor_Offset_Collection,
	allocator := context.allocator,
) -> Variable_Anchor_Offset_Collection {
	return {anchor_offsets = slice.clone_to_dynamic(self.anchor_offsets[:], allocator)}
}

variable_anchor_offset_collection_destroy :: proc(self: ^Variable_Anchor_Offset_Collection) {
	delete(self.anchor_offsets)
	self^ = {}
}

@(require_results)
variable_anchor_offset_collection_equal :: proc(a, b: ^Variable_Anchor_Offset_Collection) -> bool {
	return slice.equal(a.anchor_offsets[:], b.anchor_offsets[:])
}
