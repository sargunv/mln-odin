package mln_third_party_read_fonts

// A fast, efficient, sparse, & ordered unsigned integer (`u32`) bit set.
//
// The bitset is implemented using fixed size pages which allows it to compactly
// represent sparse membership. However, the set excels when set members are
// typically clustered together. For example when representing glyph id or
// unicode codepoint values in a font.
//
// When constructing a new `U32_Set` from an existing list of integer values the
// most efficient way to create the set is to initialize it from a sorted list
// of values with `u32_set_extend`.

import "base:intrinsics"
import "core:slice"

import "mln:support"

// log_2(PAGE_BITS)
@(private = "file")
PAGE_BITS_LOG_2: u32 : 9
#assert(1 << PAGE_BITS_LOG_2 == PAGE_BITS)

// A fast, efficient, sparse, & ordered `u32` set.
//
// Make one with `u32_set_empty`; free it with `u32_set_destroy`. The zero value
// is also an empty set, allocating from `context.allocator` once something is
// inserted. `u32_set_contains` and the `u32_set_next_*` procedures update a page
// cache through a `^U32_Set` they otherwise only read; the cache is atomic, so concurrent readers stay
// correct, but a set is not changed while another thread reads it. Crosses
// threads.
U32_Set :: struct {
	// TODO(garretrieger): consider a "small array" type instead of Vec.
	pages:               [dynamic]Bit_Page, // Owned.
	page_map:            [dynamic]Page_Info, // Owned.
	length:              u64,
	// The index in `page_map` of the page last looked up; -1 when none.
	last_page_map_index: int, // atomic
}

@(private = "file")
NO_PAGE :: -1

// Returns memory from `allocator`; free with `u32_set_destroy`.
@(private)
u32_set_clone :: proc(self: ^U32_Set, allocator := context.allocator) -> U32_Set {
	pages := make([dynamic]Bit_Page, len(self.pages), allocator)
	copy(pages[:], self.pages[:])
	page_map := make([dynamic]Page_Info, len(self.page_map), allocator)
	copy(page_map[:], self.page_map[:])
	return {
		pages               = pages,
		page_map            = page_map,
		length              = self.length,
		// last_page_map_index has no effect on the externally visible state of the set
		// so it can just be reset to the default value.
		last_page_map_index = NO_PAGE,
	}
}

// A set of the values in `iter`.
//
// Returns memory from `allocator`; free with `u32_set_destroy`.
@(private)
u32_set_from_iter :: proc(iter: []u32, allocator := context.allocator) -> U32_Set {
	s := u32_set_empty(allocator)
	u32_set_extend(&s, iter)
	return s
}

// Frees the set's memory.
u32_set_destroy :: proc(self: ^U32_Set) {
	delete(self.pages)
	delete(self.page_map)
	self^ = {}
}

// Add val as a member of this set.
//
// If the set did not previously contain this value, returns `true`.
u32_set_insert :: #force_inline proc(self: ^U32_Set, val: u32) -> bool {
	page := u32_set_ensure_page_for(self, val)
	ret := bit_page_insert(page, val)
	self.length += u64(ret)
	return ret
}

// Add all values from `start` to `end`, both included, as members of this set.
// Adds nothing when `end` is below `start`.
u32_set_insert_range :: proc(self: ^U32_Set, start: u32, end: u32) {
	if start > end {
		return
	}

	major_start := u32_set_get_major_value(start)
	major_end := u32_set_get_major_value(end)

	total_added: u64 = 0

	for major in major_start ..= major_end {
		page_start := max(start, u32_set_major_start(major))
		page_end := min(end, u32_set_major_start(major) + (PAGE_BITS - 1))
		page := u32_set_ensure_page_for_major_cached(self, major)
		pre_len := page.length
		bit_page_insert_range(page, page_start, page_end)
		delta_len := page.length - pre_len
		total_added += u64(delta_len)
	}
	self.length += total_added
}

// An alternate version of `u32_set_extend` which is optimized for inserting an unsorted
// iterator of values.
u32_set_extend_unsorted :: proc(self: ^U32_Set, iter: []u32) {
	// Unsorted values from real workloads (e.g. the glyph ids of a
	// shaping buffer) still tend to arrive in runs that stay within a
	// single page. Memoizing the page index of the last value in loop
	// locals skips the page_map search for all but the first value of
	// each run.
	last_major_value := max(u32)
	last_page_index := -1
	added: u64 = 0
	for val in iter {
		major_value := u32_set_get_major_value(val)
		if major_value != last_major_value {
			last_page_index = u32_set_ensure_page_index_for_major(self, major_value)
			last_major_value = major_value
		}
		if last_page_index >= 0 && last_page_index < len(self.pages) {
			added += u64(bit_page_insert(&self.pages[last_page_index], val))
		}
	}
	self.length += added
}

// Remove val from this set.
//
// Returns `true` if the value was present.
@(private)
u32_set_remove :: proc(self: ^U32_Set, val: u32) -> bool {
	page := u32_set_page_for(self, val)
	if page == nil {
		return false
	}
	ret := bit_page_remove(page, val)
	self.length -= u64(ret)
	return ret
}

