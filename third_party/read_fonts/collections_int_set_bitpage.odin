package mln_third_party_read_fonts

// Stores a page of bits, used inside of bitset's.

import "base:intrinsics"
import "core:fmt"
import "core:strings"

// the integer type underlying our bit set
@(private)
Element :: u64

// the number of elements in a page
@(private)
PAGE_SIZE: u32 : 8
// the length of an element in bytes
@(private = "file")
ELEM_SIZE: u32 : u32(size_of(Element))
// the length of an element in bits
@(private)
ELEM_BITS: u32 : ELEM_SIZE * 8
// mask out bits of a value not used to index into an element
@(private)
ELEM_MASK: u32 : ELEM_BITS - 1
// the number of bits in a page
@(private)
PAGE_BITS: u32 : ELEM_BITS * PAGE_SIZE
// mask out the bits of a value not used to index into a page
@(private = "file")
PAGE_MASK: u32 : PAGE_BITS - 1

// A fixed size (512 bits wide) page of bits that records integer set membership
// from `[0, 511]`.
//
// The zero value is an empty page. Compare pages with `bit_page_equal`.
@(private)
Bit_Page :: struct {
	storage: [PAGE_SIZE]Element,
	length:  u32,
}

@(private)
bit_page_recompute_length :: proc "contextless" (self: ^Bit_Page) {
	length: u32 = 0
	for elem in self.storage {
		length += u32(intrinsics.count_ones(elem))
	}
	self.length = length
}

// Returns true if this page has no members.
@(private)
bit_page_is_empty :: proc "contextless" (self: ^Bit_Page) -> bool {
	return self.length == 0
}

// Returns true if this page has any members in common with `other`.
@(private)
bit_page_intersects_set :: proc "contextless" (self: ^Bit_Page, other: ^Bit_Page) -> bool {
	for i in 0 ..< len(self.storage) {
		if (self.storage[i] & other.storage[i]) != 0 {
			return true
		}
	}
	return false
}

// Returns true if this page is a subset of `other`.
@(private)
bit_page_is_subset :: proc "contextless" (self: ^Bit_Page, other: ^Bit_Page) -> bool {
	if self.length > other.length {
		return false
	}
	for i in 0 ..< len(self.storage) {
		a, b := self.storage[i], other.storage[i]
		if (a & b) != a {
			return false
		}
	}
	return true
}

// Returns the number of members present in both `self` and `other`.
@(private)
bit_page_intersection_len :: proc "contextless" (self: ^Bit_Page, other: ^Bit_Page) -> u32 {
	count: u32 = 0
	for i in 0 ..< len(self.storage) {
		count += u32(intrinsics.count_ones(self.storage[i] & other.storage[i]))
	}
	return count
}

// TODO(garretrieger): iterator that starts after some value (similar to next in hb).
// TODO(garretrieger): reverse iterator.

// Iterator over the members of this page.
//
// The cursor borrows `self`: valid while the page is neither changed nor
// moved.
@(private)
bit_page_iter :: proc "contextless" (self: ^Bit_Page) -> Bit_Page_Iter {
	return {page = self, back = int(PAGE_SIZE)}
}

// Iterator over the members of this page starting from value.
//
// So value is included in the iterator if it's in the page.
//
// The cursor borrows `self`: valid while the page is neither changed nor
// moved.
@(private)
bit_page_iter_from :: proc "contextless" (self: ^Bit_Page, value: u32) -> Bit_Page_Iter {
	start_index := bit_page_element_index(value)
	return {page = self, start_index = start_index, value = value, front = start_index, back = int(PAGE_SIZE)}
}

// Iterator over the ranges in this page.
//
// The cursor borrows `self`: valid while the page is neither changed nor
// moved.
@(private)
bit_page_iter_ranges :: proc "contextless" (self: ^Bit_Page) -> Bitpage_Range_Iter {
	return {page = self}
}

// Returns the smallest member of this page that is `>= (value % page width)`, if any.
@(private)
bit_page_first_from :: proc "contextless" (self: ^Bit_Page, value: u32) -> (first: u32, ok: bool) {
	return bit_page_first_set_bit_from(self, value, 0)
}

// Returns the smallest value `>= (value % page width)` that is not a member of this page,
// if any.
@(private)
bit_page_first_absent_from :: proc "contextless" (self: ^Bit_Page, value: u32) -> (first: u32, ok: bool) {
	return bit_page_first_set_bit_from(self, value, max(Element))
}

