package mln_gfx

import "base:intrinsics"
import "base:runtime"
import "core:container/queue"
import "core:fmt"
import "mln:support"

// Suballocated buffer pages that small buffers share.
//
// A destroyed buffer's slot stays retired until the submission serial that may
// still read it has completed. A page whose slots stay empty across a release
// cycle goes, so burst allocations do not hold memory forever.

// The bytes of a page that a small buffer takes.
Page_Slot :: struct {
	page:  int,
	range: support.Range(int),
}

// A backing buffer that small buffers share, and which of its bytes are free:
// those from `tail` on, and the holes before it that given-back slots left.
// Padding skipped to align a slot is reclaimed once the page empties.
@(private = "file")
Page :: struct($B: typeid) {
	buffer:    B,
	// Free ranges before `tail`, sorted and non-overlapping/non-adjacent.
	holes:     [dynamic]support.Range(int), // Owned.
	tail:      int,
	// How many slots are taken, retired ones included.
	taken:     int,
	// Whether the page was empty at the last idle-drop pass.
	idle:      bool,
	// Destroys `buffer` when the page goes without handing it out; nil when `B`
	// owns nothing.
	destroy_b: proc(buffer: ^B),
}

// Takes ownership of `buffer`, which `destroy_b` (nil when `B` owns nothing)
// destroys. Returns memory from `allocator`; free with `page_destroy`.
@(private = "file")
page_make :: proc(buffer: $B, destroy_b: proc(buffer: ^B), allocator := context.allocator) -> Page(B) {
	return Page(B) {
		buffer = buffer,
		holes = make([dynamic]support.Range(int), allocator),
		taken = 0,
		destroy_b = destroy_b,
	}
}

@(private = "file")
page_destroy :: proc(self: ^Page($B)) {
	if self.destroy_b != nil {
		self.destroy_b(&self.buffer)
	}
	delete(self.holes)
	self^ = {}
}

// `size` bytes at a multiple of `alignment` after `tail`, if they fit in
// `page_size`.
@(private = "file")
page_take_tail :: proc(self: ^Page($B), page_size: int, size: int, alignment: int) -> (offset: int, ok: bool) {
	start := checked_next_multiple_of(self.tail, alignment) or_return
	end, overflow := intrinsics.overflow_add(start, size)
	if overflow || end > page_size {
		return {}, false
	}
	self.tail = end
	return page_took(self, start), true
}

// `size` bytes at a multiple of `alignment` in the first hole they fit in.
@(private = "file")
page_take_hole :: proc(self: ^Page($B), size: int, alignment: int) -> (offset: int, ok: bool) {
	for hole, i in self.holes {
		start := checked_next_multiple_of(hole.start, alignment) or_continue
		end, overflow := intrinsics.overflow_add(start, size)
		if overflow || end > hole.end {
			continue
		}
		before, after := hole.start < start, end < hole.end
		switch {
		case !before && !after:
			ordered_remove(&self.holes, i)
		case before && !after:
			self.holes[i] = {hole.start, start}
		case !before && after:
			self.holes[i] = {end, hole.end}
		case:
			self.holes[i] = {hole.start, start}
			inject_at(&self.holes, i + 1, support.Range(int){end, hole.end})
		}
		return page_took(self, start), true
	}
	return {}, false
}

@(private = "file")
page_took :: proc(self: ^Page($B), start: int) -> int {
	self.taken += 1
	self.idle = false
	return start
}

// Frees `range`, which a slot took.
@(private = "file")
page_give_back :: proc(self: ^Page($B), range: support.Range(int)) {
	self.taken = intrinsics.saturating_sub(self.taken, 1)
	if self.taken == 0 {
		clear(&self.holes)
		self.tail = 0
		return
	}
	if range.end == self.tail {
		self.tail = range.start
		if len(self.holes) > 0 && self.holes[len(self.holes) - 1].end == self.tail {
			self.tail = self.holes[len(self.holes) - 1].start
			pop(&self.holes)
		}
		return
	}
	// The first hole after `range`.
	i := 0
	for i < len(self.holes) && self.holes[i].start < range.start {
		i += 1
	}
	joins_before := i > 0 && self.holes[i - 1].end == range.start
	joins_after := i < len(self.holes) && self.holes[i].start == range.end
	switch {
	case joins_before && joins_after:
		self.holes[i - 1].end = self.holes[i].end
		ordered_remove(&self.holes, i)
	case joins_before && !joins_after:
		self.holes[i - 1].end = range.end
	case !joins_before && joins_after:
		self.holes[i].start = range.start
	case:
		inject_at(&self.holes, i, range)
	}
}