// Remove all values in iter from this set.
@(private)
u32_set_remove_all :: proc(self: ^U32_Set, iter: []u32) {
	last_page_index: Maybe(int)
	last_major_value := max(u32)
	total_removed: u64 = 0
	for val in iter {
		major_value := u32_set_get_major_value(val)
		if major_value != last_major_value {
			index, ok := u32_set_page_index_for_major(self, major_value)
			last_page_index = index if ok else nil
			last_major_value = major_value
		}

		page_index := last_page_index.? or_continue
		if page_index >= 0 && page_index < len(self.pages) {
			total_removed += u64(bit_page_remove(&self.pages[page_index], val))
		}
	}
	self.length -= total_removed
}

// Removes all values from `start` to `end`, both included. Removes nothing when
// `end` is below `start`.
@(private)
u32_set_remove_range :: proc(self: ^U32_Set, start: u32, end: u32) {
	if start > end {
		return
	}

	start_major := u32_set_get_major_value(start)
	end_major := u32_set_get_major_value(end)
	first, _ := support.binary_search_by(self.page_map[:], start_major, page_info_cmp_major)

	for info in self.page_map[first:] {
		if int(info.index) >= len(self.pages) {
			break
		}
		page := &self.pages[info.index]

		if info.major_value > end_major {
			break
		}
		if info.major_value == start_major {
			bit_page_remove_range(page, start, min(u32_set_major_end(start_major), end))
		} else if info.major_value == end_major {
			bit_page_remove_range(page, u32_set_major_start(end_major), end)
			break
		} else {
			bit_page_clear(page)
		}
	}

	u32_set_recompute_length(self)
}

// Returns true if val is a member of this set.
u32_set_contains :: proc(self: ^U32_Set, val: u32) -> bool {
	new_major := u32_set_get_major_value(val)

	map_index := intrinsics.atomic_load_explicit(&self.last_page_map_index, .Relaxed)
	if map_index < 0 || map_index >= len(self.page_map) || self.page_map[map_index].major_value != new_major {
		// Cached value needs an update, lookup the actual page map index.
		// No page exists for this value so it's not present and we don't need to update cached values.
		map_index = u32_set_page_map_index_for_major(self, new_major) or_return
		intrinsics.atomic_store_explicit(&self.last_page_map_index, map_index, .Relaxed)
	}

	page_index := int(self.page_map[map_index].index)
	return page_index < len(self.pages) && bit_page_contains(&self.pages[page_index], val)
}

// Returns true if this set and `other` have a member in common.
u32_set_intersects_set :: proc(self: ^U32_Set, other: ^U32_Set) -> bool {
	a_index := 0
	b_index := 0

	for a_index < len(self.page_map) && b_index < len(other.page_map) {
		a := &self.page_map[a_index]
		b := &other.page_map[b_index]
		switch slice.cmp(a.major_value, b.major_value) {
		case .Equal:
			if bit_page_intersects_set(&self.pages[a.index], &other.pages[b.index]) {
				return true
			}
			a_index += 1
			b_index += 1
		case .Less:
			a_index += 1
		case .Greater:
			b_index += 1
		}
	}

	return false
}

// Returns true if this set is a subset of `other`.
@(private)
u32_set_is_subset :: proc(self: ^U32_Set, other: ^U32_Set) -> bool {
	if self.length > other.length {
		return false
	}
	a_index := 0
	b_index := 0

	for a_index < len(self.page_map) {
		a_info := &self.page_map[a_index]
		page_a := &self.pages[a_info.index]
		if bit_page_is_empty(page_a) {
			a_index += 1
			continue
		}

		for b_index < len(other.page_map) && other.page_map[b_index].major_value < a_info.major_value {
			b_index += 1
		}

		if b_index >= len(other.page_map) {
			return false
		}
		b_info := &other.page_map[b_index]
		if b_info.major_value != a_info.major_value || !bit_page_is_subset(page_a, &other.pages[b_info.index]) {
			return false
		}
		a_index += 1
		b_index += 1
	}

	return true
}

// Returns the number of members present in both `self` and `other`.
@(private)
u32_set_intersection_len :: proc(self: ^U32_Set, other: ^U32_Set) -> u64 {
	a_index := 0
	b_index := 0
	count: u64 = 0

	for a_index < len(self.page_map) && b_index < len(other.page_map) {
		a := &self.page_map[a_index]
		b := &other.page_map[b_index]
		switch slice.cmp(a.major_value, b.major_value) {
		case .Equal:
			count += u64(bit_page_intersection_len(&self.pages[a.index], &other.pages[b.index]))
			a_index += 1
			b_index += 1
		case .Less:
			a_index += 1
		case .Greater:
			b_index += 1
		}
	}

	return count
}