// Returns the index of the first set bit at or after `(value % page width)` in the
// elements of this page, each of them xored with `flip`.
@(private = "file")
bit_page_first_set_bit_from :: #force_inline proc "contextless" (
	self: ^Bit_Page,
	value: u32,
	flip: Element,
) -> (
	first: u32,
	ok: bool,
) {
	// Clears the bits below `value` in its element.
	mask := max(Element) << (value & ELEM_MASK)
	for i in bit_page_element_index(value) ..< len(self.storage) {
		masked := (self.storage[i] ~ flip) & mask
		if masked != 0 {
			return u32(i) * ELEM_BITS + u32(intrinsics.count_trailing_zeros(masked)), true
		}
		mask = max(Element)
	}
	return 0, false
}

// Marks `(val % page width)` a member of this set and returns `true` if it is newly added.
@(private)
bit_page_insert :: #force_inline proc "contextless" (self: ^Bit_Page, val: u32) -> bool {
	el_mut := bit_page_element(self, val)
	mask := elem_index_bit_mask(val)
	is_new := (el_mut^ & mask) == 0
	el_mut^ |= mask
	self.length += u32(is_new)
	return is_new
}

// Marks all values `[first, last]` as members of this set.
@(private)
bit_page_insert_range :: proc "contextless" (self: ^Bit_Page, first: u32, last: u32) {
	first := first
	first &= PAGE_MASK
	last := last
	last &= PAGE_MASK
	first_elem_idx := first / ELEM_BITS
	last_elem_idx := last / ELEM_BITS

	added: u32
	for elem_idx in first_elem_idx ..= last_elem_idx {
		elem_start := max(first, elem_idx * ELEM_BITS) & ELEM_MASK
		elem_last := min(last, ((elem_idx + 1) * ELEM_BITS) - 1) & ELEM_MASK

		end_shift := ELEM_BITS - elem_last - 1
		mask := max(u64) << (elem_start + end_shift)
		mask = mask >> end_shift

		elem := &self.storage[elem_idx]
		added += u32(intrinsics.count_ones(mask & ~elem^))
		elem^ |= mask
	}

	self.length += added
}

// Marks all values `[first, last]` as not members of this set.
@(private)
bit_page_remove_range :: proc "contextless" (self: ^Bit_Page, first: u32, last: u32) {
	first := first
	first &= PAGE_MASK
	last := last
	last &= PAGE_MASK
	first_elem_idx := first / ELEM_BITS
	last_elem_idx := last / ELEM_BITS

	for elem_idx in first_elem_idx ..= last_elem_idx {
		elem_start := max(first, elem_idx * ELEM_BITS) & ELEM_MASK
		elem_last := min(last, ((elem_idx + 1) * ELEM_BITS) - 1) & ELEM_MASK

		end_shift := ELEM_BITS - elem_last - 1
		mask := max(u64) << (elem_start + end_shift)
		mask = ~(mask >> end_shift)

		self.storage[elem_idx] &= mask
	}

	bit_page_recompute_length(self)
}

@(private)
bit_page_clear :: proc "contextless" (self: ^Bit_Page) {
	self^ = {}
}

// Removes `(val % page width)` from this set.
@(private)
bit_page_remove :: proc "contextless" (self: ^Bit_Page, val: u32) -> bool {
	ret := bit_page_contains(self, val)
	bit_page_element(self, val)^ &= ~elem_index_bit_mask(val)
	self.length -= u32(ret)
	return ret
}

// Return true if `(val % page width)` is a member of this set.
@(private)
bit_page_contains :: proc "contextless" (self: ^Bit_Page, val: u32) -> bool {
	return (bit_page_element(self, val)^ & elem_index_bit_mask(val)) != 0
}

@(private)
bit_page_union :: proc "contextless" (a: ^Bit_Page, b: ^Bit_Page) -> Bit_Page {
	return bit_page_process(a, b, proc "contextless" (a, b: Element) -> Element {return a | b})
}

@(private)
bit_page_intersect :: proc "contextless" (a: ^Bit_Page, b: ^Bit_Page) -> Bit_Page {
	return bit_page_process(a, b, proc "contextless" (a, b: Element) -> Element {return a & b})
}

@(private)
bit_page_subtract :: proc "contextless" (a: ^Bit_Page, b: ^Bit_Page) -> Bit_Page {
	return bit_page_process(a, b, proc "contextless" (a, b: Element) -> Element {return a & ~b})
}

