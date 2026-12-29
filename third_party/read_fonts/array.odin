package mln_third_party_read_fonts

// Arrays whose items have a size that is known only at run time.

import "base:intrinsics"

// An array whose items size is not known at compile time.
//
// `font_read_at_read_at` and `compute_size` must have a member for `T`.
//
// At runtime, `args` are provided which will be used to compute the size of
// each item; this size is then used to compute the positions of the items
// within the underlying data, from which they will be read lazily.
//
// The data is the whole enclosing extent rather than a slice at the array, so
// an item that resolves offsets against the enclosing table still can.
Computed_Array :: struct($T: typeid, $A: typeid) {
	// the length of each item
	item_len: int,
	len:      int,
	// the position of the first item within `data`
	start:    int,
	data:     Font_Data,
	args:     A,
}

// The array of the items in `range` of `data`. Fails if `range` is not within
// `data`.
computed_array_make :: proc(
	$T: typeid,
	data: Font_Data,
	range: Range(int),
	args: $A,
) -> (
	value: Computed_Array(T, A),
	err: Read_Error,
) {
	item_len := compute_size(T, args) or_return
	// the whole range must be present, as it was when this was built from
	// data already sliced to it
	if range.start < 0 || range.start > range.end || range.end > len(data.bytes) {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	available := range.end - range.start
	len_ := available / item_len if item_len != 0 else 0
	return Computed_Array(T, A) {
			item_len = item_len,
			len = representable_len(range.start, item_len, len_),
			start = range.start,
			data = data,
			args = args,
		},
		nil
}

computed_array_is_empty :: proc(self: ^Computed_Array($T, $A)) -> bool {
	return self.len == 0
}

Computed_Array_Iter :: struct($T: typeid, $A: typeid) {
	data:       Font_Data,
	args:       A,
	item_len:   int,
	remaining:  int,
	item_start: int,
}

computed_array_iter :: proc(self: ^Computed_Array($T, $A)) -> Computed_Array_Iter(T, A) {
	// `computed_array_make` bounded the length so that every offset below,
	// including the one computed past the last item, is representable; each
	// step is then a plain add.
	return {
		data = self.data,
		args = self.args,
		item_len = self.item_len,
		remaining = self.len,
		item_start = self.start,
	}
}

computed_array_iter_next :: proc(it: ^Computed_Array_Iter($T, $A)) -> (value: T, err: Read_Error, ok: bool) {
	if it.remaining <= 0 {
		return
	}
	it.remaining -= 1
	value, err = font_read_at_read_at(T, it.data, it.item_start, it.args)
	// bounded by representable_len
	it.item_start += it.item_len
	return value, err, true
}

computed_array_get :: proc(self: ^Computed_Array($T, $A), idx: int) -> (value: T, err: Read_Error) {
	if idx < 0 || idx >= self.len {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	start, mul_overflow := intrinsics.overflow_mul(idx, self.item_len)
	item_start, add_overflow := intrinsics.overflow_add(start, self.start)
	if mul_overflow || add_overflow {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	return font_read_at_read_at(T, self.data, item_start, self.args)
}

// The number of items whose offsets are representable.
//
// Item `i` sits at `start + i * item_len`, and walking the array computes one
// offset past the last item, so this is the largest `len` for which
// `start + len * item_len` does not overflow. Establishing it once up front
// lets iteration be a plain add per step.
//
// An array built by `computed_array_make` is already within this bound: its
// last offset is `range.end`, which had to be a valid index into `data`.
@(private)
representable_len :: proc "contextless" (start: int, item_len: int, len_: int) -> int {
	if item_len == 0 {
		return len_
	}
	// `start` is not negative, so this cannot underflow
	max_len := (max(int) - start) / item_len
	return min(len_, max_len)
}

// Reads the item at `offset` of `data`, for a type that is read from data
// sliced to it. The `// impl(FontReadAt)` procs of such types return it.
@(private)
impl_font_read_at :: proc($T: typeid, data: Font_Data, offset: int, args: $A) -> (value: T, err: Read_Error) {
	len_ := compute_size(T, args) or_return
	end, overflow := intrinsics.overflow_add(offset, len_)
	if overflow {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	item := require_in_bounds(font_data_slice(data, {offset, end})) or_return
	return font_read_read_with_args(T, item, args)
}

// An array of items of non-uniform length.
//
// Random access into this array cannot be especially efficient, since it
// requires a linear scan.
Var_Len_Array :: struct($T: typeid) {
	data: Font_Data,
}

// Return the item at the provided index.
//
// # Performance
//
// Determining the position of an item in this collection requires looking
// at all the preceding items; that is, it is `O(n)` instead of `O(1)` as
// it would be for a `[dynamic]T`.
//
// As a consequence, calling this method in a loop could potentially be
// very slow. If this is something you need to do, it will probably be
// much faster to first collect all the items into a `[dynamic]T` beforehand,
// and then fetch them from there.
var_len_array_get :: proc(self: ^Var_Len_Array($T), idx: int) -> (value: T, err: Read_Error, ok: bool) {
	if font_data_is_empty(self.data) {
		return
	}
	pos := 0
	for _ in 0 ..< idx {
		item_len := var_size_read_len_at(T, self.data, pos) or_return
		next, overflow := intrinsics.overflow_add(pos, item_len)
		if overflow {
			return
		}
		pos = next
	}
	len_ := var_size_read_len_at(T, self.data, pos) or_return
	end, overflow := intrinsics.overflow_add(pos, len_)
	if overflow {
		return
	}
	item_data := font_data_slice(self.data, {pos, end}) or_return
	value, err = font_read_read(T, item_data)
	return value, err, true
}

Var_Len_Array_Iter :: struct($T: typeid) {
	data: Font_Data,
}

// Return an iterator over this array's items.
var_len_array_iter :: proc(self: ^Var_Len_Array($T)) -> Var_Len_Array_Iter(T) {
	return {data = self.data}
}

var_len_array_iter_next :: proc(it: ^Var_Len_Array_Iter($T)) -> (value: T, err: Read_Error, ok: bool) {
	if font_data_is_empty(it.data) {
		return
	}

	item_len := var_size_read_len_at(T, it.data, 0) or_return
	// If the length is 0 then then it's not useful to continue
	// iteration. The subsequent read will probably fail but if
	// the user is skipping malformed elements (which is common)
	// this this iterator will continue forever.
	if item_len == 0 {
		return
	}
	item_data := font_data_take_up_to(&it.data, item_len) or_return
	value, err = font_read_read(T, item_data)
	return value, err, true
}

// impl(FontRead)
var_len_array_read_with_args :: proc(
	$T: typeid/Var_Len_Array($E),
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) {
	return {data = data}, nil
}

// Reads `args` items of `E` at the start of `data`.
// impl(FontRead)
slice_read_with_args :: proc($T: typeid/[]$E, data: Font_Data, args: u16) -> (value: T, err: Read_Error) {
	len_, overflow := intrinsics.overflow_mul(int(args), size_of(E))
	if overflow {
		return nil, Read_Error_Out_Of_Bounds{}
	}
	return font_data_read_array(data, E, {0, len_})
}

// Helper to retrieve a pair of items from a slice, returning an error
// if the second index overflows or if either index is out of bounds.
@(private)
get_pair :: proc(s: []$T, idx: int) -> (pair: ^[2]T, err: Read_Error) {
	if idx < 0 || idx > len(s) {
		return nil, Read_Error_Out_Of_Bounds{}
	}
	rest := s[idx:]
	if len(rest) < 2 {
		return nil, Read_Error_Out_Of_Bounds{}
	}
	return (^[2]T)(raw_data(rest)), nil
}