// An empty set.
//
// Returns memory from `allocator`; free with `u32_set_destroy`.
u32_set_empty :: proc(allocator := context.allocator) -> U32_Set {
	return {
		pages = make([dynamic]Bit_Page, allocator),
		page_map = make([dynamic]Page_Info, allocator),
		last_page_map_index = NO_PAGE,
	}
}

// Remove all members from this set.
u32_set_clear :: proc(self: ^U32_Set) {
	clear(&self.pages)
	clear(&self.page_map)
	self.length = 0
}

// Return true if there are no members in this set.
u32_set_is_empty :: proc(self: ^U32_Set) -> bool {
	return self.length == 0
}

@(private = "file")
u32_set_recompute_length :: proc(self: ^U32_Set) {
	length: u64 = 0
	for &page in self.pages {
		length += u64(page.length)
	}
	self.length = length
}

// Sets the members of this set to the union of self and other.
@(private)
u32_set_union :: proc(self: ^U32_Set, other: ^U32_Set) {
	u32_set_process(self, bit_page_union, other)
}

// Sets the members of this set to the intersection of self and other.
@(private)
u32_set_intersect :: proc(self: ^U32_Set, other: ^U32_Set) {
	u32_set_process(self, bit_page_intersect, other)
}

// Sets the members of this set to self - other.
@(private)
u32_set_subtract :: proc(self: ^U32_Set, other: ^U32_Set) {
	u32_set_process(self, bit_page_subtract, other)
}

// Sets the members of this set to other - self.
@(private)
u32_set_reversed_subtract :: proc(self: ^U32_Set, other: ^U32_Set) {
	u32_set_process(self, proc "contextless" (a, b: ^Bit_Page) -> Bit_Page {return bit_page_subtract(b, a)}, other)
}

// Iterator over the members of this set. In sorted order (ascending).
//
// The cursor borrows `self`: valid while the set is neither changed nor
// moved.
u32_set_iter :: proc(self: ^U32_Set) -> U32_Set_Iter {
	return {set = self, back = len(self.page_map)}
}

// Iterator over the members of this set starting from value.
//
// So value is included in the iterator if it's in the set.
//
// The cursor borrows `self`: valid while the set is neither changed nor
// moved.
@(private)
u32_set_iter_from :: proc(self: ^U32_Set, value: u32) -> U32_Set_Iter_From_Iter {
	major_value := u32_set_get_major_value(value)
	page_map_index, partial_first_page := support.binary_search_by(self.page_map[:], major_value, page_info_cmp_major)

	it := U32_Set_Iter_From_Iter {
		set = self,
	}
	if page_map_index < len(self.page_map) {
		page_info := self.page_map[page_map_index]
		if int(page_info.index) < len(self.pages) && partial_first_page {
			it.init_iter = bit_page_iter_from(&self.pages[page_info.index], value)
			it.init_base = u32_set_major_start(page_info.major_value)
			it.has_init = true
		}
	}

	it.follow_index = page_map_index + 1 if partial_first_page else page_map_index
	return it
}

// Iterate over the ranges of contiguous values in this set.
//
// The cursor borrows `self`: valid while the set is neither changed nor
// moved.
u32_set_iter_ranges :: proc(self: ^U32_Set) -> U32_Set_Range_Iter {
	return {set = self, page_iter = u32_set_range_iter_page_iter(self, 0)}
}

// Returns the smallest member of this set that is greater than `value`, if any.
//
// Equivalent to the first item of `u32_set_iter_from(self, value + 1)` but
// without constructing an iterator.
u32_set_next_after :: proc(self: ^U32_Set, value: u32) -> (next: u32, ok: bool) {
	major_value := u32_set_get_major_value(value)
	page_map_index := u32_set_page_map_index_for_major_or_next(self, major_value)
	if page_map_index >= len(self.page_map) {
		return 0, false
	}

	info := self.page_map[page_map_index]
	if info.major_value == major_value {
		// The next member is in the same page, unless `value` is the last value of its page.
		candidate, overflow := intrinsics.overflow_add(value, 1)
		if !overflow && u32_set_get_major_value(candidate) == major_value && int(info.index) < len(self.pages) {
			if v, found := bit_page_first_from(&self.pages[info.index], candidate); found {
				u32_set_store_last_page_map_index(self, page_map_index)
				return u32_set_major_start(major_value) + v, true
			}
		}
		page_map_index += 1
	}

	// Later pages are searched from their first value.
	for i in page_map_index ..< len(self.page_map) {
		major, page := u32_set_page_at(self, i) or_continue
		if v, found := bit_page_first_from(page, 0); found {
			u32_set_store_last_page_map_index(self, i)
			return u32_set_major_start(major) + v, true
		}
	}
	return 0, false
}

