package mln_third_party_mlt_core

import "core:slice"
import "core:strings"
import "mln:support"

// Every staged column below is a value tree built from one allocator, which its
// `_destroy` and `_clone` take; its `[dynamic]` arrays free themselves through
// the allocator they record.

// Staged property column (encode-side, fully owned).
//
// Unlike `Parsed_Property` (decode-side, potentially borrowed), all string
// names and corpus data are owned strings.
Staged_Property :: union #no_nil {
	Staged_Scalar(bool),
	Staged_Scalar(i8),
	Staged_Scalar(u8),
	Staged_Scalar(i32),
	Staged_Scalar(u32),
	Staged_Scalar(i64),
	Staged_Scalar(u64),
	Staged_Scalar(f32),
	Staged_Scalar(f64),
	Staged_Property_Str,
	Staged_Opt_Scalar(bool),
	Staged_Opt_Scalar(i8),
	Staged_Opt_Scalar(u8),
	Staged_Opt_Scalar(i32),
	Staged_Opt_Scalar(u32),
	Staged_Opt_Scalar(i64),
	Staged_Opt_Scalar(u64),
	Staged_Opt_Scalar(f32),
	Staged_Opt_Scalar(f64),
	Staged_Property_Opt_Str,
	Staged_Shared_Dict,
}

Staged_Property_Str :: distinct Staged_Strings
Staged_Property_Opt_Str :: distinct Staged_Strings

// The number of variants of `Staged_Property`.
STAGED_PROPERTY_COUNT :: 21

@(require_results)
staged_property_feature_count :: proc(self: ^Staged_Property) -> int {
	switch &s in self {
	case Staged_Scalar(bool):
		return len(s.values)
	case Staged_Scalar(i8):
		return len(s.values)
	case Staged_Scalar(u8):
		return len(s.values)
	case Staged_Scalar(i32):
		return len(s.values)
	case Staged_Scalar(u32):
		return len(s.values)
	case Staged_Scalar(i64):
		return len(s.values)
	case Staged_Scalar(u64):
		return len(s.values)
	case Staged_Scalar(f32):
		return len(s.values)
	case Staged_Scalar(f64):
		return len(s.values)
	case Staged_Property_Str:
		return len((^Staged_Strings)(&s).lengths)
	case Staged_Property_Opt_Str:
		return len((^Staged_Strings)(&s).lengths)
	case Staged_Opt_Scalar(bool):
		return len(s.presence)
	case Staged_Opt_Scalar(i8):
		return len(s.presence)
	case Staged_Opt_Scalar(u8):
		return len(s.presence)
	case Staged_Opt_Scalar(i32):
		return len(s.presence)
	case Staged_Opt_Scalar(u32):
		return len(s.presence)
	case Staged_Opt_Scalar(i64):
		return len(s.presence)
	case Staged_Opt_Scalar(u64):
		return len(s.presence)
	case Staged_Opt_Scalar(f32):
		return len(s.presence)
	case Staged_Opt_Scalar(f64):
		return len(s.presence)
	case Staged_Shared_Dict:
		return staged_shared_dict_feature_count(&s)
	}
	return 0
}

// The variant's name in snake case.
@(require_results)
staged_property_static_str :: proc(self: ^Staged_Property) -> string {
	switch _ in self {
	case Staged_Scalar(bool):
		return "bool"
	case Staged_Scalar(i8):
		return "i8"
	case Staged_Scalar(u8):
		return "u8"
	case Staged_Scalar(i32):
		return "i32"
	case Staged_Scalar(u32):
		return "u32"
	case Staged_Scalar(i64):
		return "i64"
	case Staged_Scalar(u64):
		return "u64"
	case Staged_Scalar(f32):
		return "f32"
	case Staged_Scalar(f64):
		return "f64"
	case Staged_Property_Str:
		return "str"
	case Staged_Opt_Scalar(bool):
		return "opt_bool"
	case Staged_Opt_Scalar(i8):
		return "opt_i8"
	case Staged_Opt_Scalar(u8):
		return "opt_u8"
	case Staged_Opt_Scalar(i32):
		return "opt_i32"
	case Staged_Opt_Scalar(u32):
		return "opt_u32"
	case Staged_Opt_Scalar(i64):
		return "opt_i64"
	case Staged_Opt_Scalar(u64):
		return "opt_u64"
	case Staged_Opt_Scalar(f32):
		return "opt_f32"
	case Staged_Opt_Scalar(f64):
		return "opt_f64"
	case Staged_Property_Opt_Str:
		return "opt_str"
	case Staged_Shared_Dict:
		return "shared_dict"
	}
	return ""
}

