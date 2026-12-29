#+test
#+private file
package mln_ffi_plugin_abi

import "core:slice"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

@(test)
scratch__tests__scratch_buf_reuses_capacity_and_handles_nested_takes :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	ones := [256]u8 {
		0 ..< 256 = 1,
	}
	twos := [128]u8 {
		0 ..< 128 = 2,
	}
	threes := [64]u8 {
		0 ..< 64 = 3,
	}
	a := scratch_buf_take()
	append(&a, ..ones[:])
	b := scratch_buf_take()
	append(&b, ..twos[:])
	c_ := scratch_buf_take()
	append(&c_, ..threes[:])
	scratch_buf_destroy(&a)
	scratch_buf_destroy(&b)
	scratch_buf_destroy(&c_)

	reused := scratch_buf_take()
	defer scratch_buf_destroy(&reused)
	testing.expect(t, len(reused) == 0)
	testing.expect(t, cap(reused) >= 256)
}

@(test)
scratch__tests__scratch_buf_discards_oversized_buffers :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	huge := scratch_buf_take()
	old_len := len(huge)
	resize(&huge, MAX_RETAINED_SCRATCH + 1024)
	slice.fill(huge[old_len:], 0xAA)
	scratch_buf_destroy(&huge)

	next := scratch_buf_take()
	defer scratch_buf_destroy(&next)
	testing.expect(t, cap(next) <= MAX_RETAINED_SCRATCH)
}

@(test)
scratch__tests__reply_bytes_inline_and_scratch_round_trip :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	empty := reply_bytes_from_slice_inline(nil)
	_, is_empty := empty.(Reply_Bytes_Empty)
	testing.expect(t, is_empty)
	reply_bytes_destroy(&empty)
	small := reply_bytes_from_slice_inline([]u8{'h', 'e', 'l', 'l', 'o'})
	defer reply_bytes_destroy(&small)
	_, is_inline := small.(Reply_Bytes_Inline)
	testing.expect(t, is_inline)
	testing.expect_value(t, string(reply_bytes_as_slice(&small)), "hello")

	large_data := make([]u8, INLINE_REPLY_CAP + 10)
	defer delete(large_data)
	slice.fill(large_data, 0x5A)
	large := reply_bytes_from_slice_inline(large_data)
	defer reply_bytes_destroy(&large)
	_, is_scratch := large.(Scratch_Buf)
	testing.expect(t, is_scratch)
	testing.expect(t, slice.equal(reply_bytes_as_slice(&large), large_data))
}

// A reply returns its scratch buffer to the pool, or frees the bytes it owns;
// destroying it again does nothing.
@(test)
port__scratch__replies_release_what_they_hold :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	bytes_: [200]u8
	pooled := reply_bytes_from_slice_inline(bytes_[:])
	data := raw_data(reply_bytes_as_slice(&pooled))
	reply_bytes_destroy(&pooled)
	reply_bytes_destroy(&pooled)
	testing.expect_value(t, len(reply_bytes_as_slice(&pooled)), 0)
	reused := scratch_buf_take()
	defer scratch_buf_destroy(&reused)
	testing.expect(t, raw_data(reused) == data)

	owned := Reply_Bytes(slice.clone_to_dynamic(bytes_[:]))
	testing.expect_value(t, len(reply_bytes_as_slice(&owned)), 200)
	reply_bytes_destroy(&owned)
	testing.expect_value(t, len(reply_bytes_as_slice(&owned)), 0)
}