// Returns the smallest value greater than `value` that is not a member of this set, if any.
//
// This finds the end of the run of members that follows `value`, like
// `hb_bit_set_invertible_t::next()` does with `hb_bit_set_t::next_range()` for inverted sets:
// <https://github.com/harfbuzz/harfbuzz/blob/a69b43c1f/src/hb-bit-set-invertible.hh#L292>
u32_set_next_absent_after :: proc(self: ^U32_Set, value: u32) -> (next: u32, ok: bool) {
	candidate, overflow := intrinsics.overflow_add(value, 1)
	if overflow {
		return 0, false
	}
	major_value := u32_set_get_major_value(candidate)
	page_map_index := u32_set_page_map_index_for_major_or_next(self, major_value)
	for {
		if page_map_index >= len(self.page_map) || self.page_map[page_map_index].major_value != major_value {
			// There's no page for `candidate`, so it isn't a member.
			return candidate, true
		}
		u32_set_store_last_page_map_index(self, page_map_index)
		_, page, has_page := u32_set_page_at(self, page_map_index)
		if !has_page {
			return candidate, true
		}
		if v, found := bit_page_first_absent_from(page, candidate); found {
			return u32_set_major_start(major_value) + v, true
		}
		// Every value from `candidate` to the end of this page is a member, so continue
		// from the start of the next page.
		candidate, overflow = intrinsics.overflow_add(u32_set_major_start(major_value), PAGE_BITS)
		if overflow {
			return 0, false
		}
		major_value += 1
		page_map_index += 1
	}
}

// Returns the index in `page_map` of the page for `major_value` if it exists, otherwise the
// index of the first page after it.
//
// Checks the last looked up page before searching, like harfbuzz's `last_page_lookup`.
@(private = "file")
u32_set_page_map_index_for_major_or_next :: proc(self: ^U32_Set, major_value: u32) -> int {
	last := intrinsics.atomic_load_explicit(&self.last_page_map_index, .Relaxed)
	if last >= 0 && last < len(self.page_map) && self.page_map[last].major_value == major_value {
		return last
	}
	index, _ := u32_set_page_map_index_for_major(self, major_value)
	return index
}

@(private = "file")
u32_set_store_last_page_map_index :: #force_inline proc(self: ^U32_Set, page_map_index: int) {
	intrinsics.atomic_store_explicit(&self.last_page_map_index, page_map_index, .Relaxed)
}

// The `(major, page)` of `page_map[i]`, when the page exists.
@(private = "file")
u32_set_page_at :: #force_inline proc(self: ^U32_Set, i: int) -> (major: u32, page: ^Bit_Page, ok: bool) {
	info := self.page_map[i]
	if int(info.index) >= len(self.pages) {
		return 0, nil, false
	}
	return info.major_value, &self.pages[info.index], true
}

// The `(major, page)` of `page_map[i]`, when the page exists and is not empty.
@(private = "file")
u32_set_non_empty_page_at :: #force_inline proc(self: ^U32_Set, i: int) -> (major: u32, page: ^Bit_Page, ok: bool) {
	major, page, ok = u32_set_page_at(self, i)
	if ok && bit_page_is_empty(page) {
		return 0, nil, false
	}
	return
}

// Determine the passthrough behaviour of the operator.
//
// The passthrough behaviour is what happens to a page on one side of the operation if the other side is 0.
// For example union passes through both left and right sides since it preserves the left or right side when
// the other side is 0. Knowing this lets us optimize some cases when only one page is present on one side.
@(private = "file")
u32_set_passthrough_behavior :: proc(
	op: proc "contextless" (a, b: ^Bit_Page) -> Bit_Page,
) -> (
	passthrough_left: bool,
	passthrough_right: bool,
) {
	one, zero: Bit_Page
	bit_page_insert(&one, 0)

	left := op(&one, &zero)
	passthrough_left = bit_page_contains(&left, 0)
	right := op(&zero, &one)
	passthrough_right = bit_page_contains(&right, 0)

	return
}

