#+test
package mln_tools_bench

// Beside them, how this package's tests share the process's counters, which
// scenario_test.odin uses too.

import "base:runtime"

import "core:sync"
import "core:testing"

import "mln:support/testkit"

// One turn at the process's counters. The tests run at once in one process,
// where what another test allocates would count here.
@(private = "file")
counters_turn := sync.Sema{{{count = 1}}}

// The bytes live when the turn began.
@(private = "file")
turn_live: i64 // guarded by counters_turn

// The counting allocator, once no other test counts. The turn ends with the
// test, also with one that crashes: a semaphore, as the runner's thread may be
// the one to end it. A test that leaves bytes of it live fails, as the runner's
// own allocator would have it.
@(private, require_results)
count_allocations :: proc(t: ^testing.T) -> runtime.Allocator {
	sync.sema_wait(&counters_turn)
	turn_live = heap().live
	testing.cleanup(t, proc(t: rawptr) {
			testing.expect_value((^testing.T)(t), heap().live, turn_live)
			sync.sema_post(&counters_turn)
		}, t)
	return counting_allocator()
}

@(test)
meter__tests__counts_allocations :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = count_allocations(t)
	before := heap()
	data := make([]u8, 1000)
	after := heap()
	testing.expect(t, after.allocations > before.allocations)
	testing.expect(t, after.allocated - before.allocated >= 1000)
	delete(data)
}

// A block's size is known when it is freed, though `free` gives none.
@(test)
port__meter__a_freed_or_resized_block_counts_by_its_own_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = count_allocations(t)
	before := heap()
	reset_peak()
	block := new([1000]u8)
	testing.expect_value(t, heap().live - before.live, 1000)
	free(block)
	testing.expect_value(t, heap().live, before.live)
	testing.expect_value(t, peak() - before.live, 1000)

	// A reallocation counts as an allocation of its new size.
	start := heap()
	bytes_, err := runtime.mem_alloc(100)
	testing.expect_value(t, err, nil)
	bytes_[99] = 7
	bytes_, err = runtime.mem_resize(raw_data(bytes_), 100, 300)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(bytes_), 300)
	testing.expect_value(t, bytes_[99], 7)
	testing.expect_value(t, bytes_[299], 0)
	end := heap()
	testing.expect_value(t, end.allocations - start.allocations, 2)
	testing.expect_value(t, end.allocated - start.allocated, 400)
	testing.expect_value(t, end.live - start.live, 300)
	testing.expect_value(t, runtime.mem_free(raw_data(bytes_)), nil)
	testing.expect_value(t, heap().live, before.live)
}

@(test)
port__meter__every_block_has_the_alignment_it_asks_for :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = count_allocations(t)
	for alignment in ([]int{1, 8, 16, 64, 4096}) {
		bytes_, err := runtime.mem_alloc(24, alignment)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, uintptr(raw_data(bytes_)) % uintptr(alignment), 0)
		bytes_[23] = 7
		bytes_, err = runtime.mem_resize(raw_data(bytes_), 24, 5000, alignment)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, uintptr(raw_data(bytes_)) % uintptr(alignment), 0)
		testing.expect_value(t, bytes_[23], 7)
		testing.expect_value(t, bytes_[4999], 0)
		testing.expect_value(t, runtime.mem_free(raw_data(bytes_)), nil)
	}
}