// Frees the column, whose strings came from `allocator`.
staged_property_destroy :: proc(self: ^Staged_Property, allocator := context.allocator) {
	switch &v in self {
	case Staged_Scalar(bool):
		staged_scalar_destroy(&v, allocator)
	case Staged_Scalar(i8):
		staged_scalar_destroy(&v, allocator)
	case Staged_Scalar(u8):
		staged_scalar_destroy(&v, allocator)
	case Staged_Scalar(i32):
		staged_scalar_destroy(&v, allocator)
	case Staged_Scalar(u32):
		staged_scalar_destroy(&v, allocator)
	case Staged_Scalar(i64):
		staged_scalar_destroy(&v, allocator)
	case Staged_Scalar(u64):
		staged_scalar_destroy(&v, allocator)
	case Staged_Scalar(f32):
		staged_scalar_destroy(&v, allocator)
	case Staged_Scalar(f64):
		staged_scalar_destroy(&v, allocator)
	case Staged_Property_Str:
		staged_strings_destroy((^Staged_Strings)(&v), allocator)
	case Staged_Opt_Scalar(bool):
		staged_opt_scalar_destroy(&v, allocator)
	case Staged_Opt_Scalar(i8):
		staged_opt_scalar_destroy(&v, allocator)
	case Staged_Opt_Scalar(u8):
		staged_opt_scalar_destroy(&v, allocator)
	case Staged_Opt_Scalar(i32):
		staged_opt_scalar_destroy(&v, allocator)
	case Staged_Opt_Scalar(u32):
		staged_opt_scalar_destroy(&v, allocator)
	case Staged_Opt_Scalar(i64):
		staged_opt_scalar_destroy(&v, allocator)
	case Staged_Opt_Scalar(u64):
		staged_opt_scalar_destroy(&v, allocator)
	case Staged_Opt_Scalar(f32):
		staged_opt_scalar_destroy(&v, allocator)
	case Staged_Opt_Scalar(f64):
		staged_opt_scalar_destroy(&v, allocator)
	case Staged_Property_Opt_Str:
		staged_strings_destroy((^Staged_Strings)(&v), allocator)
	case Staged_Shared_Dict:
		staged_shared_dict_destroy(&v, allocator)
	}
	self^ = Staged_Scalar(bool){}
}

// Returns memory from `allocator`; free it with `staged_property_destroy`.
@(require_results)
staged_property_clone :: proc(self: ^Staged_Property, allocator := context.allocator) -> Staged_Property {
	switch &v in self {
	case Staged_Scalar(bool):
		return staged_scalar_clone(&v, allocator)
	case Staged_Scalar(i8):
		return staged_scalar_clone(&v, allocator)
	case Staged_Scalar(u8):
		return staged_scalar_clone(&v, allocator)
	case Staged_Scalar(i32):
		return staged_scalar_clone(&v, allocator)
	case Staged_Scalar(u32):
		return staged_scalar_clone(&v, allocator)
	case Staged_Scalar(i64):
		return staged_scalar_clone(&v, allocator)
	case Staged_Scalar(u64):
		return staged_scalar_clone(&v, allocator)
	case Staged_Scalar(f32):
		return staged_scalar_clone(&v, allocator)
	case Staged_Scalar(f64):
		return staged_scalar_clone(&v, allocator)
	case Staged_Property_Str:
		return Staged_Property_Str(staged_strings_clone((^Staged_Strings)(&v), allocator))
	case Staged_Opt_Scalar(bool):
		return staged_opt_scalar_clone(&v, allocator)
	case Staged_Opt_Scalar(i8):
		return staged_opt_scalar_clone(&v, allocator)
	case Staged_Opt_Scalar(u8):
		return staged_opt_scalar_clone(&v, allocator)
	case Staged_Opt_Scalar(i32):
		return staged_opt_scalar_clone(&v, allocator)
	case Staged_Opt_Scalar(u32):
		return staged_opt_scalar_clone(&v, allocator)
	case Staged_Opt_Scalar(i64):
		return staged_opt_scalar_clone(&v, allocator)
	case Staged_Opt_Scalar(u64):
		return staged_opt_scalar_clone(&v, allocator)
	case Staged_Opt_Scalar(f32):
		return staged_opt_scalar_clone(&v, allocator)
	case Staged_Opt_Scalar(f64):
		return staged_opt_scalar_clone(&v, allocator)
	case Staged_Property_Opt_Str:
		return Staged_Property_Opt_Str(staged_strings_clone((^Staged_Strings)(&v), allocator))
	case Staged_Shared_Dict:
		return staged_shared_dict_clone(&v, allocator)
	}
	return Staged_Scalar(bool){}
}