@(private = "file")
u32_set_process :: proc(self: ^U32_Set, op: proc "contextless" (a, b: ^Bit_Page) -> Bit_Page, other: ^U32_Set) {
	passthrough_left, passthrough_right := u32_set_passthrough_behavior(op)

	len_a := len(self.pages)
	len_b := len(other.pages)
	idx_a := 0
	idx_b := 0
	count := 0
	write_idx := 0

	// Step 1: Estimate the new size of this set (in number of pages) after processing, and remove left side
	//         pages that won't be needed.
	for idx_a < len_a && idx_b < len_b {
		a_major := self.page_map[idx_a].major_value
		b_major := other.page_map[idx_b].major_value

		switch slice.cmp(a_major, b_major) {
		case .Equal:
			if !passthrough_left {
				// If we don't passthrough the left side, then the only case where we
				// keep a page from the left is when there is also a page at the same major
				// on the right side. In this case move page_map entries that we're keeping
				// on the left side set to the front of the page_map vector. Otherwise if
				// we do passthrough left, then we we keep all left hand side pages and this
				// isn't necessary.
				if write_idx < idx_a {
					self.page_map[write_idx] = self.page_map[idx_a]
				}
				write_idx += 1
			}

			count += 1
			idx_a += 1
			idx_b += 1
		case .Less:
			if passthrough_left {
				count += 1
			}
			idx_a += 1
		case .Greater:
			if passthrough_right {
				count += 1
			}
			idx_b += 1
		}
	}

	if passthrough_left {
		count += len_a - idx_a
	}

	if passthrough_right {
		count += len_b - idx_b
	}

	// Step 2: compact and resize for the new estimated left side size.
	next_page := len_a
	if !passthrough_left {
		len_a = write_idx
		next_page = write_idx
		u32_set_compact(self, write_idx)
	}

	u32_set_resize(self, count)
	new_count := count

	// Step 3: process and apply op in-place from the last to first page.
	idx_a = len_a
	idx_b = len_b
	for idx_a > 0 && idx_b > 0 {
		switch slice.cmp(self.page_map[idx_a - 1].major_value, other.page_map[idx_b - 1].major_value) {
		case .Equal:
			idx_a -= 1
			idx_b -= 1
			count -= 1
			self.page_map[count] = self.page_map[idx_a]
			a := u32_set_page_for_index(self, idx_a)
			b := u32_set_page_for_index(other, idx_b)
			if a != nil && b != nil {
				result := op(a, b)
				if dst := u32_set_page_for_index(self, count); dst != nil {
					dst^ = result
				}
			}
		case .Greater:
			idx_a -= 1
			if passthrough_left {
				count -= 1
				self.page_map[count] = self.page_map[idx_a]
			}
		case .Less:
			idx_b -= 1
			if passthrough_right {
				count -= 1
				self.page_map[count].major_value = other.page_map[idx_b].major_value
				self.page_map[count].index = u32(next_page)
				next_page += 1
				if src := u32_set_page_for_index(other, idx_b); src != nil {
					if dst := u32_set_page_for_index(self, count); dst != nil {
						dst^ = src^
					}
				}
			}
		}
	}

	// Step 4: there are only pages left on one side now, finish processing them if the appropriate passthrough is
	//         enabled.
	if passthrough_left {
		for idx_a > 0 {
			idx_a -= 1
			count -= 1
			self.page_map[count] = self.page_map[idx_a]
		}
	}

	if passthrough_right {
		for idx_b > 0 {
			idx_b -= 1
			count -= 1
			self.page_map[count].major_value = other.page_map[idx_b].major_value
			self.page_map[count].index = u32(next_page)
			next_page += 1
			if src := u32_set_page_for_index(other, idx_b); src != nil {
				if dst := u32_set_page_for_index(self, count); dst != nil {
					dst^ = src^
				}
			}
		}
	}

	u32_set_resize(self, new_count)
	u32_set_recompute_length(self)
}

@(private = "file")
u32_set_compact :: proc(self: ^U32_Set, new_len: int) {
	allocator := self.pages.allocator
	if allocator.procedure == nil {
		allocator = context.allocator
	}
	// For each page, the index of its entry in `page_map`, or -1.
	old_index_to_page_map_index := make([]int, len(self.pages), allocator)
	defer delete(old_index_to_page_map_index, allocator)
	slice.fill(old_index_to_page_map_index, -1)

	for i in 0 ..< new_len {
		old_index_to_page_map_index[self.page_map[i].index] = i
	}

	write_index := 0
	for page_map_index, i in old_index_to_page_map_index {
		if page_map_index == -1 {
			continue
		}

		if write_index < i {
			self.pages[write_index] = self.pages[i]
		}

		self.page_map[page_map_index].index = u32(write_index)
		write_index += 1
	}
}

@(private = "file")
u32_set_resize :: proc(self: ^U32_Set, new_len: int) {
	// New entries are zero: an empty page each.
	resize(&self.page_map, new_len)
	resize(&self.pages, new_len)
}

// Return the major value (top 23 bits) of the page associated with value.
@(private = "file")
u32_set_get_major_value :: #force_inline proc "contextless" (value: u32) -> u32 {
	return value >> PAGE_BITS_LOG_2
}

@(private = "file")
u32_set_major_start :: #force_inline proc "contextless" (major: u32) -> u32 {
	return major << PAGE_BITS_LOG_2
}

@(private = "file")
u32_set_major_end :: #force_inline proc "contextless" (major: u32) -> u32 {
	// Note: (PAGE_BITS - 1) must be grouped to prevent overflow on addition for the largest page.
	return u32_set_major_start(major) + (PAGE_BITS - 1)
}

@(private = "file")
page_info_cmp_major :: proc(probe: Page_Info, major_value: u32) -> slice.Ordering {
	return slice.cmp(probe.major_value, major_value)
}

// Returns the index in `self.pages` (if it exists) for the page with the same major as `major_value`.
@(private = "file")
u32_set_page_index_for_major :: proc(self: ^U32_Set, major_value: u32) -> (index: int, ok: bool) {
	info_idx := u32_set_page_map_index_for_major(self, major_value) or_return
	return int(self.page_map[info_idx].index), true
}

@(private = "file")
u32_set_page_map_index_for_major :: proc(self: ^U32_Set, major_value: u32) -> (index: int, ok: bool) {
	return support.binary_search_by(self.page_map[:], major_value, page_info_cmp_major)
}

