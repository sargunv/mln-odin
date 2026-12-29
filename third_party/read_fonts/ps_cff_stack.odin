package mln_third_party_read_fonts

// Operand stack for CFF/CFF2 parsing.

import font_types "mln:third_party/font_types"

// Maximum size of the operand stack.
//
// "Operators in Top DICT, Font DICTs, Private DICTs and CharStrings may be
// preceded by up to a maximum of 513 operands."
//
// <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2#table-9-top-dict-operator-entries>
@(private)
MAX_STACK :: 513

// Operand stack for DICTs and charstrings.
//
// The operand stack can contain either 32-bit integers or 16.16 fixed point
// values. The type is known when pushing to the stack and the expected type is
// also known (based on the operator) when reading from the stack, so the
// conversion is performed on demand at read time.
//
// Storing the entries as a union would require 8 bytes each and since these
// objects are created on the _stack_, we reduce the required size by storing
// the entries in parallel arrays holding the raw 32-bit value and a flag that
// tracks which values are fixed point.
//
// The zero value is an empty stack.
@(private)
Stack :: struct {
	values:         [MAX_STACK]i32,
	value_is_fixed: [MAX_STACK]bool,
	top:            int,
}

@(private)
stack_is_empty :: proc(self: ^Stack) -> bool {
	return self.top == 0
}

// Returns true if the number of elements on the stack is odd.
//
// Used for processing some charstring operators where an odd
// count represents the presence of the glyph advance width at the
// bottom of the stack.
@(private)
stack_len_is_odd :: proc(self: ^Stack) -> bool {
	return self.top & 1 != 0
}

@(private)
stack_clear :: proc(self: ^Stack) {
	self.top = 0
}

// Swaps the top two elements.
@(private)
stack_exch :: proc(self: ^Stack) -> Error {
	if self.top < 2 {
		return .Invalid_Operation
	}
	a := self.top - 1
	b := a - 1
	self.values[a], self.values[b] = self.values[b], self.values[a]
	self.value_is_fixed[a], self.value_is_fixed[b] = self.value_is_fixed[b], self.value_is_fixed[a]
	return .None
}

// Pushes `number`: an `i32` or a `font_types.Fixed`.
@(private)
stack_push :: proc(self: ^Stack, number: Number) -> Error {
	switch value in number {
	case i32:
		return stack_push_impl(self, value, false)
	case font_types.Fixed:
		return stack_push_impl(self, i32(value), true)
	}
	return .None
}

// Sets the element at `index` to the given `number`.
@(private)
stack_set :: proc(self: ^Stack, index: int, number: Number) -> Error {
	if index >= self.top {
		return .Limit_Exceeded
	}
	switch value in number {
	case i32:
		self.value_is_fixed[index] = false
		self.values[index] = value
	case font_types.Fixed:
		self.value_is_fixed[index] = true
		self.values[index] = i32(value)
	}
	return .None
}

// Drops `n` elements from the top of the stack.
//
// If `n` is greater than the length of the stack, this simply acts as
// a clear operation.
@(private)
stack_drop :: proc(self: ^Stack, n: int) {
	self.top = usize_saturating_sub(self.top, n)
}

// Returns the 32-bit integer at the given index on the stack.
//
// Will return an error if the value at that index was not pushed as an
// integer.
@(private)
stack_get_i32 :: proc(self: ^Stack, index: int) -> (value: i32, err: Error) {
	// FreeType just returns 0 for OOB access
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psstack.c#L143>
	if index < 0 || index >= len(self.values) {
		return 0, .None
	}
	value = self.values[index]
	if self.value_is_fixed[index] {
		// FreeType returns an error here rather than converting
		// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psstack.c#L145>
		return 0, .Invalid_Operation
	}
	return value, .None
}

// Returns the 16.16 fixed point value at the given index on the stack.
//
// If the value was pushed as an integer, it will be automatically
// converted to 16.16 fixed point.
@(private)
stack_get_fixed :: proc(self: ^Stack, index: int) -> (value: font_types.Fixed, err: Error) {
	// FreeType just returns 0 for OOB access
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psstack.c#L193>
	if index < 0 || index >= len(self.values) {
		return font_types.FIXED_ZERO, .None
	}
	raw := self.values[index]
	if self.value_is_fixed[index] {
		return font_types.Fixed(raw), .None
	}
	return font_types.fixed_from_i32(raw), .None
}

// Pops a 32-bit integer from the top of stack.
//
// Will return an error if the top value on the stack was not pushed as an
// integer.
@(private)
stack_pop_i32 :: proc(self: ^Stack) -> (value: i32, err: Error) {
	i := stack_pop(self) or_return
	return stack_get_i32(self, i)
}