// Whether both are the same variant with equal contents.
@(require_results)
staged_property_equal :: proc(a, b: ^Staged_Property) -> bool {
	switch &x in a {
	case Staged_Scalar(bool):
		y, ok := &b.(Staged_Scalar(bool))
		return ok && staged_scalar_equal(&x, y)
	case Staged_Scalar(i8):
		y, ok := &b.(Staged_Scalar(i8))
		return ok && staged_scalar_equal(&x, y)
	case Staged_Scalar(u8):
		y, ok := &b.(Staged_Scalar(u8))
		return ok && staged_scalar_equal(&x, y)
	case Staged_Scalar(i32):
		y, ok := &b.(Staged_Scalar(i32))
		return ok && staged_scalar_equal(&x, y)
	case Staged_Scalar(u32):
		y, ok := &b.(Staged_Scalar(u32))
		return ok && staged_scalar_equal(&x, y)
	case Staged_Scalar(i64):
		y, ok := &b.(Staged_Scalar(i64))
		return ok && staged_scalar_equal(&x, y)
	case Staged_Scalar(u64):
		y, ok := &b.(Staged_Scalar(u64))
		return ok && staged_scalar_equal(&x, y)
	case Staged_Scalar(f32):
		y, ok := &b.(Staged_Scalar(f32))
		return ok && staged_scalar_equal(&x, y)
	case Staged_Scalar(f64):
		y, ok := &b.(Staged_Scalar(f64))
		return ok && staged_scalar_equal(&x, y)
	case Staged_Property_Str:
		y, ok := &b.(Staged_Property_Str)
		return ok && staged_strings_equal((^Staged_Strings)(&x), (^Staged_Strings)(y))
	case Staged_Opt_Scalar(bool):
		y, ok := &b.(Staged_Opt_Scalar(bool))
		return ok && staged_opt_scalar_equal(&x, y)
	case Staged_Opt_Scalar(i8):
		y, ok := &b.(Staged_Opt_Scalar(i8))
		return ok && staged_opt_scalar_equal(&x, y)
	case Staged_Opt_Scalar(u8):
		y, ok := &b.(Staged_Opt_Scalar(u8))
		return ok && staged_opt_scalar_equal(&x, y)
	case Staged_Opt_Scalar(i32):
		y, ok := &b.(Staged_Opt_Scalar(i32))
		return ok && staged_opt_scalar_equal(&x, y)
	case Staged_Opt_Scalar(u32):
		y, ok := &b.(Staged_Opt_Scalar(u32))
		return ok && staged_opt_scalar_equal(&x, y)
	case Staged_Opt_Scalar(i64):
		y, ok := &b.(Staged_Opt_Scalar(i64))
		return ok && staged_opt_scalar_equal(&x, y)
	case Staged_Opt_Scalar(u64):
		y, ok := &b.(Staged_Opt_Scalar(u64))
		return ok && staged_opt_scalar_equal(&x, y)
	case Staged_Opt_Scalar(f32):
		y, ok := &b.(Staged_Opt_Scalar(f32))
		return ok && staged_opt_scalar_equal(&x, y)
	case Staged_Opt_Scalar(f64):
		y, ok := &b.(Staged_Opt_Scalar(f64))
		return ok && staged_opt_scalar_equal(&x, y)
	case Staged_Property_Opt_Str:
		y, ok := &b.(Staged_Property_Opt_Str)
		return ok && staged_strings_equal((^Staged_Strings)(&x), (^Staged_Strings)(y))
	case Staged_Shared_Dict:
		y, ok := &b.(Staged_Shared_Dict)
		return ok && staged_shared_dict_equal(&x, y)
	}
	return false
}