// Returns the index in `self.pages` for the page with the same major as `major_value`. Will create
// the page if it does not yet exist.
@(private = "file")
u32_set_ensure_page_index_for_major :: #force_inline proc(self: ^U32_Set, major_value: u32) -> int {
	map_index, found := support.binary_search_by(self.page_map[:], major_value, page_info_cmp_major)
	if found {
		return int(self.page_map[map_index].index)
	}
	return u32_set_insert_page_for_major(self, map_index, major_value)
}

// The miss path of `ensure_page_index_for_major`: allocate and
// link a new page. Kept out of line so the hit path stays small
// enough to inline into the per-value insert loops.
@(private = "file", cold)
u32_set_insert_page_for_major :: #force_no_inline proc(
	self: ^U32_Set,
	map_index_to_insert: int,
	major_value: u32,
) -> int {
	page_index := len(self.pages)
	append(&self.pages, Bit_Page{})
	new_info := Page_Info {
		index       = u32(page_index),
		major_value = major_value,
	}
	inject_at(&self.page_map, map_index_to_insert, new_info)
	return page_index
}

// Return a mutable reference to the page that `value` resides in.
//
// Insert a new page if it doesn't exist.
@(private = "file")
u32_set_page_for :: proc(self: ^U32_Set, value: u32) -> ^Bit_Page {
	major_value := u32_set_get_major_value(value)
	return u32_set_page_for_major(self, major_value)
}

// Return a mutable reference to the page with major value equal to `major_value`.
@(private = "file")
u32_set_page_for_major :: proc(self: ^U32_Set, major_value: u32) -> ^Bit_Page {
	page_index, ok := u32_set_page_index_for_major(self, major_value)
	if !ok || page_index >= len(self.pages) {
		return nil
	}
	return &self.pages[page_index]
}

// Return a mutable reference to the page that `value` resides in.
//
// Insert a new page if it doesn't exist.
@(private = "file")
u32_set_ensure_page_for :: #force_inline proc(self: ^U32_Set, value: u32) -> ^Bit_Page {
	return u32_set_ensure_page_for_major(self, u32_set_get_major_value(value))
}

// Return a mutable reference to the page with major value equal to `major_value`.
// Inserts a new page if it doesn't exist.
@(private = "file")
u32_set_ensure_page_for_major :: #force_inline proc(self: ^U32_Set, major_value: u32) -> ^Bit_Page {
	page_index := u32_set_ensure_page_index_for_major(self, major_value)
	return &self.pages[page_index]
}

// Like `u32_set_ensure_page_for_major`, but first checks the page
// found by the previous lookup, which makes runs of calls on the same
// page (for example, inserting sorted ranges) skip the page_map search.
@(private = "file")
u32_set_ensure_page_for_major_cached :: proc(self: ^U32_Set, major_value: u32) -> ^Bit_Page {
	map_index := intrinsics.atomic_load_explicit(&self.last_page_map_index, .Relaxed)
	if map_index < 0 || map_index >= len(self.page_map) || self.page_map[map_index].major_value != major_value {
		found: bool
		map_index, found = u32_set_page_map_index_for_major(self, major_value)
		if !found {
			u32_set_insert_page_for_major(self, map_index, major_value)
		}
		u32_set_store_last_page_map_index(self, map_index)
	}
	return &self.pages[self.page_map[map_index].index]
}

// Return the mutable page at a given index
@(private = "file")
u32_set_page_for_index :: proc(self: ^U32_Set, index: int) -> ^Bit_Page {
	if index < 0 || index >= len(self.page_map) {
		return nil
	}
	info := self.page_map[index]
	if int(info.index) >= len(self.pages) {
		return nil
	}
	return &self.pages[info.index]
}

// Adds the values in `iter`, fastest when they are sorted.
@(private)
u32_set_extend :: proc(self: ^U32_Set, iter: []u32) {
	builder := u32_set_builder_start(self)
	for val in iter {
		u32_set_builder_insert(&builder, val)
	}
	u32_set_builder_finish(builder)
}

// This helper is used to construct `U32_Set`'s from a stream of possibly sorted values.
// It remembers the last page index to reduce the amount of page lookups needed when inserting
// sorted data. If given unsorted values it will still work correctly, but may be slower then just
// repeatedly calling `insert()` on the bitset.
@(private)
U32_Set_Builder :: struct {
	set:              ^U32_Set, // Borrowed: valid until `u32_set_builder_finish`.
	last_page_index:  int,
	last_major_value: u32,
}

@(private)
u32_set_builder_start :: proc(set: ^U32_Set) -> U32_Set_Builder {
	return {
		set              = set,
		last_page_index  = -1, // no page yet
		last_major_value = max(u32),
	}
}