// Pops a 16.16 fixed point value from the top of the stack.
//
// If the value was pushed as an integer, it will be automatically
// converted to 16.16 fixed point.
@(private)
stack_pop_fixed :: proc(self: ^Stack) -> (value: font_types.Fixed, err: Error) {
	i := stack_pop(self) or_return
	return stack_get_fixed(self, i)
}

// The cursor of `stack_fixed_values`.
@(private)
Stack_Fixed_Values_Iter :: struct {
	stack: ^Stack, // Borrowed: valid while the stack is neither changed nor moved.
	index: int,
}

// Returns an iterator yielding all elements on the stack
// as 16.16 fixed point values.
//
// Used to read array style DICT entries such as blue values,
// font matrix and font bounding box.
@(private)
stack_fixed_values :: proc(self: ^Stack) -> Stack_Fixed_Values_Iter {
	return {stack = self}
}

@(private)
stack_fixed_values_iter_next :: proc(it: ^Stack_Fixed_Values_Iter) -> (value: font_types.Fixed, ok: bool) {
	if it.index >= it.stack.top {
		return
	}
	raw := it.stack.values[it.index]
	value = font_types.Fixed(raw) if it.stack.value_is_fixed[it.index] else font_types.fixed_from_i32(raw)
	it.index += 1
	return value, true
}

// Returns an array of `N` 16.16 fixed point values starting at
// `first_index`.
@(private)
stack_fixed_array :: proc(self: ^Stack, $N: int, first_index: int) -> (result: [N]font_types.Fixed, err: Error) {
	end := first_index + N
	// FreeType doesn't have an equivalent to this function but always
	// returns 0 on failure so we take the maximum valid range and
	// pad the remainder with zeros
	range := Range(int){min(first_index, self.top), min(end, self.top)}
	dest := 0
	for i := range.start; i < range.end && dest < N; i += 1 {
		raw := self.values[i]
		result[dest] = font_types.Fixed(raw) if self.value_is_fixed[i] else font_types.fixed_from_i32(raw)
		dest += 1
	}
	return result, .None
}

// Apply a prefix sum to decode delta-encoded numbers.
//
// "The second and subsequent numbers in a delta are encoded as the
// difference between successive values."
//
// Roughly equivalent to the FreeType logic at
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/cff/cffparse.c#L1431>
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2#table-6-operand-types>
@(private)
stack_apply_delta_prefix_sum :: proc(self: ^Stack) {
	if self.top <= 1 {
		return
	}
	sum := font_types.FIXED_ZERO
	for i in 0 ..< self.top {
		raw := self.values[i]
		// See <https://github.com/googlefonts/fontations/issues/1193>
		// The "DIN Alternate" font contains incorrect blue values
		// that cause an overflow in this computation. FreeType does
		// not use checked arithmetic, so the sum has to wrap to produce
		// matching outlines.
		sum += font_types.Fixed(raw) if self.value_is_fixed[i] else font_types.fixed_from_i32(raw)
		self.values[i] = i32(sum)
		self.value_is_fixed[i] = true
	}
}

// Apply the `blend` operator.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2charstr#syntax-for-font-variations-support-operators>
@(private)
stack_apply_blend :: proc(self: ^Stack, blend_state: ^Blend_State) -> Error {
	// When the blend operator is invoked, the stack will contain a set
	// of target values, followed by sets of deltas for those values for
	// each variation region, followed by the count of target values.
	//
	// For example, if we're blending two target values across three
	// variation regions, the stack would be setup as follows (parentheses
	// added to signify grouping of deltas):
	//
	// value_0 value_1 (delta_0_0 delta_0_1 delta_0_2) (delta_1_0 delta_1_1 delta_1_2) 2
	//
	// where delta_i_j represents the delta for value i and region j.
	//
	// We compute the scalars for each region, multiply them by the
	// associated deltas and add the result to the respective target value.
	// Then the stack is popped so only the final target values remain.
	count := stack_pop_i32(self) or_return
	// A negative count is larger than any stack.
	if count < 0 || int(count) > self.top {
		return .Invalid_Operation
	}
	target_value_count := int(count)
	region_count := blend_state_region_count(blend_state) or_return
	// We expect at least `target_value_count * (region_count + 1)`
	// elements on the stack.
	operand_count := target_value_count * (region_count + 1)
	if self.top < operand_count {
		return .Invalid_Operation
	}
	// The stack may contain more elements than necessary, so keep track of
	// our active range.
	start := self.top - operand_count
	end := start + operand_count
	// For simplicity, convert all elements to fixed up front.
	for i in start ..< end {
		if !self.value_is_fixed[i] {
			self.values[i] = i32(font_types.fixed_from_i32(self.values[i]))
			self.value_is_fixed[i] = true
		}
	}
	values := self.values[start:start + target_value_count]
	deltas := self.values[start + target_value_count:]
	// Note: we specifically loop over scalars in the outer loop to avoid
	// computing them more than once in the case that we overflow our
	// precomputed cache.
	scalars := blend_state_scalars(blend_state) or_return
	region_ix := 0
	for scalar, scalar_err in blend_state_scalars_iter_next(&scalars) {
		defer region_ix += 1
		if scalar_err != .None {
			return scalar_err
		}
		// We could omit these in `blend_state_scalars` but that would
		// significantly reduce the clarity of the iterator. Do the simple thing
		// here instead.
		if scalar == font_types.FIXED_ZERO {
			continue
		}
		for &value, value_ix in values {
			delta_ix := (region_count * value_ix) + region_ix
			delta := font_types.Fixed(deltas[delta_ix])
			value = i32(font_types.Fixed(value) + font_types.fixed_mul(delta, scalar))
		}
	}
	self.top = start + target_value_count
	return .None
}