// Owned non-optional scalar column prepared for encoding (bool, integer, or float).
//
// Every feature in this column has a value; there are no nulls.
Staged_Scalar :: struct($T: typeid) {
	name:   string, // Owned.
	values: [dynamic]T,
}

// Frees the column, whose name came from `allocator`.
staged_scalar_destroy :: proc(self: ^Staged_Scalar($T), allocator := context.allocator) {
	delete(self.name, allocator)
	delete(self.values)
	self^ = {}
}

// Returns memory from `allocator`; free it with `staged_scalar_destroy`.
@(require_results)
staged_scalar_clone :: proc(self: ^Staged_Scalar($T), allocator := context.allocator) -> Staged_Scalar(T) {
	return Staged_Scalar(T) {
		name = strings.clone(self.name, allocator),
		values = slice.clone_to_dynamic(self.values[:], allocator),
	}
}

// A NaN equals nothing.
@(require_results)
staged_scalar_equal :: proc(a, b: ^Staged_Scalar($T)) -> bool {
	return a.name == b.name && slice.equal(a.values[:], b.values[:])
}

// Owned optional scalar column prepared for encoding (bool, integer, or float).
//
// `values` contains only the non-null (present) values in dense order.
// `presence[i]` is `true` when feature `i` has a value; the corresponding dense
// entry is `values[k]` where `k` is the count of `true` entries before index `i`.
Staged_Opt_Scalar :: struct($T: typeid) {
	name:     string, // Owned.
	presence: [dynamic]bool,
	values:   [dynamic]T,
}

// Frees the column, whose name came from `allocator`.
staged_opt_scalar_destroy :: proc(self: ^Staged_Opt_Scalar($T), allocator := context.allocator) {
	delete(self.name, allocator)
	delete(self.presence)
	delete(self.values)
	self^ = {}
}

// Returns memory from `allocator`; free it with `staged_opt_scalar_destroy`.
@(require_results)
staged_opt_scalar_clone :: proc(self: ^Staged_Opt_Scalar($T), allocator := context.allocator) -> Staged_Opt_Scalar(T) {
	return Staged_Opt_Scalar(T) {
		name = strings.clone(self.name, allocator),
		presence = slice.clone_to_dynamic(self.presence[:], allocator),
		values = slice.clone_to_dynamic(self.values[:], allocator),
	}
}

// A NaN equals nothing.
@(require_results)
staged_opt_scalar_equal :: proc(a, b: ^Staged_Opt_Scalar($T)) -> bool {
	return a.name == b.name && slice.equal(a.presence[:], b.presence[:]) && slice.equal(a.values[:], b.values[:])
}

// Owned non-optional string column prepared for encoding.
Staged_Strings :: struct {
	name:    string, // Owned.
	// Per-feature cumulative end offsets into `data` (same encoding as `Parsed_Strings.lengths`).
	lengths: [dynamic]i32,
	data:    string, // Owned.
}

// Frees the column, whose strings came from `allocator`.
staged_strings_destroy :: proc(self: ^Staged_Strings, allocator := context.allocator) {
	delete(self.name, allocator)
	delete(self.lengths)
	delete(self.data, allocator)
	self^ = {}
}

// Returns memory from `allocator`; free it with `staged_strings_destroy`.
@(require_results)
staged_strings_clone :: proc(self: ^Staged_Strings, allocator := context.allocator) -> Staged_Strings {
	return Staged_Strings {
		name = strings.clone(self.name, allocator),
		lengths = slice.clone_to_dynamic(self.lengths[:], allocator),
		data = strings.clone(self.data, allocator),
	}
}

@(require_results)
staged_strings_equal :: proc(a, b: ^Staged_Strings) -> bool {
	return a.name == b.name && slice.equal(a.lengths[:], b.lengths[:]) && a.data == b.data
}