// The pages that small buffers of one kind share. `B` is a handle to a
// backing buffer, which the `Pages` owns: `pages_allocate` lends each slot's
// caller a copy of the handle, without a reference of its own.
Pages :: struct($B: typeid) {
	page_size: int,
	// By index; nil where an idle page was freed.
	pages:     [dynamic]Maybe(Page(B)), // Owned.
	// The page the last slot came from, tried first so buffers created
	// together share the same backing buffer.
	current:   int,
	// Destroyed slots awaiting completion of submission `after`, pushed in
	// non-decreasing `after` order.
	retired:   queue.Queue(Pages_Retired), // Owned.
	// Destroys a page's buffer when `pages_release` or `pages_destroy` frees the
	// page; nil when `B` owns nothing.
	destroy_b: proc(buffer: ^B),
	allocator: runtime.Allocator,
}

// A slot, and the submission after which it is free.
@(private = "file")
Pages_Retired :: struct {
	after: u64,
	slot:  Page_Slot,
}

// No pages yet, of `page_size` bytes each. `destroy_b` (nil when `B` owns
// nothing) destroys the backing buffers of the pages that go. Returns
// memory from `allocator`; free with `pages_destroy`.
@(require_results)
pages_make :: proc(
	$B: typeid,
	page_size: int,
	destroy_b: proc(buffer: ^B),
	allocator := context.allocator,
) -> Pages(B) {
	pages := Pages(B) {
		page_size = page_size,
		pages     = make([dynamic]Maybe(Page(B)), allocator),
		current   = 0,
		destroy_b = destroy_b,
		allocator = allocator,
	}
	queue.init(&pages.retired, allocator = allocator)
	return pages
}

pages_destroy :: proc(self: ^Pages($B)) {
	for &slot in self.pages {
		if page, ok := &slot.?; ok {
			page_destroy(page)
		}
	}
	delete(self.pages)
	queue.destroy(&self.retired)
	self^ = {}
}

@(require_results)
pages_has_retired :: proc(self: ^Pages($B)) -> bool {
	return queue.len(self.retired) > 0
}

// Allocates `size` bytes at a multiple of `alignment` in a page, creating
// a new page via `make_` when none has room. `make_` is called at most once,
// and the `Pages` takes ownership of its buffer. The returned buffer is the
// page's handle, Borrowed: valid until the page goes (`pages_release` of an
// idle page, `pages_drain_buffers` or `pages_destroy`), which is after the slot
// was retired and released. A caller that keeps it longer takes a reference of
// its own.
pages_allocate :: proc(
	self: ^Pages($B),
	size: int,
	alignment: int,
	make_: proc(page_size: int, data: $D) -> (buffer: B, err: Gpu_Error),
	data: D,
) -> (
	buffer: B,
	slot: Page_Slot,
	err: Gpu_Error,
) {
	align := max(alignment, 1)
	// The tail of the current page, the tails of all pages, then their holes.
	count := len(self.pages)
	for k in 0 ..< 1 + 2 * count {
		n, hole := k - 1, false
		if k == 0 {
			n = self.current
		} else if k > count {
			n, hole = k - 1 - count, true
		}
		if n < 0 || n >= len(self.pages) {
			continue
		}
		page := (&self.pages[n].?) or_continue
		offset: int
		ok: bool
		if hole {
			offset, ok = page_take_hole(page, size, align)
		} else {
			offset, ok = page_take_tail(page, self.page_size, size, align)
		}
		if ok {
			self.current = n
			return page.buffer, page_slot_of(n, offset, size), nil
		}
	}
	made := make_(self.page_size, data) or_return
	page := page_make(made, self.destroy_b, self.allocator)
	offset, fits := page_take_tail(&page, self.page_size, size, align)
	if !fits {
		page_destroy(&page)
		return {}, {}, Gpu_Error_Invalid(fmt.tprintf("%d bytes does not fit in a %d-byte page", size, self.page_size))
	}
	n := len(self.pages)
	for slot, i in self.pages {
		if slot == nil {
			n = i
			break
		}
	}
	if n < len(self.pages) {
		self.pages[n] = page
	} else {
		append(&self.pages, page)
	}
	self.current = n
	return made, page_slot_of(n, offset, size), nil
}