@(private)
u32_set_builder_insert :: proc(self: ^U32_Set_Builder, val: u32) {
	// TODO(garretrieger): additional optimization ideas:
	// - Assuming data is sorted accumulate a single element mask and only commit it to the element
	//   once the next value passes the end of the element.
	major_value := u32_set_get_major_value(val)
	if major_value != self.last_major_value {
		self.last_page_index = u32_set_ensure_page_index_for_major(self.set, major_value)
		self.last_major_value = major_value
	}
	if self.last_page_index >= 0 && self.last_page_index < len(self.set.pages) {
		self.set.length += u64(bit_page_insert(&self.set.pages[self.last_page_index], val))
	}
}

// Takes ownership of `self`.
@(private)
u32_set_builder_finish :: proc(self: U32_Set_Builder) {
	// we used to do some finalization and bookkeeping here, and we will
	// want to again if we optimize the impl more.
}

@(private)
Page_Info :: struct {
	// index into pages vector of this page
	index:       u32,
	// the top 23 bits of values covered by this page
	major_value: u32,
}

// Adds the set to the hash `state` through `write`: each non-empty page's major
// value, little-endian, and the page, in page map order.
@(private)
u32_set_hash :: proc(self: ^U32_Set, state: ^$H, write: proc(state: ^H, bytes: []u8)) {
	for i in 0 ..< len(self.page_map) {
		major, page := u32_set_non_empty_page_at(self, i) or_continue
		major_bytes := u32le(major)
		write(state, ([^]u8)(&major_bytes)[:size_of(major_bytes)])
		bit_page_hash(page, state, write)
	}
}

// Whether the two have the same non-empty pages.
@(private)
u32_set_equal :: proc(self: ^U32_Set, other: ^U32_Set) -> bool {
	this_index := 0
	other_index := 0

	// Note: normally we would prefer to use zip, but we also
	//       need to check that both iters have the same length.
	for {
		a_major, a_page, a_ok := u32_set_next_non_empty_page(self, &this_index)
		b_major, b_page, b_ok := u32_set_next_non_empty_page(other, &other_index)
		if !a_ok || !b_ok {
			return a_ok == b_ok
		}
		if a_major != b_major || !bit_page_equal(a_page, b_page) {
			return false
		}
	}
}

// The next non-empty page of `page_map[index^..]`; moves `index` past it.
@(private = "file")
u32_set_next_non_empty_page :: proc(self: ^U32_Set, index: ^int) -> (major: u32, page: ^Bit_Page, ok: bool) {
	for index^ < len(self.page_map) {
		i := index^
		index^ += 1
		major, page, ok = u32_set_non_empty_page_at(self, i)
		if ok {
			return
		}
	}
	return 0, nil, false
}

// Compares the members in order, then the lengths.
@(private)
u32_set_cmp :: proc(self: ^U32_Set, other: ^U32_Set) -> slice.Ordering {
	this_it := u32_set_iter(self)
	other_it := u32_set_iter(other)

	for {
		us := u32_set_iter_next(&this_it) or_break
		them := u32_set_iter_next(&other_it) or_break
		if order := slice.cmp(us, them); order != .Equal {
			return order
		}
	}

	// all items in iter are the same: is one collection longer?
	return slice.cmp(self.length, other.length)
}

// The cursor of `u32_set_iter`. Iterates from both ends.
U32_Set_Iter :: struct {
	set:        ^U32_Set, // Borrowed: valid while the set is neither changed nor moved.
	// The page map entries not yet visited by either end: `front..<back`.
	front:      int,
	back:       int,
	// The page that each end is in, and its first value.
	front_iter: Bit_Page_Iter,
	front_base: u32,
	has_front:  bool,
	back_iter:  Bit_Page_Iter,
	back_base:  u32,
	has_back:   bool,
}

u32_set_iter_next :: proc(self: ^U32_Set_Iter) -> (item: u32, ok: bool) {
	pages: for {
		if self.has_front {
			if v, v_ok := bit_page_iter_next(&self.front_iter); v_ok {
				return self.front_base + v, true
			}
			self.has_front = false
		}
		for self.front < self.back {
			i := self.front
			self.front += 1
			if major, page, page_ok := u32_set_non_empty_page_at(self.set, i); page_ok {
				self.front_base = u32_set_major_start(major)
				self.front_iter = bit_page_iter(page)
				self.has_front = true
				continue pages
			}
		}
		if self.has_back {
			if v, v_ok := bit_page_iter_next(&self.back_iter); v_ok {
				return self.back_base + v, true
			}
			self.has_back = false
		}
		return 0, false
	}
}

u32_set_iter_next_back :: proc(self: ^U32_Set_Iter) -> (item: u32, ok: bool) {
	pages: for {
		if self.has_back {
			if v, v_ok := bit_page_iter_next_back(&self.back_iter); v_ok {
				return self.back_base + v, true
			}
			self.has_back = false
		}
		for self.back > self.front {
			self.back -= 1
			i := self.back
			if major, page, page_ok := u32_set_non_empty_page_at(self.set, i); page_ok {
				self.back_base = u32_set_major_start(major)
				self.back_iter = bit_page_iter(page)
				self.has_back = true
				continue pages
			}
		}
		if self.has_front {
			if v, v_ok := bit_page_iter_next_back(&self.front_iter); v_ok {
				return self.front_base + v, true
			}
			self.has_front = false
		}
		return 0, false
	}
}