// The pool keeps the two largest buffers it is given, the later of two equal
// ones first, and hands them out cleared, largest first.
@(test)
port__scratch__the_pool_keeps_the_two_largest_buffers :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	buffer :: proc(capacity: int) -> Scratch_Buf {
		buf := make([dynamic]u8, 1, capacity, support.heap_allocator())
		return Scratch_Buf(buf)
	}
	expect_pool :: proc(t: ^testing.T, first, second: rawptr, loc := #caller_location) {
		a := scratch_buf_take()
		defer scratch_buf_destroy(&a)
		b := scratch_buf_take()
		defer scratch_buf_destroy(&b)
		testing.expect(t, raw_data(a) == first && raw_data(b) == second, loc = loc)
		testing.expect(t, len(a) == 0 && len(b) == 0, loc = loc)
		c_ := scratch_buf_take()
		testing.expect(t, cap(c_) == 0, "the pool has a third buffer", loc = loc)
	}

	small, middle, large := buffer(100), buffer(200), buffer(300)
	small_data, middle_data, large_data := raw_data(small), raw_data(middle), raw_data(large)
	scratch_buf_destroy(&small)
	expect_pool(t, small_data, nil)
	scratch_buf_destroy(&large)
	expect_pool(t, large_data, small_data)
	// Displaces the small one, not the large one.
	scratch_buf_destroy(&middle)
	expect_pool(t, large_data, middle_data)
	// As large as the second, which it displaces.
	middle = buffer(200)
	middle_data = raw_data(middle)
	scratch_buf_destroy(&middle)
	expect_pool(t, large_data, middle_data)
	// Smaller than both.
	small = buffer(100)
	scratch_buf_destroy(&small)
	expect_pool(t, large_data, middle_data)
	// As large as the first, which it displaces.
	equal := buffer(300)
	equal_data := raw_data(equal)
	scratch_buf_destroy(&equal)
	a, b := scratch_buf_take(), scratch_buf_take()
	testing.expect(t, raw_data(a) == equal_data && raw_data(b) == large_data)
	scratch_buf_destroy(&a)
	scratch_buf_destroy(&b)

	// The largest capacity that is kept, and the first that is not.
	limit, over := buffer(MAX_RETAINED_SCRATCH), buffer(MAX_RETAINED_SCRATCH + 1)
	limit_data := raw_data(limit)
	scratch_buf_destroy(&limit)
	scratch_buf_destroy(&over)
	first := scratch_buf_take()
	testing.expect(t, raw_data(first) == limit_data)
	scratch_buf_destroy(&first)

	// A thread that ends leaves an empty pool.
	support.run_thread_destructors()
	expect_pool(t, nil, nil)
}

// A reply of up to 96 bytes is stored in place.
@(test)
port__scratch__replies_are_inline_up_to_their_capacity :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	bytes_: [INLINE_REPLY_CAP + 1]u8
	bytes_[INLINE_REPLY_CAP - 1] = 7
	full := reply_bytes_from_slice_inline(bytes_[:INLINE_REPLY_CAP])
	defer reply_bytes_destroy(&full)
	_, is_inline := full.(Reply_Bytes_Inline)
	testing.expect(t, is_inline)
	testing.expect(t, slice.equal(reply_bytes_as_slice(&full), bytes_[:INLINE_REPLY_CAP]))
	more := reply_bytes_from_slice_inline(bytes_[:])
	defer reply_bytes_destroy(&more)
	_, is_scratch := more.(Scratch_Buf)
	testing.expect(t, is_scratch)
}

// Darwin's `malloc_statistics_t`: the C heap, which `support.heap_allocator()` allocates
// from and core:testing's leak check doesn't see.
Malloc_Statistics :: struct {
	blocks_in_use:   u32,
	size_in_use:     uint,
	max_size_in_use: uint,
	size_allocated:  uint,
}

when ODIN_OS == .Darwin {
	foreign import libsystem "system:System"

	@(default_calling_convention = "c")
	foreign libsystem {
		// A nil `zone` sums every zone.
		malloc_zone_statistics :: proc(zone: rawptr, stats: ^Malloc_Statistics) ---
	}
}

// Every path that frees a buffer frees it: an oversized one, one that both slots
// displace, and the pool of a thread that ends. The test counts the blocks of a
// process of its own, as other tests allocate too.
@(test)
port__scratch__no_buffer_leaks :: proc(t: ^testing.T) {
	testkit.begin(t)
	when ODIN_OS == .Darwin {
		if !testkit.in_child_run() {
			run, ok := testkit.child_run(t, {#procedure})
			if !ok do return
			testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
			return
		}
		round :: proc() {
			oversized := scratch_buf_take()
			resize(&oversized, MAX_RETAINED_SCRATCH + 1)
			scratch_buf_destroy(&oversized)
			// Each is larger than the pool's, then smaller.
			for sizes in ([2][3]int{{100, 200, 300}, {900, 800, 700}}) {
				bufs: [3]Scratch_Buf
				for &buf, i in bufs {
					buf = scratch_buf_take()
					resize(&buf, sizes[i])
				}
				support.destroy_all(bufs[:], scratch_buf_destroy)
			}
			support.run_thread_destructors()
		}
		ROUNDS :: 1000
		round()
		before, after: Malloc_Statistics
		malloc_zone_statistics(nil, &before)
		for _ in 0 ..< ROUNDS {
			round()
		}
		malloc_zone_statistics(nil, &after)
		// A leak is at least one block a round.
		growth := int(after.blocks_in_use) - int(before.blocks_in_use)
		testing.expectf(t, growth < ROUNDS / 2, "%d blocks leaked in %d rounds", growth, ROUNDS)
	}
}