@(private = "file")
bit_page_process :: #force_inline proc "contextless" (
	self: ^Bit_Page,
	other: ^Bit_Page,
	op: proc "contextless" (a, b: Element) -> Element,
) -> Bit_Page {
	out: Bit_Page
	for i in 0 ..< int(PAGE_SIZE) {
		out.storage[i] = op(self.storage[i], other.storage[i])
	}
	bit_page_recompute_length(&out)
	return out
}

@(private = "file")
bit_page_element :: #force_inline proc "contextless" (self: ^Bit_Page, value: u32) -> ^Element {
	return &self.storage[bit_page_element_index(value)]
}

@(private = "file")
bit_page_element_index :: #force_inline proc "contextless" (value: u32) -> int {
	return (int(value) & int(PAGE_MASK)) / int(ELEM_BITS)
}

// returns the bit to set in an element for this value
@(private = "file")
elem_index_bit_mask :: #force_inline proc "contextless" (value: u32) -> Element {
	return 1 << (value & ELEM_MASK)
}

// The indices of the set bits of one element, from both ends.
@(private)
Bitpage_Iter :: struct {
	val:            Element,
	forward_index:  i32,
	backward_index: i32,
}

@(private)
bitpage_iter_make :: proc "contextless" (elem: Element) -> Bitpage_Iter {
	return {val = elem, backward_index = i32(ELEM_BITS) - 1}
}

// Construct an iterator that starts at `index`
//
// Specifically if `index` bit is set it will be returned on the first call to `next()`.
@(private)
bitpage_iter_from :: proc "contextless" (elem: Element, index: u32) -> Bitpage_Iter {
	return {
		val            = elem,
		forward_index  = i32(index), // index is at most 63
		backward_index = i32(ELEM_BITS) - 1,
	}
}

@(private)
bitpage_iter_next :: proc "contextless" (self: ^Bitpage_Iter) -> (item: u32, ok: bool) {
	if self.forward_index > self.backward_index {
		return 0, false
	}
	mask := (u64(1) << u32(self.forward_index)) - 1
	masked := self.val & ~mask
	next_index := i32(intrinsics.count_trailing_zeros(masked))
	if next_index > self.backward_index {
		return 0, false
	}
	self.forward_index = next_index + 1
	return u32(next_index), true
}

@(private)
bitpage_iter_next_back :: proc "contextless" (self: ^Bitpage_Iter) -> (item: u32, ok: bool) {
	if self.backward_index < self.forward_index {
		return 0, false
	}

	shift := u32(self.backward_index) + 1
	mask := (u64(1) << shift) - 1 if shift < 64 else max(Element)
	masked := self.val & mask
	next_index := i32(ELEM_BITS) - i32(intrinsics.count_leading_zeros(masked)) - 1
	if next_index < self.forward_index {
		return 0, false
	}
	self.backward_index = next_index - 1
	return u32(next_index), true
}

// The runs of consecutive members of a page.
@(private)
Bitpage_Range_Iter :: struct {
	page:                ^Bit_Page, // Borrowed: valid while the page is neither changed nor moved.
	next_value_to_check: u32,
}

@(private = "file")
bitpage_range_iter_next_range_in_element :: proc "contextless" (
	self: ^Bitpage_Range_Iter,
) -> (
	start: u32,
	end: u32,
	ok: bool,
) {
	if self.next_value_to_check >= PAGE_BITS {
		return 0, 0, false
	}

	element := bit_page_element(self.page, self.next_value_to_check)^
	element_bit := u64(self.next_value_to_check & ELEM_MASK)
	major := self.next_value_to_check & ~ELEM_MASK

	mask := ~((u64(1) << element_bit) - 1)
	range_start := u32(intrinsics.count_trailing_zeros(element & mask))
	if range_start == ELEM_BITS {
		// There's no remaining values in this element.
		return 0, 0, false
	}

	mask = (u64(1) << range_start) - 1
	range_end := u32(intrinsics.count_trailing_zeros(~(element | mask))) - 1

	return major + range_start, major + range_end, true
}

// The next range, `start..=end`.
@(private)
bitpage_range_iter_next :: proc "contextless" (self: ^Bitpage_Range_Iter) -> (start: u32, end: u32, ok: bool) {
	current_start, current_end, current_ok := bitpage_range_iter_next_range_in_element(self)
	for {
		element_end := (self.next_value_to_check & ~ELEM_MASK) + ELEM_BITS - 1
		if !current_ok {
			// No more ranges in the current element, move to the next one.
			self.next_value_to_check = element_end + 1
			if self.next_value_to_check < PAGE_BITS {
				current_start, current_end, current_ok = bitpage_range_iter_next_range_in_element(self)
				continue
			}
			return 0, 0, false
		}
		range_start, range_end := current_start, current_end

		self.next_value_to_check = range_end + 1
		if range_end == element_end {
			continuation_start, continuation_end, continuation_ok := bitpage_range_iter_next_range_in_element(self)
			if continuation_ok && continuation_start == element_end + 1 {
				current_start, current_end, current_ok = range_start, continuation_end, true
				continue
			}
		}

		break
	}

	return current_start, current_end, current_ok
}