// The cursor of `u32_set_iter_from`: the members of the value's own page
// from the value on, then those of the following non-empty pages.
@(private)
U32_Set_Iter_From_Iter :: struct {
	set:          ^U32_Set, // Borrowed: valid while the set is neither changed nor moved.
	// The value's own page, when it has one.
	init_iter:    Bit_Page_Iter,
	init_base:    u32,
	has_init:     bool,
	// The next page map entry, and the page being iterated.
	follow_index: int,
	follow_iter:  Bit_Page_Iter,
	follow_base:  u32,
	has_follow:   bool,
}

@(private)
u32_set_iter_from_iter_next :: proc(self: ^U32_Set_Iter_From_Iter) -> (item: u32, ok: bool) {
	if self.has_init {
		if v, v_ok := bit_page_iter_next(&self.init_iter); v_ok {
			return self.init_base + v, true
		}
		self.has_init = false
	}
	pages: for {
		if self.has_follow {
			if v, v_ok := bit_page_iter_next(&self.follow_iter); v_ok {
				return self.follow_base + v, true
			}
			self.has_follow = false
		}
		for self.follow_index < len(self.set.page_map) {
			i := self.follow_index
			self.follow_index += 1
			if major, page, page_ok := u32_set_non_empty_page_at(self.set, i); page_ok {
				self.follow_base = u32_set_major_start(major)
				self.follow_iter = bit_page_iter(page)
				self.has_follow = true
				continue pages
			}
		}
		return 0, false
	}
}

// The cursor of `u32_set_iter_ranges`.
U32_Set_Range_Iter :: struct {
	set:             ^U32_Set, // Borrowed: valid while the set is neither changed nor moved.
	page_info_index: int,
	page_iter:       Maybe(Bitpage_Range_Iter),
}

@(private = "file")
u32_set_range_iter_move_to_next_page :: proc(self: ^U32_Set_Range_Iter) -> bool {
	self.page_info_index += 1
	u32_set_range_iter_reset_page_iter(self)
	return self.page_iter != nil
}

@(private = "file")
u32_set_range_iter_reset_page_iter :: proc(self: ^U32_Set_Range_Iter) {
	self.page_iter = u32_set_range_iter_page_iter(self.set, self.page_info_index)
}

@(private = "file")
u32_set_range_iter_page_iter :: proc(set: ^U32_Set, page_info_index: int) -> Maybe(Bitpage_Range_Iter) {
	if page_info_index >= len(set.page_map) {
		return nil
	}
	index := int(set.page_map[page_info_index].index)
	if index >= len(set.pages) {
		return nil
	}
	return bit_page_iter_ranges(&set.pages[index])
}

@(private = "file")
u32_set_range_iter_next_range :: proc(self: ^U32_Set_Range_Iter) -> (start: u32, end: u32, ok: bool) {
	// TODO(garretrieger): don't recompute page start on each call.
	if self.page_info_index >= len(self.set.page_map) {
		return 0, 0, false
	}
	page := self.set.page_map[self.page_info_index]
	page_start := u32_set_major_start(page.major_value)
	page_iter := (&self.page_iter.?) or_return
	start, end = bitpage_range_iter_next(page_iter) or_return
	return start + page_start, end + page_start, true
}

// The next range of consecutive members, `start..=end`.
u32_set_range_iter_next :: proc(self: ^U32_Set_Range_Iter) -> (start: u32, end: u32, ok: bool) {
	if self.page_iter == nil {
		return 0, 0, false
	}
	current_start, current_end, current_ok := u32_set_range_iter_next_range(self)
	for {
		if self.page_info_index >= len(self.set.page_map) {
			return 0, 0, false
		}
		page := self.set.page_map[self.page_info_index]
		page_end := u32_set_major_end(page.major_value)

		if !current_ok {
			// The current page has no more ranges, but there may be more pages.
			if !u32_set_range_iter_move_to_next_page(self) {
				return 0, 0, false
			}
			current_start, current_end, current_ok = u32_set_range_iter_next_range(self)
			continue
		}
		range_start, range_end := current_start, current_end

		if range_end != page_end {
			break
		}

		// The range goes right to the end of the current page and may continue into it.
		u32_set_range_iter_move_to_next_page(self)
		continuation_start, continuation_end, continuation_ok := u32_set_range_iter_next_range(self)
		if !continuation_ok {
			break
		}

		if continuation_start == range_end + 1 {
			current_start, current_end, current_ok = range_start, continuation_end, true
			continue
		}

		// Continuation range does not touch the current range, ignore it and return what we have.
		// Since we consumed an item from the new page iterator, reset it.
		u32_set_range_iter_reset_page_iter(self)
		break
	}

	return current_start, current_end, current_ok
}