// Owned shared-dictionary column prepared for encoding.
Staged_Shared_Dict :: struct {
	prefix: string, // Owned.
	data:   string, // Owned.
	items:  [dynamic]Staged_Shared_Dict_Item,
}

// Frees the column, whose strings came from `allocator`.
staged_shared_dict_destroy :: proc(self: ^Staged_Shared_Dict, allocator := context.allocator) {
	delete(self.prefix, allocator)
	delete(self.data, allocator)
	support.destroy_list(&self.items, staged_shared_dict_item_destroy, allocator)
	self^ = {}
}

// Returns memory from `allocator`; free it with `staged_shared_dict_destroy`.
@(require_results)
staged_shared_dict_clone :: proc(self: ^Staged_Shared_Dict, allocator := context.allocator) -> Staged_Shared_Dict {
	items := make([dynamic]Staged_Shared_Dict_Item, 0, len(self.items), allocator)
	for &item in self.items {
		append(&items, staged_shared_dict_item_clone(&item, allocator))
	}
	return Staged_Shared_Dict {
		prefix = strings.clone(self.prefix, allocator),
		data = strings.clone(self.data, allocator),
		items = items,
	}
}

@(require_results)
staged_shared_dict_equal :: proc(a, b: ^Staged_Shared_Dict) -> bool {
	if a.prefix != b.prefix || a.data != b.data || len(a.items) != len(b.items) {
		return false
	}
	for &item, i in a.items {
		if !staged_shared_dict_item_equal(&item, &b.items[i]) {
			return false
		}
	}
	return true
}

// Per-feature byte range into a staged shared dictionary corpus, or
// `DICT_RANGE_NULL` for a null.
//
// Equal `start` and `end` indicate an empty string.
Dict_Range :: struct {
	start: i32,
	end:   i32,
}

DICT_RANGE_NULL :: Dict_Range {
	start = -1,
	end   = -1,
}

// The byte span `start ..< end` of a staged shared dictionary's corpus.
Dict_Span :: struct {
	start: u32,
	end:   u32,
}

// The range from `start` to `end`, or an error when either does not fit an `i32`.
@(private)
dict_range_make :: proc(start: u32, end: u32) -> (range: Dict_Range, err: Mlt_Error) {
	start_i32 := try_from_int(i32(start), start <= u32(max(i32))) or_return
	end_i32 := try_from_int(i32(end), end <= u32(max(i32))) or_return
	return Dict_Range{start = start_i32, end = end_i32}, nil
}

// The byte span, or `ok = false` for a null.
@(private, require_results)
dict_range_span :: proc(self: Dict_Range) -> (span: Dict_Span, ok: bool) {
	if self.start < 0 || self.end < 0 {
		return {}, false
	}
	return Dict_Span{u32(self.start), u32(self.end)}, true
}

// A single child within a staged shared-dictionary column.
Staged_Shared_Dict_Item :: struct {
	suffix:       string, // Owned.
	// Per-feature byte ranges into the shared corpus.
	ranges:       [dynamic]Dict_Range,
	// It's OK to write unneeded one, but can't be false with nulls.
	has_presence: bool,
}

// Frees the item, whose suffix came from `allocator`.
staged_shared_dict_item_destroy :: proc(self: ^Staged_Shared_Dict_Item, allocator := context.allocator) {
	delete(self.suffix, allocator)
	delete(self.ranges)
	self^ = {}
}

// Returns memory from `allocator`; free it with
// `staged_shared_dict_item_destroy`.
@(require_results)
staged_shared_dict_item_clone :: proc(
	self: ^Staged_Shared_Dict_Item,
	allocator := context.allocator,
) -> Staged_Shared_Dict_Item {
	return Staged_Shared_Dict_Item {
		suffix = strings.clone(self.suffix, allocator),
		ranges = slice.clone_to_dynamic(self.ranges[:], allocator),
		has_presence = self.has_presence,
	}
}

@(require_results)
staged_shared_dict_item_equal :: proc(a, b: ^Staged_Shared_Dict_Item) -> bool {
	return a.suffix == b.suffix && slice.equal(a.ranges[:], b.ranges[:]) && a.has_presence == b.has_presence
}