// Compares the bits, not the cached length.
@(private)
bit_page_equal :: proc "contextless" (self: ^Bit_Page, other: ^Bit_Page) -> bool {
	return self.storage == other.storage
}

// Adds the page to the hash `state` through `write`: the number of elements as
// a `u64`, then the elements, each little-endian.
@(private)
bit_page_hash :: proc(self: ^Bit_Page, state: ^$H, write: proc(state: ^H, bytes: []u8)) {
	length := u64le(len(self.storage))
	write(state, ([^]u8)(&length)[:size_of(length)])
	storage: [PAGE_SIZE]u64le
	for elem, i in self.storage {
		storage[i] = u64le(elem)
	}
	write(state, ([^]u8)(&storage)[:size_of(storage)])
}

// Writes the page's members as a list, `[1, 2, 3]`.
@(private)
bit_page_debug_format :: proc(b: ^strings.Builder, self: ^Bit_Page) {
	strings.write_byte(b, '[')
	it := bit_page_iter(self)
	first := true
	for v in bit_page_iter_next(&it) {
		if !first {
			strings.write_string(b, ", ")
		}
		first = false
		fmt.sbprintf(b, "%d", v)
	}
	strings.write_byte(b, ']')
}

// The cursor of `bit_page_iter` and `bit_page_iter_from`. Iterates from both
// ends.
@(private)
Bit_Page_Iter :: struct {
	page:        ^Bit_Page, // Borrowed: valid while the page is neither changed nor moved.
	// The element `iter_from` starts in, and the value it starts at.
	start_index: int,
	value:       u32,
	// The elements not yet visited by either end: `front..<back`.
	front:       int,
	back:        int,
	// The element that each end is in, and the value of its first bit.
	front_iter:  Bitpage_Iter,
	front_base:  u32,
	has_front:   bool,
	back_iter:   Bitpage_Iter,
	back_base:   u32,
	has_back:    bool,
}

// The inner iterator of element `i`.
@(private = "file")
bit_page_iter_inner :: proc "contextless" (self: ^Bit_Page_Iter, i: int) -> (it: Bitpage_Iter, base: u32) {
	elem := self.page.storage[i]
	base = u32(i) * ELEM_BITS
	if self.start_index == i {
		return bitpage_iter_from(elem, self.value & ELEM_MASK), base
	}
	return bitpage_iter_make(elem), base
}

@(private)
bit_page_iter_next :: proc "contextless" (self: ^Bit_Page_Iter) -> (item: u32, ok: bool) {
	elements: for {
		if self.has_front {
			if idx, idx_ok := bitpage_iter_next(&self.front_iter); idx_ok {
				return self.front_base + idx, true
			}
			self.has_front = false
		}
		for self.front < self.back {
			i := self.front
			self.front += 1
			if self.page.storage[i] != 0 {
				self.front_iter, self.front_base = bit_page_iter_inner(self, i)
				self.has_front = true
				continue elements
			}
		}
		if self.has_back {
			if idx, idx_ok := bitpage_iter_next(&self.back_iter); idx_ok {
				return self.back_base + idx, true
			}
			self.has_back = false
		}
		return 0, false
	}
}

@(private)
bit_page_iter_next_back :: proc "contextless" (self: ^Bit_Page_Iter) -> (item: u32, ok: bool) {
	elements: for {
		if self.has_back {
			if idx, idx_ok := bitpage_iter_next_back(&self.back_iter); idx_ok {
				return self.back_base + idx, true
			}
			self.has_back = false
		}
		for self.back > self.front {
			self.back -= 1
			i := self.back
			if self.page.storage[i] != 0 {
				self.back_iter, self.back_base = bit_page_iter_inner(self, i)
				self.has_back = true
				continue elements
			}
		}
		if self.has_front {
			if idx, idx_ok := bitpage_iter_next_back(&self.front_iter); idx_ok {
				return self.front_base + idx, true
			}
			self.has_front = false
		}
		return 0, false
	}
}
