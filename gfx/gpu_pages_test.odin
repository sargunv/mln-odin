#+test
#+private file
package mln_gfx

import "core:testing"
import "mln:support"
import "mln:support/testkit"

// `size` bytes at `align` from `pages`, whose new pages are numbered from
// `next_id^` up. Ends the test on an error.
alloc :: proc(
	t: ^testing.T,
	pages: ^Pages(int),
	next_id: ^int,
	size: int,
	align: int,
	loc := #caller_location,
) -> (
	int,
	Page_Slot,
) {
	make_ :: proc(page_size: int, next_id: ^int) -> (buffer: int, err: Gpu_Error) {
		id := next_id^
		next_id^ += 1
		return id, nil
	}
	buffer, slot, err := pages_allocate(pages, size, align, make_, next_id)
	if err != nil {
		testing.fail_now(t, "allocate", loc)
	}
	return buffer, slot
}

@(test)
gpu__pages__tests__retired_slots_stay_reserved_until_their_serial_finishes :: proc(t: ^testing.T) {
	testkit.begin(t)
	pages := pages_make(int, 1024, nil)
	defer pages_destroy(&pages)
	next_id := 0

	b0, s0 := alloc(t, &pages, &next_id, 512, 256)
	b1, s1 := alloc(t, &pages, &next_id, 512, 256)
	testing.expect_value(t, b0, b1)
	testing.expect_value(t, s0.range, support.Range(int){0, 512})
	testing.expect_value(t, s1.range, support.Range(int){512, 1024})

	// Retiring s0 at serial 2 keeps it unavailable at finished = 1.
	pages_retire(&pages, s0, 2)
	pages_release(&pages, 1, true)
	b2, s2 := alloc(t, &pages, &next_id, 1024, 256)
	testing.expect(t, b2 != b0, "must allocate a new page while serial 2 is still in flight")

	// Once serial 2 finishes, the retired hole in page 0 is reclaimed and reused.
	pages_release(&pages, 2, false)
	b3, s3 := alloc(t, &pages, &next_id, 512, 256)
	testing.expect_value(t, b3, b0)
	testing.expect_value(t, s3.range, support.Range(int){0, 512})

	// Retiring all slots and running two idle passes drops the empty pages.
	pages_retire(&pages, s1, 3)
	pages_retire(&pages, s2, 3)
	pages_retire(&pages, s3, 3)
	pages_release(&pages, 3, true)
	testing.expect(t, pages_page_count(&pages) == 2, "kept warm for one idle pass")
	pages_release(&pages, 3, true)
	testing.expect(t, pages_page_count(&pages) == 0, "dropped after staying empty")
}

// A drain yields the buffer of each live page, which the caller owns, and leaves no page; pages are made anew after it.
@(test)
port__gpu__pages__a_drain_yields_every_live_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	pages := pages_make(int, 1024, nil)
	defer pages_destroy(&pages)
	next_id := 0
	first, _ := alloc(t, &pages, &next_id, 1024, 256)
	second, slot := alloc(t, &pages, &next_id, 1024, 256)
	pages_retire(&pages, slot, 1)

	drain := pages_drain_buffers(&pages)
	buffer, ok := pages_drain_buffers_next(&drain)
	testing.expect(t, ok && buffer == first)
	buffer, ok = pages_drain_buffers_next(&drain)
	testing.expect(t, ok && buffer == second)
	_, ok = pages_drain_buffers_next(&drain)
	testing.expect(t, !ok)
	testing.expect_value(t, pages_page_count(&pages), 0)

	third, _ := alloc(t, &pages, &next_id, 512, 256)
	testing.expect_value(t, third, 2)
	testing.expect_value(t, pages_page_count(&pages), 1)
}