// Defers freeing `slot` until submission `after` has completed.
pages_retire :: proc(self: ^Pages($B), slot: Page_Slot, after: u64) {
	queue.push_back(&self.retired, Pages_Retired{after, slot})
}

// Reclaims slots whose submissions have completed (`<= finished`), and
// when `free_idle` is set frees pages that have stayed empty since the
// previous idle pass, their buffers with `destroy_b`.
pages_release :: proc(self: ^Pages($B), finished: u64, free_idle: bool) {
	for queue.len(self.retired) > 0 && queue.front(&self.retired).after <= finished {
		retired := queue.pop_front(&self.retired)
		if retired.slot.page < len(self.pages) {
			if page, ok := &self.pages[retired.slot.page].?; ok {
				page_give_back(page, retired.slot.range)
			}
		}
	}
	if !free_idle {
		return
	}
	for &slot in self.pages {
		if page, ok := &slot.?; ok && page.taken == 0 {
			if page.idle {
				taken := page^
				slot = nil
				if self.destroy_b != nil {
					self.destroy_b(&taken.buffer)
				}
				delete(taken.holes)
			} else {
				page.idle = true
			}
		}
	}
	for len(self.pages) > 0 && self.pages[len(self.pages) - 1] == nil {
		pop(&self.pages)
	}
}

// Yields every live backing buffer, which the caller then owns. Iterate it to
// its end: the pages are gone then.
Pages_Drain_Buffers_Iter :: struct($B: typeid) {
	pages: ^Pages(B), // Borrowed: valid until the iteration ends.
	index: int,
}

// Removes and yields every live backing buffer, as a backend that frees them
// itself does when it is destroyed.
pages_drain_buffers :: proc(self: ^Pages($B)) -> Pages_Drain_Buffers_Iter(B) {
	queue.clear(&self.retired)
	self.current = 0
	return Pages_Drain_Buffers_Iter(B){pages = self, index = 0}
}

// The next live backing buffer, which the caller owns; false once every one
// was yielded.
pages_drain_buffers_next :: proc(it: ^Pages_Drain_Buffers_Iter($B)) -> (buffer: B, ok: bool) {
	for it.index < len(it.pages.pages) {
		slot := &it.pages.pages[it.index]
		it.index += 1
		page := slot.? or_continue
		slot^ = nil
		delete(page.holes)
		return page.buffer, true
	}
	clear(&it.pages.pages)
	return
}

// Number of live backing pages currently held.
@(require_results)
pages_page_count :: proc(self: ^Pages($B)) -> int {
	count := 0
	for slot in self.pages {
		if slot != nil {
			count += 1
		}
	}
	return count
}

@(private = "file")
page_slot_of :: proc(page: int, offset: int, size: int) -> Page_Slot {
	return Page_Slot{page = page, range = {offset, offset + size}}
}

// The least multiple of `alignment` at or after `x`; not `ok` when it overflows
// or `alignment` is 0.
@(private = "file")
checked_next_multiple_of :: proc(x: int, alignment: int) -> (multiple: int, ok: bool) {
	if alignment == 0 {
		return {}, false
	}
	rem := x % alignment
	if rem == 0 {
		return x, true
	}
	next, overflow := intrinsics.overflow_add(x, alignment - rem)
	if overflow {
		return {}, false
	}
	return next, true
}