// Rotates the top `count` values by `shift` places, toward the top.
//
// A count below two leaves the stack alone, as does a shift that is a
// whole number of turns. A count the stack cannot supply is an error.
@(private)
stack_roll :: proc(self: ^Stack, count: i32, shift: i32) -> Error {
	if count < 2 {
		return .None
	}
	count_ := int(count)
	if count_ > self.top {
		return .Invalid_Operation
	}
	offset := self.top - count_
	shift := shift
	if shift < 0 {
		shift = -((-shift) % count) // Wraps: min(i32) turns the other way.
	} else {
		shift %= count
	}
	if shift == 0 {
		return .None
	}
	// Two temporaries suffice: carry one value while its place is filled
	// by the last, walking the cycle the shift describes.
	start_idx, idx := i32(-1), i32(-1)
	last_value: i32
	last_is_fixed: bool
	for _ in 0 ..< count_ {
		if start_idx == idx {
			start_idx += 1
			idx = start_idx
			u := offset + int(idx)
			last_value, last_is_fixed = self.values[u], self.value_is_fixed[u]
		}
		idx += shift
		if idx >= count {
			idx -= count
		} else if idx < 0 {
			idx += count
		}
		u := offset + int(idx)
		tmp_value, tmp_is_fixed := self.values[u], self.value_is_fixed[u]
		self.values[u] = last_value
		self.value_is_fixed[u] = last_is_fixed
		last_value, last_is_fixed = tmp_value, tmp_is_fixed
	}
	return .None
}

// Pops the top two elements from the stack and pushes the quotient.
//
// Implements special behavior for Type1 fonts to handle the case of
// integers greater than 32k per FreeType.
@(private)
stack_div :: proc(self: ^Stack, is_type1: bool) -> Error {
	b_idx := stack_pop(self) or_return
	a_idx := stack_pop(self) or_return
	if !self.value_is_fixed[a_idx] {
		// In type1 fonts, we can end up with an integer greater than
		// 32k. In this case, FT just reinterprets both as fixed point
		// and divides: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/psaux/psintrp.c#L1594>
		a_int := stack_get_i32(self, a_idx) or_return
		if is_type1 && !(-32000 <= a_int && a_int <= 32000) {
			b_int := stack_get_i32(self, b_idx) or_return
			return stack_push(self, font_types.fixed_div(font_types.Fixed(a_int), font_types.Fixed(b_int)))
		}
	}
	a := stack_get_fixed(self, a_idx) or_return
	b := stack_get_fixed(self, b_idx) or_return
	return stack_push(self, font_types.fixed_div(a, b))
}

@(private = "file")
stack_push_impl :: proc(self: ^Stack, value: i32, is_fixed: bool) -> Error {
	if self.top == MAX_STACK {
		return .Limit_Exceeded
	}
	self.values[self.top] = value
	self.value_is_fixed[self.top] = is_fixed
	self.top += 1
	return .None
}

@(private = "file")
stack_pop :: proc(self: ^Stack) -> (index: int, err: Error) {
	if self.top > 0 {
		self.top -= 1
		return self.top, .None
	}
	return 0, .None
}

// Either a signed 32-bit integer or a 16.16 fixed point number.
//
// This represents the CFF "number" operand type. See "Table 6 Operand Types" at
// <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5176.CFF.pdf>
Number :: union #no_nil {
	i32,
	font_types.Fixed,
}
